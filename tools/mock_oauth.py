#!/usr/bin/env python3
"""Mock OAuth2 token endpoint (OAuth2 sprint, v0.6.0).

POST /token with a refresh-token grant returns a fixed access token; every
POST lands one line in SMOKE_OAUTH_LOG so the smoke suite can assert that
the client caches tokens (one refresh per expiry window, not per connection).
"""
import http.server
import os
import threading
import time

PORT = int(os.environ.get("SMOKE_OAUTH_PORT", "19935"))
LOG = os.environ.get("SMOKE_OAUTH_LOG", "/tmp/mea-smoke-oauth.log")
LOCK = threading.Lock()


def logline(msg):
    with LOCK:
        with open(LOG, "a") as f:
            f.write("%s %s\n" % (time.strftime("%H:%M:%S"), msg))


class Handler(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length).decode("utf-8", "replace")
        fields = dict(kv.split("=", 1) for kv in body.split("&") if "=" in kv)
        user = fields.get("refresh_token", "?")
        logline("token request refresh=%s client=%s" % (user, fields.get("client_id", "?")))
        payload = (b'{"access_token": "***", "token_type": "***", '
                   b'"expires_in": 3600}')
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def log_message(self, format, *args):
        pass


def main():
    server = http.server.ThreadingHTTPServer(("127.0.0.1", PORT), Handler)
    logline("LISTEN on %d" % PORT)
    print("mock oauth on %d" % PORT, flush=True)
    server.serve_forever()


if __name__ == "__main__":
    main()