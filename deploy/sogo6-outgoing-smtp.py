#!/usr/bin/env python3
"""Point sogo6-server's outgoing mail at Stalwart's authenticated `submissions` listener.

    python3 deploy/sogo6-outgoing-smtp.py <admin-user> <admin-pass> [--apply]

Stalwart's port 25 is the MX listener: it offers no AUTH, so mail that sogo6-server
hands over there without logging in is an unauthenticated message. It fails SPF/DMARC
for the sender's own domain and is classified as spam -> Junk Mail (the "why does
every webmail send land in Junk?" effect). The `submissions` listener (implicit TLS
on 465) takes AUTH PLAIN as the logged-in user; authenticated mail skips the spam
filter and lands in the INBOX.

Sets the system-wide *default domain settings* of sogo6-server (every domain that
does not override them inherits these), via the admin API only -- no SQL, no
restart: the running app picks the new settings up on the next send. Idempotent:
prints the current values, patches only when they differ, verifies by read-back.

Environment: SOGO_ADMIN_API overrides the API base
(default http://127.0.0.1:5001/api/admin/v1 -- the compose-published API port).
Stdlib only; runs on the API host or inside the sogo6-server container.
"""

import json
import os
import sys
import urllib.error
import urllib.request

BASE = os.environ.get("SOGO_ADMIN_API", "http://127.0.0.1:5001/api/admin/v1")
KEYS = (
    "SOGO_D_SMTP_SERVER",
    "SOGO_D_SMTP_PORT",
    "SOGO_D_SMTP_ENCRYPTION",
    "SOGO_D_SMTP_AUTH_MECH",
    "SOGO_D_MAIL_OUTGOING_TYPE",
)
# Values of sogo6-server's DomainSettings: encryption "SSL/TLS" = implicit TLS,
# auth mech "plain" = AUTH PLAIN with the logged-in user's own credentials.
WANT = {"SOGO_D_SMTP_PORT": 465, "SOGO_D_SMTP_ENCRYPTION": "SSL/TLS", "SOGO_D_SMTP_AUTH_MECH": "plain"}


def call(method: str, path: str, body: dict | None = None, token: str = "") -> tuple[int, object]:
    headers = {"Content-Type": "application/json", "Accept": "application/json"}
    if token:
        headers["Authorization"] = "Bearer " + token
    request = urllib.request.Request(  # noqa: S310 -- URL is the operator-set API base, never user input
        BASE + path, data=json.dumps(body).encode() if body is not None else None, method=method, headers=headers
    )
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))  # never the shell proxy
    try:
        with opener.open(request, timeout=60) as response:  # noqa: S310
            return response.status, json.loads(response.read().decode() or "null")
    except urllib.error.HTTPError as error:
        return error.code, error.read().decode()[:400]


def mail_settings(token: str, tag: str) -> dict:
    status, response = call("GET", "/config/domain-default", token=token)
    if status != 200 or not isinstance(response, dict):
        sys.exit(f"{tag}: GET /config/domain-default failed: {status} {response}")
    settings = response["data"]["MAIL_SETTINGS"]
    print(f"{tag}: {status}", {key: settings.get(key) for key in KEYS})
    return settings


def main() -> int:
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    user, password = sys.argv[1], sys.argv[2]
    apply = "--apply" in sys.argv

    status, response = call("POST", "/auth/login", {"username": user, "password": password})
    if status != 200 or not isinstance(response, dict):
        sys.exit(f"admin login failed: {status} {response}")
    token = response["data"]["jwt_token"]

    before = mail_settings(token, "before")
    missing = {key: value for key, value in WANT.items() if before.get(key) != value}
    if not missing:
        print("already converged: outgoing SMTP = Stalwart submissions :465, authenticated")
        return 0
    print("needed:", missing)
    if not apply:
        print("dry run -- re-run with --apply")
        return 0

    status, response = call("PATCH", "/config/domain-default", {"settings": {"MAIL_SETTINGS": WANT}}, token=token)
    code = response.get("error_code") if isinstance(response, dict) else response
    print("patch:", status, code)
    if status != 200 or code != "S000000":
        return 1
    after = mail_settings(token, "after")
    ok = all(after.get(key) == value for key, value in WANT.items())
    print("VERIFY", "OK" if ok else "MISMATCH")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
