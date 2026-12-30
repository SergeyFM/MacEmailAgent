#!/usr/bin/env python3
"""Mock OpenAI-compatible LLM server for MacEmailAgent (stdlib only).

Deterministic policy instead of a real model:
- classification turns (system mentions "mail-sorting agent", user message has
  "Message to classify (uid N") → tool calls: move_to_spam for promo-ish
  text, mark_important for invoice/meeting-ish text, both with learn=true.
- chat turns (system mentions "MacEmailAgent assistant") → chat_respond.
- daily report turns (system mentions "daily email reports") → canned text.
- a turn that already contains tool results → final text (no more calls).

Logs one jsonl line per request to SMOKE_LLM_LOG. With `--upstream URL` the
request is forwarded to a real OpenAI-compatible server (live demos), keeping
the same log format.
"""
import json
import os
import re
import sys
import time
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

LOG = os.environ.get("SMOKE_LLM_LOG", "/tmp/mea-smoke-llm.log")
PORT = int(os.environ.get("SMOKE_LLM_PORT", "19931"))
UPSTREAM = None
if len(sys.argv) > 2 and sys.argv[1] == "--upstream":
    UPSTREAM = sys.argv[2]

# Explicit upstream model. Never silently substitute the first server entry.
FIRST_MODEL = os.environ.get("SMOKE_MODEL", "Qwen4-35B-A3B-OUnc-oQ6e-splash")

SPAM_KEYS = ["sale", "promo", "discount", "winner", "casino", "lucky", "offer", "newsletter", "deal"]
IMP_KEYS = ["invoice", "meeting", "deadline", "urgent", "question", "2211", "договор", "lunch", "friday"]


def tool_call(cid, name, args):
    return {"id": cid, "type": "function", "function": {"name": name, "arguments": json.dumps(args)}}


def decide(body):
    msgs = body.get("messages", [])
    tools = body.get("tools") or []
    sys_text = next((m.get("content") or "" for m in msgs if m.get("role") == "system"), "")
    user = next((m.get("content") or "" for m in reversed(msgs) if m.get("role") == "user"), "")
    has_tool_result = any(m.get("role") == "tool" for m in msgs)

    if user == "reasoning selection probe":
        effort = body.get("reasoning_effort", "unset")
        thinking = (body.get("chat_template_kwargs") or {}).get("enable_thinking")
        return {"mode": "probe", "content": f"{body['model']} {effort} {thinking}"}
    if user == "batch limit probe":
        return {"mode": "probe", "tool_calls": [tool_call(str(i), "list_messages", {"mailbox": "INBOX"}) for i in range(3)]}

    if "Summarize this email" in sys_text and not tools and "design review on Friday" in user:
        ids = re.findall(r"^#[0-9A-F]+", user, re.M)
        return {"mode": "brief", "content": "\n".join(i + " Friday design review." for i in ids), "tool_calls": []}

    if "MacEmailAgent assistant" in sys_text:
        if any((t.get("function") or {}).get("name") == "chat_respond" for t in tools) and not has_tool_result:
            snippet = user.strip().replace("\n", " ")[:80]
            answer = ("You asked: “%s” — I sort mail with what I learned from your moves. "
                      "Correct me in chat and the lesson sticks." % snippet)
            return {"mode": "chat", "content": None, "tool_calls": [tool_call("call_chat", "chat_respond", {"text": answer})]}
        return {"mode": "chat", "content": "Noted.", "tool_calls": []}

    if "daily email report" in sys_text:
        return {"mode": "report", "tool_calls": [],
                "content": ("Quiet day: new mail was sorted, important messages were flagged "
                            "and spam stayed out of sight. Nothing needs your attention right now.")}

    m = re.search(r"uid (\d+)", user)
    low = user.lower().split("known ")[0]
    if "The verdict must be exactly one of" in sys_text:
        if "Subject: Verdict retry fixture" in user:
            result = {"verdict": "ordinary", "reason": "Recovered format"} if "FORMAT RETRY" in sys_text else {"spam": False}
            return {"mode": "classify", "content": json.dumps(result), "tool_calls": []}
        def matches(keys):
            return any(re.search(r"\b" + re.escape(k) + r"\b", low) for k in keys)
        verdict = "spam" if matches(SPAM_KEYS) else "important" if matches(IMP_KEYS) else "ordinary"
        return {"mode": "classify", "content": json.dumps({"verdict": verdict, "reason": "fixture keywords"}), "tool_calls": []}
    if tools and not has_tool_result and m:
        uid = int(m.group(1))
        calls = []
        # Word-boundary match: "deal" must not fire inside "deadline".
        if any(re.search(r"\b" + re.escape(k) + r"\b", low) for k in SPAM_KEYS):
            calls.append(tool_call("call_spam", "move_to_spam", {"uids": [uid], "learn": True}))
        if any(re.search(r"\b" + re.escape(k) + r"\b", low) for k in IMP_KEYS):
            calls.append(tool_call("call_imp", "mark_important", {"uids": [uid], "learn": True}))
        if calls:
            return {"mode": "classify", "content": None, "tool_calls": calls}
    return {"mode": "classify", "content": "Looks fine — no action needed.", "tool_calls": []}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.rstrip("/").endswith("/models/status"):
            if self.headers.get("Authorization") == "Bearer denied-status":
                self.send_error(401)
                return
            self.respond(json.dumps({"models": [
                {"id": "unselected", "loaded": True, "last_access": 90},
                {"id": "embedding", "loaded": True, "model_type": "embedding", "last_access": 80},
                {"id": "cold", "loaded": False, "last_access": 70},
                {"id": "warm", "loaded": True, "model_type": "llm", "last_access": 60},
                {"id": "other", "loaded": True, "last_access": 50}
            ]}).encode())
        elif self.path.rstrip("/").endswith("/models"):
            body = json.dumps({"object": "list", "data": [{"id": mid, "object": "model"} for mid in ("mock-model", "warm", "other", FIRST_MODEL)]}).encode()
            self.respond(body)
        else:
            self.send_error(404)

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        raw = self.rfile.read(n)
        try:
            body = json.loads(raw)
        except Exception:
            body = {}
        started = time.time()
        if UPSTREAM is not None:
            resp_body = self.forward(body, UPSTREAM)
            mode = "upstream"
        else:
            probe = os.getenv("SMOKE_STOP_PROBE")
            if probe and body.get("messages", [{}])[-1].get("content") == "interrupt this slow test request":
                with open(probe, "w") as marker:
                    marker.write("started")
                time.sleep(4)
                return
            out = decide(body)
            mode = out["mode"]
            msg = {"role": "assistant", "content": out.get("content")}
            if out.get("tool_calls"):
                msg["tool_calls"] = out["tool_calls"]
            resp_body = json.dumps({
                "id": "chatcmpl-mock", "object": "chat.completion", "created": int(time.time()),
                "model": body.get("model", "mock-model"),
                "choices": [{"index": 0, "message": msg,
                             "finish_reason": "tool_calls" if out.get("tool_calls") else "stop"}],
                "usage": {"prompt_tokens": 10, "completion_tokens": 5, "total_tokens": 15},
            }).encode()
            time.sleep(float(os.environ.get("MOCK_LLM_DELAY", "0.02")))
        ppath = os.environ.get("MOCK_LLM_PROMPTS")
        if ppath:
            msgs = body.get("messages") or []
            user = next((m.get("content", "") for m in msgs
                         if m.get("role") == "user"), "")
            with open(ppath, "a") as f:
                f.write(json.dumps({"t": time.strftime("%H:%M:%S"), "user": user},
                                   ensure_ascii=False) + "\n")
        with open(LOG, "a") as f:
            f.write(json.dumps({
                "t": time.strftime("%H:%M:%S"), "mode": mode,
                "n_msgs": len(body.get("messages", [])),
                "n_tools": len(body.get("tools") or []),
                "latency_ms": int((time.time() - started) * 1000),
            }, ensure_ascii=False) + "\n")
        self.respond(resp_body)

    def forward(self, body, url):
        if FIRST_MODEL:
            body = dict(body, model=FIRST_MODEL)
        req = urllib.request.Request(url.rstrip("/") + "/chat/completions",
                                     data=json.dumps(body).encode(),
                                     headers={"Content-Type": "application/json"})
        with urllib.request.urlopen(req, timeout=320) as r:
            return r.read()

    def respond(self, body):
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        pass


def main():
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    server.daemon_threads = True
    print("mock llm on 127.0.0.1:%d%s" % (PORT, " → upstream " + UPSTREAM if UPSTREAM else ""), flush=True)
    # A pass over 1500 messages is thousands of requests; keep serving even
    # if one of them trips an exception on the way out.
    while True:
        try:
            server.serve_forever()
        except Exception as exc:
            print("mock llm serve loop recovered: %r" % (exc,), flush=True)


if __name__ == "__main__":
    main()
