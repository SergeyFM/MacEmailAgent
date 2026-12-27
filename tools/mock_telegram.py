#!/usr/bin/env python3
"""Mock Telegram bot API for MacEmailAgent (stdlib only).

Accepts POST /bot<token>/sendMessage (JSON or form) and logs every message
text (one line) to SMOKE_TG_LOG, replying {"ok": true}.
"""
import json
import os
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qs

LOG = os.environ.get("SMOKE_TG_LOG", "/tmp/mea-smoke-tg.log")
PORT = int(os.environ.get("SMOKE_TG_PORT", "19932"))


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path.endswith("/getMe"):
            result = {"username": "fixture_bot"}
        elif self.path.endswith("/getUpdates"):
            result = [{"message": {"chat": {"id": -12345, "title": "Sample group"}}}] * 2
        else:
            self.send_error(404)
            return
        body = json.dumps({"ok": True, "result": result}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        n = int(self.headers.get("Content-Length", 0))
        raw = self.rfile.read(n)
        if self.path.endswith("/getUpdates"):
            import time
            now = int(time.time())
            msg = {"chat": {"type": "private", "id": 1}, "from": {"id": 1, "is_bot": False},
                   "text": "/check", "date": now}
            variants = [{"from": {"id": 2, "is_bot": False}}, {"chat": {"id": 1, "type": "group"}},
                        {"forward_origin": {}}, {"date": now - 601}, {"via_bot": {}}, {}]
            updates = [{"update_id": i, "message": dict(msg, **v)} for i, v in enumerate(variants, 1)]
            # Deliberately replay every update to exercise persisted offsets.
            body = json.dumps({"ok": True, "result": updates}).encode()
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        text = ""
        try:
            text = json.loads(raw).get("text", "")
        except Exception:
            text = parse_qs(raw.decode("utf-8", "replace")).get("text", [""])[0]
        with open(LOG, "a") as f:
            f.write(text.replace("\n", " ⏎ ") + "\n")
        body = json.dumps({"ok": True, "result": {"message_id": 1}}).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, format, *args):
        pass


if __name__ == "__main__":
    server = ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    print("mock telegram on 127.0.0.1:%d" % PORT, flush=True)
    server.serve_forever()
