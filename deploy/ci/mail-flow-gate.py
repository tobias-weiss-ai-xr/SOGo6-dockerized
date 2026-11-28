#!/usr/bin/env python3
"""Mail-flow gate: authenticated SMTP submission through sogo6-stalwart -> IMAP delivery.

The path the password-reset mail and the users' outgoing mail depend on. Run it
against the CI stack (deploy/.github/workflows test.yml) or a live box:

  SENDER_PASS=... RCPT_PASS=... python3 deploy/ci/mail-flow-gate.py

Defaults follow docker-compose.yaml's published ports; ports ending in 465 use
implicit TLS, everything else STARTTLS. Exit 0 = delivered to INBOX, 2 = delivered
but filed as junk (DMARC/SPF of the test domain), 1 = not delivered.
"""
import imaplib, os, smtplib, ssl, sys, time
from email.message import EmailMessage
g = os.environ.get
smtp_host, smtp_port = g("SMTP_HOST", "127.0.0.1"), int(g("SMTP_PORT", "20465"))
imap_host, imap_port = g("IMAP_HOST", "127.0.0.1"), int(g("IMAP_PORT", "20143"))
sender, spass, rcpt, rpass = g("SENDER", "noreply@example.org"), g("SENDER_PASS", ""), g("RCPT", "testuser@example.org"), g("RCPT_PASS", "")
subject = f"mail-flow gate {int(time.time())}"
msg = EmailMessage(); msg["From"], msg["To"], msg["Subject"] = sender, rcpt, subject
msg.set_content("SMTP -> Stalwart -> IMAP gate\n")
ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
if smtp_port in (465, 20465):  # implicit TLS (submission)
    s = smtplib.SMTP_SSL(smtp_host, smtp_port, context=ctx, timeout=30)
else:  # STARTTLS
    s = smtplib.SMTP(smtp_host, smtp_port, timeout=30)
with s:
    s.ehlo()
    if smtp_port not in (465, 20465):
        s.starttls(context=ctx); s.ehlo()
    if spass: s.login(sender, spass)
    s.send_message(msg)
print(f"submitted via {smtp_host}:{smtp_port} as {sender} -> {rcpt}")
deadline = time.time() + 60; found = None
while time.time() < deadline and not found:
    try:
        im = imaplib.IMAP4(imap_host, imap_port); im.login(rcpt, rpass)
        for folder in ("INBOX", '"Junk Mail"', "Trash"):
            typ, _ = im.select(folder, readonly=True)
            if typ != "OK": continue
            ids = im.search(None, "HEADER", "SUBJECT", f'"{subject}"')[1][0].split()
            if ids: found = folder; break
        im.logout()
    except imaplib.IMAP4.error as e:
        print("imap:", e); break
    if not found: time.sleep(3)
if not found:
    print("FAIL: message not delivered within 60s"); sys.exit(1)
print(f"PASS: delivered to {found}")
sys.exit(0 if found == "INBOX" else 2)
