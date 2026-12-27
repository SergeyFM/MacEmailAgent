#!/usr/bin/env python3
"""Mock submission SMTP server (sending sprint).

Two listeners, like a real provider pair:
  SMOKE_SMTP_PORT       plain  (587 style — advertises STARTTLS)
  SMOKE_SMTP_TLS_PORT   implicit TLS (465 style — wraps on accept)

Submitted messages are written as .eml files into SMOKE_SMTP_OUTBOX; every
command line lands in SMOKE_SMTP_LOG so the smoke suite can assert the
protocol walk (EHLO / STARTTLS / AUTH PLAIN / MAIL FROM / DATA).

A self-signed certificate is generated with openssl on first run; without
openssl the plain listener simply does not advertise STARTTLS and the
client falls back to plain submission.
"""
import base64
import os
import socket
import ssl
import subprocess
import threading
import time

PORT = int(os.environ.get("SMOKE_SMTP_PORT", "19933"))
TLS_PORT = int(os.environ.get("SMOKE_SMTP_TLS_PORT", "19934"))
OUTBOX = os.environ.get("SMOKE_SMTP_OUTBOX", "/tmp/mea-smoke-smtp")
LOG = os.environ.get("SMOKE_SMTP_LOG", "/tmp/mea-smoke-smtp.log")
CERT = "/tmp/mea-smoke-smtp-cert.pem"
KEY = "/tmp/mea-smoke-smtp-key.pem"


def make_cert():
    if os.path.exists(CERT) and os.path.exists(KEY):
        return True
    try:
        subprocess.run(["openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes",
                        "-keyout", KEY, "-out", CERT, "-days", "2", "-subj", "/CN=mock-smtp"],
                       check=True, capture_output=True)
        return True
    except Exception:
        return False


HAS_CERT = make_cert()
os.makedirs(OUTBOX, exist_ok=True)
_counter = [0]
_lock = threading.Lock()


def logline(msg):
    with _lock:
        with open(LOG, "a") as f:
            f.write("%s %s\n" % (time.strftime("%H:%M:%S"), msg))


class SMTPHandler:
    def __init__(self, conn, implicit_tls):
        self.conn = conn
        self.rf = conn.makefile("rwb")
        self.implicit_tls = implicit_tls
        self.in_data = False
        self.data_lines = []
        self.subject = ""
        self.mail_from = ""
        self.rcpts = []
        self.auth_state = 0

    def send(self, text):
        self.rf.write(text.encode("utf-8"))
        self.rf.flush()

    def _peek_tls(self):
        """Plain listener: wrap on accept when the first byte is a TLS
        handshake record (0x16) — lets one port serve both styles."""
        if self.implicit_tls or not HAS_CERT:
            return False
        try:
            self.conn.settimeout(2.0)
            head = self.conn.recv(1, socket.MSG_PEEK)
            return head == b"\x16"
        except Exception:
            return False
        finally:
            self.conn.settimeout(None)

    def serve(self):
        if self.implicit_tls or self._peek_tls():
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ctx.load_cert_chain(CERT, KEY)
            self.conn = ctx.wrap_socket(self.conn, server_side=True)
            self.rf = self.conn.makefile("rwb")
            logline("CONNECT tls")
        else:
            self.rf = self.conn.makefile("rwb")
            logline("CONNECT plain")
        self.send("220 mock-smtp ESMTP ready\r\n")
        while True:
            raw = self.rf.readline()
            if not raw:
                break
            line = raw.decode("utf-8", "replace").rstrip("\r\n")
            if self.in_data:
                if line == ".":
                    self.in_data = False
                    self.finish_data()
                    self.send("250 OK queued\r\n")
                else:
                    self.data_lines.append(line[1:] if line.startswith("..") else line)
                continue
            logline(line)
            if not self.handle(line):
                break
        try:
            self.conn.close()
        except Exception:
            pass

    def handle(self, line):
        upper = line.upper()
        if upper.startswith("EHLO") or upper.startswith("HELO"):
            feats = "250-mock-smtp\r\n250-AUTH PLAIN LOGIN XOAUTH2\r\n"
            if HAS_CERT and not self.implicit_tls:
                feats += "250-STARTTLS\r\n"
            feats += "250 OK\r\n"
            self.send(feats)
            return True
        if upper.startswith("STARTTLS"):
            if not HAS_CERT:
                self.send("454 TLS not available\r\n")
                return True
            self.send("220 Ready to start TLS\r\n")
            ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
            ctx.load_cert_chain(CERT, KEY)
            self.rf.close()
            self.conn = ctx.wrap_socket(self.conn, server_side=True)
            self.rf = self.conn.makefile("rwb")
            self.implicit_tls = True
            logline("STARTTLS negotiated")
            return True
        if upper.startswith("AUTH XOAUTH2"):
            logline("AUTH XOAUTH2 accepted")
            self.send("235 OK\r\n")
            return True
        if upper.startswith("AUTH PLAIN"):
            try:
                ident = base64.b64decode(line.split(" ", 2)[2]).decode("utf-8")
                user = ident.split("\0")[1] if "\0" in ident else ident
            except Exception:
                user = "?"
            logline("AUTH PLAIN as %s" % user)
            self.send("235 OK\r\n")
            return True
        if upper.startswith("AUTH LOGIN"):
            self.auth_state = 1
            self.send("334 VXNlcm5hbWU6\r\n")
            return True
        if self.auth_state == 1:
            self.auth_state = 2
            try:
                self.auth_user = base64.b64decode(line.strip()).decode("utf-8")
            except Exception:
                self.auth_user = "?"
            self.send("334 UGFzc3dvcmQ6\r\n")
            return True
        if self.auth_state == 2:
            self.auth_state = 0
            try:
                base64.b64decode(line.strip()).decode("utf-8")
            except Exception:
                pass
            logline("AUTH LOGIN as %s" % getattr(self, "auth_user", "?"))
            self.send("235 OK\r\n")
            return True
        if upper.startswith("MAIL FROM"):
            self.mail_from = line
            self.send("250 OK\r\n")
            return True
        if upper.startswith("RCPT TO"):
            self.rcpts.append(line)
            self.send("250 OK\r\n")
            return True
        if upper.startswith("DATA"):
            self.in_data = True
            self.data_lines = []
            self.send("354 End data with <CR><LF>.<CR><LF>\r\n")
            return True
        if upper.startswith("RSET"):
            self.in_data = False
            self.data_lines = []
            self.send("250 OK\r\n")
            return True
        if upper.startswith("QUIT"):
            self.send("221 Bye\r\n")
            return False
        if upper.startswith("NOOP"):
            self.send("250 OK\r\n")
            return True
        self.send("250 OK\r\n")
        return True

    def finish_data(self):
        payload = "\r\n".join(self.data_lines)
        for dl in self.data_lines:
            if dl.lower().startswith("subject:"):
                self.subject = dl.split(":", 1)[1].strip()
                break
        with _lock:
            _counter[0] += 1
            n = _counter[0]
        safe = "".join(c if c.isalnum() or c in "-_." else "_" for c in self.subject)[:40]
        name = "%03d-%s.eml" % (n, safe or "message")
        path = os.path.join(OUTBOX, name)
        with open(path, "w") as f:
            f.write(payload + "\r\n")
        logline("DATA %d bytes rcpt=%s -> %s" % (len(payload), ",".join(self.rcpts), name))


def serve(port, implicit_tls):
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.bind(("127.0.0.1", port))

    def loop():
        sock.listen(16)
        while True:
            conn, _ = sock.accept()
            threading.Thread(target=lambda c=conn: SMTPHandler(c, implicit_tls).serve(),
                             daemon=True).start()

    threading.Thread(target=loop, daemon=True).start()
    logline("LISTEN %s on %d" % ("tls" if implicit_tls else "plain", port))
    return sock


def main():
    t1 = serve(PORT, False)
    t2 = serve(TLS_PORT, True) if HAS_CERT else None
    print("mock smtp plain on %d, tls on %s" % (PORT, TLS_PORT if HAS_CERT else "-"), flush=True)
    while True:
        time.sleep(3600)


if __name__ == "__main__":
    main()