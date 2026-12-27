"""Probe the mock IMAP EXPUNGE path in isolation (standalone mock on 19940)."""
import json
import os
import select
import socket
import subprocess
import time

env = dict(os.environ,
           SMOKE_FIXTURE="/tmp/mea-smoke-fixture.json",
           SMOKE_IMAP_PORT="19940",
           SMOKE_IMAP_LOG="/tmp/probe-imap.log")
p = subprocess.Popen(["python3", "tools/mock_imap.py"], env=env,
                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
time.sleep(0.7)
s = socket.create_connection(("127.0.0.1", 19940), timeout=5)
f = s.makefile("rwb")


def cmd(c):
    f.write((c + "\r\n").encode())
    f.flush()
    time.sleep(0.12)
    data = b""
    while True:
        r, _, _ = select.select([s], [], [], 0.25)
        if not r:
            break
        chunk = f.readline()
        if not chunk:
            break
        data += chunk
        if chunk.split(b" ")[0].startswith(b"A"):
            break
    return data.decode()


def trash_state():
    fx = json.load(open("/tmp/mea-smoke-fixture.json"))
    return [(mb["name"], [(m["uid"], m.get("flags")) for m in mb["messages"]])
            for mb in fx["mailboxes"] if mb["name"] == "Trash"]


cmd("A1 LOGIN t t")
print(cmd('A2 SELECT "Trash"').strip().splitlines()[-1])
print(cmd("A3 UID SEARCH ALL").strip().splitlines()[-1])
print(cmd("A4 UID STORE 4.SILENT +FLAGS (\\Deleted)").strip().splitlines()[-1])
print("after store:", trash_state())
print(cmd("A5 EXPUNGE").strip().splitlines()[-1])
print("after expunge:", trash_state())
print(open("/tmp/probe-imap.log").read())
s.close()
p.terminate()