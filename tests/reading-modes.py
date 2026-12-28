"""Run macOS WebKit against a loopback-only request recorder."""
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
import subprocess
import tempfile
import threading

requests = set()


class Recorder(BaseHTTPRequestHandler):
    def do_GET(self):
        requests.add(self.path)
        self.send_response(200)
        self.send_header("Content-Type", "text/css" if self.path.endswith("/style") else "image/png")
        self.end_headers()


with tempfile.TemporaryDirectory() as tmp, HTTPServer(("127.0.0.1", 0), Recorder) as server:
    binary = Path(tmp) / "reading-modes"
    subprocess.run(["swiftc", "Sources/UI/ReadingPane.swift", "tests/ReadingModes.swift",
                    "-o", binary], cwd=Path(__file__).resolve().parents[1], check=True)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    subprocess.run([binary, f"http://127.0.0.1:{server.server_port}"], check=True, timeout=30)
    for mode in ("htmlMedia", "fullWeb"):
        for resource in ("set", "background", "style", "font"):
            assert f"/{mode}/{resource}" in requests, requests
    assert all(path.startswith(("/htmlMedia/", "/fullWeb/")) and not path.endswith("/frame")
               for path in requests), requests
    print("Passed network checks")
