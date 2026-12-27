#!/usr/bin/env python3
"""mock_pop3.py — RFC 1939 server for the provider sprint.

Serves the smoke fixture's INBOX over POP3: banner, CAPA, USER/PASS, STAT,
LIST, UIDL, RETR, DELE, RSET, NOOP, QUIT. Messages are rebuilt as RFC 822
from the fixture (text/plain only), UIDL = "U<uid>". DELE is honoured inside
the session (never-delete lives in the app, not here). Multi-line responses
terminate with a lone "." line.

Env: SMOKE_POP3_PORT (default 19936), SMOKE_POP3_LOG, SMOKE_FIXTURE.
"""

import json
import os
import socket
import threading

PORT = int(os.environ.get("SMOKE_POP3_PORT", "19936"))
LOG = os.environ.get("SMOKE_POP3_LOG", "/tmp/mea-smoke-pop3.log")
FIXTURE = os.environ.get("SMOKE_FIXTURE", "/tmp/mea-smoke-fixture.json")


def to_uid(arg: str) -> int:
    """UIDLs look like U<uid>; bare numbers also accepted."""
    a = arg.strip()
    return int(a[1:]) if a[:1].upper() == "U" and a[1:].isdigit() else int(a)


def log(msg: str) -> None:
    with open(LOG, "a", encoding="utf-8") as fh:
        fh.write(msg + "\n")


def inbox_messages():
    with open(FIXTURE, encoding="utf-8") as fh:
        fx = json.load(fh)
    msgs = []
    for mb in fx.get("mailboxes", []):
        # The POP3 account owns its own INBOX in the big-mailbox fixture.
        if mb.get("name") == "INBOX" and mb.get("account") == "pop3":
            msgs = mb.get("messages", [])
            break
    for mb in fx.get("mailboxes", []):
        if not msgs and mb.get("name") == "INBOX" and not mb.get("account"):
            msgs = mb.get("messages", [])
            break
    limit = int(os.environ.get("SMOKE_POP3_LIMIT", "0") or 0)
    return msgs[:limit] if limit else msgs


def rfc822(msg) -> bytes:
    frm = msg.get("from", ["", ""])
    name = frm[0] if isinstance(frm, list) and frm else ""
    addr = frm[1] if isinstance(frm, list) and len(frm) > 1 else ""
    to = ", ".join(msg.get("to", []) or [])
    subj = msg.get("subject", "")
    text = msg.get("text", "") or ""
    head = "\r\n".join([
        f"From: {name} <{addr}>",
        f"To: {to}",
        f"Subject: {subj}",
        f"Date: {msg.get('date', '')}",
        f"Message-ID: <u{msg.get('uid', 0)}@mock-pop3>",
        "MIME-Version: 1.0",
        "Content-Type: text/plain; charset=utf-8",
    ])
    body = text.replace("\r\n", "\n")
    lines = [("." + ln if ln.startswith(".") else ln) for ln in body.split("\n")]
    return (head + "\r\n\r\n" + "\r\n".join(lines) + "\r\n").encode("utf-8")


class Session:
    def __init__(self, conn: socket.socket):
        self.conn = conn
        self.rf = conn.makefile("rwb")
        self.msgs = inbox_messages()
        self.deleted = set()

    def alive(self):
        return [m for m in self.msgs if m["uid"] not in self.deleted]

    def send_line(self, line: str) -> None:
        self.rf.write((line + "\r\n").encode("utf-8"))
        self.rf.flush()

    def send_multiline(self, first: str, lines: list) -> None:
        self.send_line(first)
        for l in lines:
            self.send_line(l)
        self.send_line(".")

    def run(self) -> None:
        self.send_line("+OK mock-pop3 ready")
        while True:
            raw = self.rf.readline()
            if not raw:
                break
            line = raw.decode("utf-8", "replace").strip()
            if not line:
                continue
            log("pop3 > " + line)
            cmd, _, arg = line.partition(" ")
            cmd = cmd.upper()
            if cmd == "CAPA":
                self.send_multiline("+OK capability list",
                                    ["USER", "UIDL", "RETR", "DELE", "LIST",
                                     "STAT", "RSET", "NOOP", "QUIT"])
            elif cmd == "USER":
                self.user = arg
                self.send_line("+OK user accepted")
            elif cmd == "PASS":
                self.send_line("+OK logged in")
            elif cmd in ("STAT",):
                alive = self.alive()
                octets = sum(len(rfc822(m)) for m in alive)
                self.send_line(f"+OK {len(alive)} {octets}")
            elif cmd in ("LIST",):
                alive = self.alive()
                if arg:
                    uid = to_uid(arg)
                    m = next((x for x in alive if x["uid"] == uid), None)
                    if m is None:
                        self.send_line("-ERR no such message")
                    else:
                        self.send_line(f"+OK {uid} {len(rfc822(m))}")
                else:
                    self.send_multiline("+OK list follows",
                                        [f"{m['uid']} {len(rfc822(m))}" for m in alive])
            elif cmd == "UIDL":
                alive = self.alive()
                if arg:
                    uid = to_uid(arg)
                    self.send_line(f"+OK {uid} U{uid}")
                else:
                    self.send_multiline("+OK uidl follows",
                                        [f"{m['uid']} U{m['uid']}" for m in alive])
            elif cmd == "RETR":
                uid = to_uid(arg)
                m = next((x for x in self.alive() if x["uid"] == uid), None)
                if m is None:
                    self.send_line("-ERR no such message")
                else:
                    data = rfc822(m)
                    self.send_line(f"+OK {len(data)} octets")
                    self.rf.write(data)
                    self.rf.flush()
                    self.send_line(".")
            elif cmd == "DELE":
                self.deleted.add(int(arg))
                self.send_line("+OK marked deleted")
            elif cmd == "RSET":
                self.deleted.clear()
                self.send_line("+OK mailbox unlocked")
            elif cmd == "NOOP":
                self.send_line("+OK")
            elif cmd == "QUIT":
                self.send_line("+OK bye")
                break
            else:
                self.send_line("-ERR unknown command")
        self.conn.close()


def main() -> None:
    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", PORT))
    srv.listen(8)
    log(f"pop3: listening on {PORT}")
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=Session(conn).run, daemon=True).start()


if __name__ == "__main__":
    main()