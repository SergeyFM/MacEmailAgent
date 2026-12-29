#!/usr/bin/env python3
"""Mock IMAP4rev1 server for MacEmailAgent (no external deps, stdlib only).

Reads the fixture JSON on every command so the smoke test can change mail
live. Implements: CAPABILITY, LOGIN, LOGOUT, NOOP, SELECT/EXAMINE, LIST,
STATUS, SEARCH, UID SEARCH/FETCH/STORE/COPY/MOVE, IDLE/DONE, CLOSE.

Model decisions (documented in research/implementation-notes.md):
- COPY keeps the same UID in the target mailbox (same-uid quirk).
- SELECT and UID SEARCH ALL include deleted messages until expunged.
- FETCH supports UID, FLAGS, ENVELOPE, RFC822.SIZE, BODY*/RFC822 with
  {n}-literals, and HEADER-only variants.
"""
import base64
import json
import os
import re
import socketserver
import sys
import time

FIXTURE = os.environ.get("SMOKE_FIXTURE", "/tmp/mea-smoke-fixture.json")
LOG = os.environ.get("SMOKE_IMAP_LOG", "/tmp/mea-smoke-imap.log")
PORT = int(os.environ.get("SMOKE_IMAP_PORT", sys.argv[1] if len(sys.argv) > 1 else "19930"))


def load_fixture():
    try:
        with open(FIXTURE) as f:
            return json.load(f)
    except Exception:
        return {"mailboxes": []}


def save_fixture(fx):
    with open(FIXTURE, "w") as f:
        json.dump(fx, f, ensure_ascii=False, indent=1)


def log_cmd(line):
    with open(LOG, "a") as f:
        f.write(time.strftime("%H:%M:%S ") + line + "\n")


def q(s):
    return '"' + str(s).replace("\\", "\\\\").replace('"', '\\"') + '"'


def unquote(s):
    if s.startswith('"') and s.endswith('"') and len(s) >= 2:
        return s[1:-1].replace('\\"', '"').replace("\\\\", "\\")
    return s


def addr_tuple(entry):
    if isinstance(entry, list):
        name, addr = (entry + ["", ""])[:2]
    else:
        name, addr = "", entry
    mbox, _, domain = addr.partition("@")
    return '((%s NIL %s %s))' % (q(name), q(mbox), q(domain))


def message_id(msg, mailbox):
    # COPY changes the mailbox, never the RFC Message-ID.
    return "<%s-%s@mock.local>" % (msg["uid"], msg.get("_origin", mailbox))


def envelope(msg):
    frm = addr_tuple(msg.get("from", ["", ""]))
    tos = msg.get("to", [])
    to = "(" + " ".join(addr_tuple(t)[1:-1] for t in tos) + ")" if tos else "NIL"
    mid = message_id(msg, msg["_mailbox"])
    # v0.25.6: a subject marked subject_literal is served as an RFC 3501
    # literal (marker + CRLF + bytes) instead of a quoted string — this is
    # what real servers (Dovecot) do for long subjects, and a FETCH that
    # carries it holds TWO literals (ENVELOPE + BODY.PEEK[]). The pre-fix
    # client parsed only the first and stored "{n}" as the raw source.
    subj = msg.get("subject", "")
    if msg.get("subject_literal"):
        sb = subj.encode("utf-8")
        subject_part = "{%d}\r\n%s" % (len(sb), sb.decode("utf-8"))
    else:
        subject_part = q(subj)
    # Standard ten-field envelope. Sender and Reply-To default to From.
    return "(%s %s %s %s %s %s NIL NIL NIL %s)" % (
        q(msg.get("date") or "Mock Date"), subject_part, frm, frm, frm, to, q(mid))


def raw_message(msg, mailbox, mode="full"):
    frm = msg.get("from", ["", ""])
    name, addr = (frm[0], frm[1]) if isinstance(frm, list) else ("", frm)
    headers = []
    if name:
        headers.append("From: =?UTF-8?B?%s?= <%s>" % (base64.b64encode(name.encode()).decode(), addr))
    else:
        headers.append("From: %s" % addr)
    headers.append("To: %s" % ", ".join(msg.get("to", []) if isinstance(msg.get("to"), list) else [msg.get("to", "")]))
    headers.append("Subject: %s" % msg.get("subject", ""))
    headers.append("Date: %s" % (msg.get("date") or ""))
    headers.append("Message-ID: " + message_id(msg, mailbox))
    headers.append("MIME-Version: 1.0")
    body = msg.get("text", "")
    html = msg.get("html")
    atts = msg.get("attachments") or []
    if mode == "headers":
        return "\r\n".join(headers) + "\r\n\r\n"
    if html or atts:
        b = "mockboundary"
        parts = ["Content-Type: text/plain; charset=utf-8\r\n\r\n" + body]
        if html:
            parts.append("Content-Type: text/html; charset=utf-8\r\n\r\n" + html)
        for a in atts:
            b64 = a.get("b64", "")
            if not b64:
                b64 = base64.b64encode(("(mock %s)" % a.get("name", "file")).encode()).decode()
            parts.append(
                "Content-Type: %s\r\nContent-Disposition: attachment; filename=\"%s\"\r\nContent-Transfer-Encoding: base64\r\n\r\n%s"
                % (a.get("mime", "application/octet-stream"), a.get("name", "file"), b64))
        headers.append('Content-Type: multipart/mixed; boundary="%s"' % b)
        # Opening boundary line: real servers put "--boundary\r\n" right after
        # the headers; without it the first part merges into the preamble and
        # clients (correctly) discard it as pre-boundary content.
        joined = ("\r\n".join(headers) + "\r\n\r\n--%s\r\n" % b
                  + ("\r\n--%s\r\n" % b).join(parts) + "\r\n--%s--\r\n" % b)
        return joined
    headers.append("Content-Type: text/plain; charset=utf-8")
    return "\r\n".join(headers) + "\r\n\r\n" + body


def visible(msgs):
    return [m for m in msgs if "\\Deleted" not in m.get("flags", [])]


def search_uids(msgs, spec):
    all_uids = sorted(m["uid"] for m in msgs)
    result = set()
    for tok in [t for t in re.split(r"[ ,]+", spec or "ALL") if t]:
        tl = tok.lower()
        if tl == "flagged":
            result |= {m["uid"] for m in msgs if "\\Flagged" in m.get("flags", [])}
        elif tl == "all":
            result |= set(all_uids)
        elif tl in ("uid", "return", "(all)", "new", "older", "unseen"):
            continue
        if ":" in tok:
            a, _, b = tok.partition(":")
            lo = int(a) if a.isdigit() else 1
            hi = int(b) if b.isdigit() else 10 ** 9
            result |= {u for u in all_uids if lo <= u <= hi}
        elif tok.endswith(":*"):
            try:
                lo = int(tok[:-2])
            except ValueError:
                continue
            result |= {u for u in all_uids if u >= lo}
        elif tok.isdigit():
            result.add(int(tok))
    return sorted(result)


class Handler(socketserver.BaseRequestHandler):
    def setup(self):
        self.buf = b""
        self.selected = None
        self.idle_tag = None
        self.done = False
        self.send("* OK [CAPABILITY IMAP4rev1 LITERAL+ IDLE UIDPLUS] mock imap ready\r\n")
        self.loop()

    def send(self, s):
        try:
            self.request.sendall(s.encode("utf-8", "replace"))
        except BrokenPipeError:
            self.done = True

    def readline(self):
        while b"\r\n" not in self.buf:
            try:
                data = self.request.recv(65536)
            except ConnectionResetError:
                data = b""          # client disconnected mid-read (normal)
            if not data:
                return None
            self.buf += data
        line, _, self.buf = self.buf.partition(b"\r\n")
        return line.decode("utf-8", "replace")

    def read_bytes(self, n):
        """Consumes exactly n bytes from the stream (literal payloads)."""
        while len(self.buf) < n:
            try:
                data = self.request.recv(65536)
            except ConnectionResetError:
                data = b""
            if not data:
                break
            self.buf += data
        out = self.buf[:n]
        self.buf = self.buf[n:]
        return out

    def loop(self):
        while not self.done:
            line = self.readline()
            if line is None:
                return
            line = line.strip()
            if not line:
                continue
            log_cmd(line)
            if getattr(self, "oauth_tag", None):
                # A bare base64 line while an XOAUTH2 challenge is open.
                tag = self.oauth_tag
                self.oauth_tag = None
                self.finish_oauth(tag, line)
                continue
            m = re.match(r"^(\S+)\s+(.*)$", line)
            if not m:
                self.send("%s BAD parse\r\n" % line.split()[0])
                continue
            tag, rest = m.group(1), m.group(2)
            if self.idle_tag and tag == self.idle_tag:
                if rest.upper().startswith("DONE"):
                    self.idle_tag = None
                    self.send("%s OK idle terminated\r\n" % tag)
                continue
            self.command(tag, rest)

    # MARK: commands

    def command(self, tag, rest):
        fx = load_fixture()
        mbs = {mb["name"]: mb for mb in fx.get("mailboxes", [])
               if (mb.get("account") or "mock") == "mock"}
        lim = int(os.environ.get("SMOKE_IMAP_LIMIT", "0") or 0)
        if lim:
            for _mb in mbs.values():
                if _mb.get("name") == "INBOX":
                    _mb["messages"] = _mb.get("messages", [])[:lim]
        words = rest.split()
        w0 = words[0].upper() if words else ""
        if w0 == "CAPABILITY":
            self.send("* CAPABILITY IMAP4rev1 LITERAL+ IDLE UIDPLUS\r\n%s OK capability\r\n" % tag)
        elif w0 == "AUTHENTICATE":
            self.authenticate(tag, words)
        elif w0 == "LOGIN":
            probe = os.getenv("SMOKE_IMAP_STOP_PROBE")
            if probe and "slow-stop-test" in rest:
                with open(probe, "w") as marker:
                    marker.write("waiting")
                time.sleep(5)
            self.send("%s OK logged in\r\n" % tag)
        elif w0 == "LOGOUT":
            self.send("* BYE mock logging out\r\n%s OK logout\r\n" % tag)
            self.done = True
        elif w0 == "NOOP":
            self.send("%s OK noop\r\n" % tag)
        elif w0 == "APPEND":
            self.append_message(tag, words, rest, mbs, fx)
        elif w0 == "LIST":
            for name, mb in mbs.items():
                attrs = mb.get("attributes", "\\HasNoChildren")
                self.send('* LIST (%s) "/" %s\r\n' % (attrs, q(name)))
            self.send("%s OK list\r\n" % tag)
        elif w0 in ("SELECT", "EXAMINE"):
            name = unquote(words[1]) if len(words) > 1 else "INBOX"
            match = next((n for n in mbs if n.lower() == name.lower()), None)
            mb = mbs.get(match) if match else None
            if mb is None:
                self.send("%s NO no such mailbox %s\r\n" % (tag, q(name)))
            else:
                self.selected = match
                vis = visible(mb.get("messages", []))
                uidnext = max([m["uid"] for m in mb.get("messages", [])] + [0]) + 1
                self.send("* %d EXISTS\r\n" % len(mb.get("messages", [])))
                self.send("* 0 RECENT\r\n")
                self.send("* FLAGS (\\Seen \\Flagged \\Deleted \\Draft)\r\n")
                self.send("* PERMANENTFLAGS (\\Seen \\Flagged \\Deleted \\Draft)\r\n")
                self.send("* OK [UIDVALIDITY 1] uid validity\r\n")
                self.send("* OK [UIDNEXT %d] next uid\r\n" % uidnext)
                self.send("* OK [READ-WRITE] %s completed\r\n" % w0.title())
                self.send("%s OK [%s] completed\r\n" % (tag, match))
        elif w0 == "STATUS":
            name = unquote(words[1]) if len(words) > 1 else ""
            mb = next((mb for mb in mbs.values() if mb["name"].lower() == name.lower()), {"messages": []})
            items = []
            for item in re.findall(r"\(([^)]*)\)", rest):
                for k in item.split():
                    ku = k.upper()
                    if ku == "MESSAGES":
                        items.append("MESSAGES %d" % len(visible(mb.get("messages", []))))
                    elif ku == "UIDNEXT":
                        items.append("UIDNEXT %d" % (max([m["uid"] for m in mb.get("messages", [])] + [0]) + 1))
                    elif ku == "UIDVALIDITY":
                        items.append("UIDVALIDITY 1")
                    elif ku == "UNSEEN":
                        items.append("UNSEEN %d" % len([m for m in mb.get("messages", []) if "\\Seen" not in m.get("flags", [])]))
            self.send('* STATUS %s (%s)\r\n' % (q(name), " ".join(items)))
            self.send("%s OK status\r\n" % tag)
        elif w0 == "EXPUNGE":
            name = self.selected or "INBOX"
            mb = mbs.get(name)
            n = 0
            if mb is not None:
                keep = [m for m in mb.get("messages", []) if "\\Deleted" not in m.get("flags", [])]
                n = len(mb.get("messages", [])) - len(keep)
                mb["messages"] = keep
                save_fixture(fx)
            self.send("%s OK expunged %d\r\n" % (tag, n))
        elif w0 == "CLOSE":
            self.send("%s OK close\r\n" % tag)
        elif w0 == "IDLE":
            self.idle_tag = tag
            self.send("+ idling\r\n")
        elif w0 == "UID":
            self.uid_command(tag, words, fx, mbs)
        elif w0 == "SEARCH":
            name = self.selected or "INBOX"
            mb = mbs.get(name, {"messages": []})
            uids = search_uids(visible(mb.get("messages", [])), " ".join(words[1:]))
            self.send("* SEARCH %s\r\n" % " ".join(str(u) for u in uids))
            self.send("%s OK search\r\n" % tag)
        elif w0 == "CHECK":
            self.send("%s OK check\r\n" % tag)
        else:
            self.send("%s OK done\r\n" % tag)

    def uid_command(self, tag, words, fx, mbs):
        sub = words[1].upper() if len(words) > 1 else ""
        spec = words[2] if len(words) > 2 else "ALL"
        rest = " ".join(words[3:])
        name = self.selected or "INBOX"
        mb = mbs.get(name, {"messages": []})
        if sub == "EXPUNGE":
            ids = set(map(int, spec.split(",")))
            mb["messages"] = [m for m in mb["messages"]
                              if m["uid"] not in ids or "\\Deleted" not in m.get("flags", [])]
            save_fixture(fx)
            self.send("%s OK uid expunged\r\n" % tag)
        elif sub == "SEARCH":
            # SEARCH criteria may contain spaces ("UID 4:*", "FROM x OR TO y")
            criteria = " ".join(words[2:]) if len(words) > 2 else "ALL"
            msgs = mb.get("messages", [])
            if criteria.upper() == "DELETED":
                uids = [m["uid"] for m in msgs if "\\Deleted" in m.get("flags", [])]
            elif criteria.upper() == "UNDELETED":
                uids = search_uids(visible(msgs), "ALL")
            else:
                uids = search_uids(msgs, criteria)
            self.send("* SEARCH %s\r\n" % " ".join(str(u) for u in uids))
            self.send("%s OK search\r\n" % tag)
        elif sub == "FETCH":
            self.uid_fetch(tag, spec, rest, name, mb)
        elif sub == "STORE":
            self.uid_store(tag, spec, rest, name, mb, fx, mbs)
        elif sub == "COPY":
            self.uid_copy(tag, spec, words[3] if len(words) > 3 else "INBOX", name, mb, fx, mbs)
        elif sub == "MOVE":
            self.uid_copy(tag, spec, words[3] if len(words) > 3 else "INBOX", name, mb, fx, mbs)
        else:
            self.send("%s OK done\r\n" % tag)

    def uid_fetch(self, tag, spec, rest, name, mb):
        inner = rest.strip()
        if inner.startswith("("):
            inner = inner[1:]
        if inner.endswith(")"):
            inner = inner[:-1]
        items = inner.split()
        byuid = {m["uid"]: dict(m, _mailbox=name) for m in mb.get("messages", [])}
        uids = search_uids(mb.get("messages", []), spec)
        buf = []
        for uid in uids:
            msg = byuid.get(uid)
            if not msg:
                continue
            parts = ["UID %d" % uid]   # always present — the client keys on it
            for it in items:
                iu = it.upper()
                if iu.startswith("UID"):
                    continue
                elif iu.startswith("FLAGS"):
                    parts.append("FLAGS (%s)" % " ".join(msg.get("flags", [])))
                elif iu.startswith("ENVELOPE"):
                    parts.append("ENVELOPE " + envelope(msg))
                elif iu.startswith("RFC822.SIZE") or iu.startswith("SIZE"):
                    parts.append("RFC822.SIZE %d" % max(64, len(msg.get("text", ""))))
                elif "HEADER" in iu:
                    raw = raw_message(msg, name, "headers")
                    parts.append("%s {%d}\r\n%s" % (it, len(raw.encode()), raw))
                elif iu.startswith("BODY") or iu.startswith("RFC822") or iu.startswith("BODY.PEEK"):
                    raw = raw_message(msg, name)
                    parts.append("%s {%d}\r\n%s" % (it, len(raw.encode()), raw))
            buf.append("* %d FETCH (%s)\r\n" % (uid, " ".join(parts)))
        self.send("".join(buf))
        self.send("%s OK fetch\r\n" % tag)   # ONE ok for the whole command

    def authenticate(self, tag, words):
        """AUTHENTICATE XOAUTH2 — challenge/response (Gmail style) or the
        one-shot inline credential (Yandex style)."""
        mech = words[1].upper() if len(words) > 1 else ""
        if mech != "XOAUTH2":
            self.send("%s NO unsupported mechanism\r\n" % tag)
            return
        if len(words) > 2:
            self.finish_oauth(tag, words[2])
        else:
            self.oauth_tag = tag
            self.send("+ \r\n")

    def finish_oauth(self, tag, cred_b64):
        try:
            parts = base64.b64decode(cred_b64).decode("utf-8", "replace").split("\0")
            user = parts[1] if len(parts) >= 3 else "?"
        except Exception:
            user = "?"
        log_cmd("AUTHENTICATE XOAUTH2 accepted as %s" % user)
        self.send("%s OK xoauth2 accepted\r\n" % tag)

    def append_message(self, tag, words, rest, mbs, fx):
        """APPEND <mailbox> [(flags)] {n} + literal — seed messages for tests."""
        idx = 1
        name = unquote(words[idx]) if len(words) > idx else "INBOX"
        match = next((n for n in mbs if n.lower() == name.lower()), None)
        if match is None:
            mbs[name] = {"name": name, "attributes": "\\HasNoChildren", "messages": []}
            match = name
        mb = mbs[match]
        flags = []
        if len(words) > idx + 1 and words[idx + 1].startswith("("):
            flags = re.findall(r"\\[A-Za-z]+", words[idx + 1])
        m = re.search(r"\{(\d+)\}\+?\s*$", rest)
        if m:
            # Continuation request first: the client sends the literal only
            # after seeing the "+" (RFC 3501 7.3.4).
            self.send("+ Ready for message literal\r\n")
            literal = self.read_bytes(int(m.group(1)))
        else:
            literal = b""
        text = literal.decode("utf-8", "replace")

        headers, body_lines, in_body = {}, [], False
        for ln in text.split("\r\n"):
            if not in_body and ":" in ln and not ln.startswith(" "):
                k, _, v = ln.partition(":")
                headers[k.strip().lower()] = v.strip()
            else:
                in_body = True
                body_lines.append(ln[1:] if ln.startswith("..") else ln)
        body = "\r\n".join(body_lines)

        def parse_addr(s):
            s = (s or "").strip()
            mm = re.match(r"^(.*?)\s*<([^>]+)>$", s)
            if mm:
                return [mm.group(1).strip(), mm.group(2).strip()]
            return ["", s]

        to_list = [t.strip() for t in re.split(r",", headers.get("to", "")) if t.strip()]
        # Global uid space: the store keeps one row per (account, uid), so
        # APPEND must not reuse a uid that another mailbox already holds.
        uid = max([mm["uid"] for mb in mbs.values() for mm in mb.get("messages", [])] + [0]) + 1
        mb.setdefault("messages", []).append({
            "uid": uid,
            "flags": flags or ["\\Seen"],
            "date": headers.get("date") or "Mon, 01 Jan 2024 00:00:00 +0000",
            "from": parse_addr(headers.get("from", "")),
            "to": to_list,
            "subject": headers.get("subject", ""),
            "text": body.strip(),
            "html": None,
            "attachments": [],
        })
        save_fixture(fx)
        self.send("%s OK [APPENDUID 1 %d] append completed\r\n" % (tag, uid))

    def uid_store(self, tag, spec, rest, name, mb, fx, mbs):
        mode = rest.split()[0].upper() if rest else "+FLAGS"
        flagset = re.findall(r"\\[A-Za-z]+", rest)
        silent = ".SILENT" in rest.upper()
        spec = (spec or "ALL").split(".")[0]   # strip the .SILENT modifier
        byuid = {m["uid"]: m for m in mb.get("messages", [])}
        for uid in search_uids(mb.get("messages", []), spec):
            msg = byuid.get(uid)
            if not msg:
                continue
            flags = list(msg.get("flags", []))
            if mode.startswith("+"):
                for f in flagset:
                    if f not in flags:
                        flags.append(f)
            else:
                flags = [f for f in flags if f not in flagset]
            msg["flags"] = flags
        save_fixture(fx)
        self.send("%s OK store%s\r\n" % (tag, "" if silent else ""))

    def uid_copy(self, tag, spec, target, name, mb, fx, mbs):
        target_name = unquote(target)
        target_match = next((n for n in mbs if n.lower() == target_name.lower()), None)
        if target_match is None:
            mbs[target_name] = {"name": target_name, "attributes": "\\HasNoChildren", "messages": []}
            target_match = target_name
        dst = mbs[target_match]
        # A \Deleted-hidden message with the same uid occupies the slot: the
        # copy replaces it (one row per account+uid in the client model).
        vis = set()
        hidden_idx = {}
        for i, m in enumerate(dst.get("messages", [])):
            if "\\Deleted" in m.get("flags", []):
                hidden_idx[m["uid"]] = i
            else:
                vis.add(m["uid"])
        for uid in search_uids(mb.get("messages", []), spec):
            msg = next((m for m in mb.get("messages", []) if m["uid"] == uid), None)
            if not msg or uid in vis:
                continue
            copy = dict(msg)
            copy.setdefault("_origin", name)
            copy.pop("_mailbox", None)
            if uid in hidden_idx:
                dst["messages"][hidden_idx[uid]] = copy
            else:
                dst.setdefault("messages", []).append(copy)
        save_fixture(fx)
        self.send("%s OK [COPYUID %d %s %s] copy completed\r\n" % (tag, 1, spec, spec))


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


def main():
    server = Server(("127.0.0.1", PORT), Handler)
    print("mock imap on 127.0.0.1:%d (fixture=%s)" % (PORT, FIXTURE), flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()
