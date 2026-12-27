#!/usr/bin/env python3
"""make_fixture.py — regenerate the mock mail fixture (big-mailbox sprint).

Writes the fixture JSON both mocks read:
- account "mock" (IMAP, port 19930): INBOX with 500 messages, a Junk folder
  with the spam already caught, Trash, Sent — the original ten fixture
  messages stay first so every existing smoke/GUI check still finds them.
- account "pop3" (POP3, port 19936): INBOX with 1000 messages.

Generated mail mixes "normal" (invoices, meetings, questions) with
"spam-like" (sale / promo / winner / casino / offer …) so the mock LLM's
keyword policy has something to move and flag. Deterministic: same seed in,
same fixture out; dates run newest-first from now.

Usage: python3 tools/make_fixture.py [path]   (default /tmp/mea-smoke-fixture.json)
"""
import json
import os
import sys
from datetime import datetime, timedelta, timezone

OUT = sys.argv[1] if len(sys.argv) > 1 else os.environ.get(
    "SMOKE_FIXTURE", "/tmp/mea-smoke-fixture.json")

ME = ["me@home.example"]

# The ten messages every earlier sprint was written against, verbatim.
ORIGINALS = {
    "INBOX": [
        {"uid": 1, "from": ["Promo Team", "promo@deals.example"], "to": ME,
         "subject": "Big winter sale — 70% off!",
         "text": "Only today: everything 70% off. Promo code WINTER.",
         "flags": ["\\Seen"], "date": "Mon, 07 Dec 2026 09:12:00 +0300"},
        {"uid": 2, "from": ["Billing Dept", "billing@bigcorp.example"], "to": ME,
         "subject": "Invoice 2211 due Friday",
         "text": "Please settle invoice 2211 before the deadline on Friday.",
         "flags": ["\\Seen"], "date": "Mon, 07 Dec 2026 10:02:00 +0300"},
        {"uid": 3, "from": ["John Doe", "john.doe@example.com"], "to": ME,
         "subject": "Re: Lunch on Friday?",
         "text": "Works for me — 12:30 at the usual place. Question: bring the laptop?",
         "flags": ["\\Seen"], "date": "Mon, 07 Dec 2026 11:40:00 +0300",
         # v0.25.6: served as an ENVELOPE literal — the FETCH then carries
         # two literals (ENVELOPE + BODY.PEEK[]); the GUI source-view case
         # opens exactly this message.
         "subject_literal": True},
        {"uid": 4, "from": ["Newsletter Desk", "news@example.org"], "to": ME,
         "subject": "Weekly newsletter: deal of the day",
         "text": "This week's newsletter: a new deal, a casino bonus and a lucky draw.",
         "flags": ["\\Seen"], "date": "Mon, 07 Dec 2026 08:15:00 +0300"},
    ],
    "Junk": [
        {"uid": 9, "from": ["Casino Royale", "win@casino.example"], "to": ME,
         "subject": "You are the lucky winner!",
         "text": "Claim your winner bonus — casino table open all night.",
         "flags": ["\\Seen"], "date": "Sun, 06 Dec 2026 21:00:00 +0300"},
        {"uid": 4, "from": ["Newsletter Desk", "news@example.org"], "to": ME,
         "subject": "Weekly newsletter: deal of the day",
         "text": "This week's newsletter: a new deal, a casino bonus and a lucky draw.",
         "flags": ["\\Seen"], "date": "Mon, 07 Dec 2026 08:15:00 +0300"},
    ],
    "Sent": [
        {"uid": 10, "from": [ME[0], "me@home.example"], "to": ["john.doe@example.com"],
         "subject": "Re: Lunch on Friday?", "text": "Confirmed — see you at 12:30.",
         "flags": ["\\Seen", "\\Flagged"], "date": "Mon, 07 Dec 2026 12:00:00 +0300"},
        {"uid": 11, "from": [ME[0], "me@home.example"], "to": ["team@example.org"],
         "subject": "Project update", "text": "Status report attached; nothing urgent.",
         "flags": ["\\Seen"], "date": "Mon, 07 Dec 2026 12:30:00 +0300"},
        {"uid": 12, "from": [ME[0], "me@home.example"], "to": ["billing@bigcorp.example"],
         "subject": "Invoice 2211 paid", "text": "Settled invoice 2211, thanks.",
         "flags": ["\\Seen"], "date": "Mon, 07 Dec 2026 13:00:00 +0300"},
        {"uid": 13, "from": [ME[0], "me@home.example"], "to": ["john.doe@example.com"],
         "subject": "Smoke implicit", "text": "Implicit send used by the smoke suite.",
         "flags": ["\\Seen"], "date": "Mon, 07 Dec 2026 13:20:00 +0300"},
    ],
}

SPAM_SENDERS = [
    ["Promo Team", "promo@deals.example"],
    ["Deals Desk", "deals@shop.example"],
    ["Casino Royale", "win@casino.example"],
    ["Lucky Draw Ltd", "lucky@draw.example"],
    ["Newsroom", "news@example.org"],
]
SPAM_SUBJECTS = [
    "Huge {n}% off everything — sale ends today",
    "You are the lucky winner of our promo",
    "Special offer: casino bonus inside",
    "Deal of the day — {n}% discount",
    "Weekly newsletter: fresh deals and promos",
    "Last chance: our biggest sale of the season",
]
NORMAL_SENDERS = [
    ["John Doe", "john.doe@example.com"],
    ["Jane Roe", "jane.roe@example.com"],
    ["Billing Dept", "billing@bigcorp.example"],
    ["Anna Petrova", "anna.petrova@example.com"],
    ["Sam Lee", "sam.lee@example.com"],
    ["Team", "team@example.org"],
]
NORMAL_SUBJECTS = [
    "Q3 budget review",
    "Invoice {n} due soon",
    "Meeting Friday — agenda attached",
    "Question about the contract",
    "Urgent: deadline moved to Friday",
    "Project update: status green",
    "Re: lunch on Friday?",
    "Договор: правки во вложении",
    "Offsite notes and next steps",
    "Onboarding checklist for the new hire",
]
FRIENDLY = ["Hi,", "Thanks for the note.", "Best regards,"]


def msg(uid, frm, subj, body, date, flagged=False, subject_literal=False):
    m = {
        "uid": uid, "from": frm, "to": ME, "subject": subj, "text": body,
        "flags": ["\\Seen", "\\Flagged"] if flagged else ["\\Seen"],
        "html": None, "attachments": [], "date": date,
    }
    if subject_literal:
        # v0.25.6: the mock serves this ENVELOPE subject as an RFC 3501
        # literal — the FETCH then carries two literals (ENVELOPE +
        # BODY.PEEK[]), the multi-literal path the pre-fix parser mangled
        # (stored raw = "{n}", source view empty).
        m["subject_literal"] = True
    return m


def rfc_date(dt):
    return dt.strftime("%a, %d %b %Y %H:%M:%S +0300")


def generate(n, first_uid, base, spam_every=3):
    """n messages, newest-first from `base`; every spam_every-th is spam-like."""
    out = []
    now = base
    for i in range(n):
        dt = now - timedelta(hours=3 * i)
        if i % spam_every == spam_every - 1:
            k = i // spam_every
            frm = SPAM_SENDERS[k % len(SPAM_SENDERS)]
            subj = SPAM_SUBJECTS[k % len(SPAM_SUBJECTS)].format(n=10 + (k * 7) % 85)
            body = ("Dear friend, " + FRIENDLY[k % 3] + " "
                    "Our sale/promo/offer desk has a discount and a deal for you — "
                    "winner bonus, casino promo and a lucky newsletter inside.")
            out.append(msg(first_uid + i, frm, subj, body, rfc_date(dt),
                           subject_literal=(i % 64 == 0)))
        else:
            k = i // 1
            frm = NORMAL_SENDERS[k % len(NORMAL_SENDERS)]
            subj = NORMAL_SUBJECTS[k % len(NORMAL_SUBJECTS)].format(n=2211 + k)
            body = (FRIENDLY[k % 3] + " Short normal mail about the plan, the invoice "
                    "or a meeting — a quiet mail, nothing urgent today. "
                    "Best regards, " + frm[0])
            flagged = ("deadline" in subj.lower() or "urgent" in subj.lower()
                       or "meeting" in subj.lower())
            out.append(msg(first_uid + i, frm, subj, body, rfc_date(dt), flagged=flagged,
                           subject_literal=(i % 64 == 0)))
    return out


def main():
    base = datetime(2026, 12, 15, 12, 0, 0, tzinfo=timezone(timedelta(hours=3)))
    inbox = ORIGINALS["INBOX"] + generate(496, 100, base)          # 500 total
    # Uids are unique per account (the store keys on (account, uid)), so the
    # original hand-written messages get their own high ranges per mailbox.
    junk = ([dict(m, uid=9000 + i) for i, m in enumerate(ORIGINALS["Junk"])]
            + generate(8, 900, base, spam_every=1))
    sent = [dict(m, uid=8000 + i) for i, m in enumerate(ORIGINALS["Sent"])]
    pop = generate(1000, 2000, base)
    fx = {"mailboxes": [
        {"name": "INBOX", "account": "mock", "messages": inbox},
        {"name": "Junk", "account": "mock", "messages": junk},
        {"name": "Trash", "account": "mock", "messages": []},
        {"name": "Sent", "account": "mock", "messages": sent},
        {"name": "INBOX", "account": "pop3", "messages": pop},
    ]}
    with open(OUT, "w", encoding="utf-8") as f:
        json.dump(fx, f, ensure_ascii=False)
    print("fixture %s: %s" % (OUT, [(m["name"], m["account"], len(m["messages"]))
                                    for m in fx["mailboxes"]]))


if __name__ == "__main__":
    main()