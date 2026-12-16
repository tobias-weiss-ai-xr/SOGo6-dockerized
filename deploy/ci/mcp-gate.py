#!/usr/bin/env python3
"""MCP gate: the sogo6-mcp sidecar end to end, through whatever front door is given.

Proves, in order, with nothing but the stdlib:
  1. initialize + tools/list  -> a session and exactly EXPECTED_TOOLS tools,
     generated from the agent manifest (the facade's ACTIONS registry).
  2. a per-user sogo_ token (minted here via login -> POST /api-tokens, revoked
     at the end) reads as that user: contacts, and mail folders through IMAP -
     the check that catches a token whose user session lacks the mail login.
  3. negative controls through the SAME door: no bearer -> S000208, garbage
     bearer -> S000512. A proxy that drops the Authorization header, or an MCP
     that forgot to forward it, fails here loudly instead of passing silently.

Run it against CI (compose, --profile agents) or a live box (nginx front door):

  MCP_URL=http://127.0.0.1:9000/mcp API_URL=http://127.0.0.1:5001/api/user/v1 \
  GATE_USER=testuser@example.org USER_PASS=$SEED_USER_PASS python3 deploy/ci/mcp-gate.py

Defaults follow docker-compose.yaml. Exit 0 = all checks hold, 1 = a check
failed, 2 = the stack is not reachable / login impossible.
"""
import json
import os
import ssl
import sys
import time
import urllib.error
import urllib.request

g = os.environ.get
MCP_URL = g("MCP_URL", "http://127.0.0.1:9000/mcp")
API_URL = g("API_URL", "http://127.0.0.1:5001/api/user/v1")
GATE_USER, PASS = g("GATE_USER", "testuser@example.org"), g("USER_PASS", "")  # not USER: USER is the shell's own variable
EXPECT_TOOLS = int(g("EXPECT_TOOLS", "27"))
READ_TOOL, READ_ARGS = "contacts.search", {"data": {"q": GATE_USER.split("@")[0][:3]}}
TLS_SKIP = g("TLS_SKIP", "0") == "1"  # self-signed front door on a live box

_ctx = ssl.create_default_context()
if TLS_SKIP:
    _ctx.check_hostname, _ctx.verify_mode = False, ssl.CERT_NONE


def _post(url, body, headers=None, timeout=30):
    """POST JSON; returns (status, headers, text). Never raises on HTTP errors."""
    h = {"Content-Type": "application/json"}
    h.update(headers or {})
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers=h, method="POST")
    try:
        with urllib.request.urlopen(req, timeout=timeout, context=_ctx) as r:
            return r.status, dict(r.headers), r.read().decode()
    except urllib.error.HTTPError as e:
        return e.code, dict(e.headers), e.read().decode()
    except (urllib.error.URLError, OSError) as e:
        return 0, {}, str(e)


def _rpc(body, sess=None, auth=None):
    """One MCP JSON-RPC call (streamable HTTP: JSON or SSE-framed reply)."""
    h = {"Accept": "application/json, text/event-stream"}
    if sess:
        h["Mcp-Session-Id"] = sess
    if auth:
        h["Authorization"] = auth
    status, headers, text = _post(MCP_URL, body, h)
    parsed = None
    for line in text.splitlines():  # SSE framing: "data: {...}"
        if line.startswith("data:"):
            parsed = json.loads(line[5:].strip())
            break
    if parsed is None:
        try:
            parsed = json.loads(text)
        except ValueError:
            parsed = {"raw": text[:300]}
    return status, headers, parsed


def _tool_error_code(sess, name, args, auth):
    """Call a tool; return the facade error_code from the tool result text."""
    _, _, r = _rpc({"jsonrpc": "2.0", "id": int(time.time() * 1000) % 100000, "method": "tools/call",
                    "params": {"name": name, "arguments": args}}, sess, auth)
    try:
        return json.loads(r["result"]["content"][0]["text"]).get("error_code")
    except (KeyError, IndexError, TypeError, ValueError):
        return f"UNPARSED:{str(r)[:120]}"


def _fail(msg, code=1):
    print(f"FAIL: {msg}")
    sys.exit(code)


def _mint_token(voucher, scopes=("mail:read", "calendar:read", "contacts:read")):
    """POST /api-tokens as the logged-in user; the raw sogo_ token is returned once."""
    status, _, text = _post(f"{API_URL}/api-tokens", {"label": "mcp-gate", "scopes": list(scopes)},
                            {"Authorization": f"Bearer {voucher}"})
    try:
        d = json.loads(text)["data"]
        return status, d["token"], d["id"]
    except (KeyError, TypeError, ValueError):
        return status, None, None


def _revoke_token(voucher, token_id):
    """DELETE /api-tokens/{id}: a gate run must not leave credentials behind on a live box."""
    req = urllib.request.Request(f"{API_URL}/api-tokens/{token_id}", method="DELETE",
                                 headers={"Authorization": f"Bearer {voucher}"})
    try:
        with urllib.request.urlopen(req, timeout=30, context=_ctx) as r:
            return r.status
    except urllib.error.HTTPError as e:
        return e.code
    except (urllib.error.URLError, OSError):
        return 0


def main() -> int:
    checks = 0

    # ── 0. reachability + login ───────────────────────────────────────────────
    status, _, text = _post(f"{API_URL}/auth/login", {"username": GATE_USER, "password": PASS})
    try:
        voucher = json.loads(text)["data"]["jwt_token"]
    except (KeyError, TypeError, ValueError):
        voucher = None
    if status != 200 or not voucher:
        print(f"::error::login as {GATE_USER} at {API_URL}/auth/login -> HTTP {status} {text[:160]}")
        return 2
    print(f"login {GATE_USER} -> voucher ok")

    # ── 1. initialize + tools/list ────────────────────────────────────────────
    status, headers, r = _rpc({"jsonrpc": "2.0", "id": 1, "method": "initialize",
                               "params": {"protocolVersion": "2025-06-18", "capabilities": {},
                                          "clientInfo": {"name": "mcp-gate", "version": "0"}}})
    sess = headers.get("Mcp-Session-Id") or headers.get("mcp-session-id")
    if status != 200 or not sess:
        _fail(f"initialize at {MCP_URL} -> HTTP {status}, session={bool(sess)} {str(r)[:160]}", 2)
    server = (r.get("result") or {}).get("serverInfo", {}).get("name")
    print(f"initialize -> 200, session, server={server}")
    checks += 1

    status, _, r = _rpc({"jsonrpc": "2.0", "id": 2, "method": "tools/list"}, sess)
    tools = (r.get("result") or {}).get("tools", [])
    names = sorted(t["name"] for t in tools)
    if status != 200 or len(tools) != EXPECT_TOOLS:
        _fail(f"tools/list -> {len(tools)} tools, expected {EXPECT_TOOLS}: {names}")
    if READ_TOOL not in names:
        _fail(f"tools/list lacks {READ_TOOL}")
    print(f"tools/list -> {len(tools)} tools (expected {EXPECT_TOOLS})")
    checks += 1

    # ── 2. negative controls FIRST: prove the door enforces auth ─────────────
    code = _tool_error_code(sess, READ_TOOL, READ_ARGS, None)
    if code != "S000208":
        _fail(f"no bearer -> {code}, expected S000208 (the door/MCP must refuse, not forward anonymously)")
    print("no bearer      -> S000208 refused")
    checks += 1

    code = _tool_error_code(sess, READ_TOOL, READ_ARGS, "Bearer sogo_not-a-real-token")
    if code != "S000512":
        _fail(f"garbage bearer -> {code}, expected S000512")
    print("garbage bearer -> S000512 refused")
    checks += 1

    # ── 3. a real per-user read with a freshly minted scoped token ───────────
    status, token, token_id = _mint_token(voucher)
    if not token:
        _fail(f"POST /api-tokens -> HTTP {status}, no token returned")
    code = _tool_error_code(sess, READ_TOOL, READ_ARGS, f"Bearer {token}")
    if code != "S000000":
        _fail(f"{READ_TOOL} with a valid read token -> {code}, expected S000000")
    print(f"{READ_TOOL} with a per-user sogo_ token -> S000000")
    checks += 1

    # The regression this gate exists for: the token must carry the user's mail
    # login, or every mail/calendar read fails with S000310 while auth and
    # scope checks pass (IMAP asked to log in as ""). The stack's test user has
    # a real mailbox (mail-flow-gate delivers into it), so folders must list.
    code = _tool_error_code(sess, "mail.folders.list", {}, f"Bearer {token}")
    if code != "S000000":
        _fail(f"mail.folders.list with a mail:read token -> {code}, expected S000000 "
              f"(S000310 = token user lacks the IMAP login, the user session is not credential-complete)")
    print("mail.folders.list with the token -> S000000 (IMAP login carried by the token)")
    checks += 1

    # ── 4. scope enforcement through the same door: a read token must not send ─
    code = _tool_error_code(sess, "mail.send",
                            {"data": {"to": [GATE_USER], "subject": "mcp-gate", "body": "x"}}, f"Bearer {token}")
    if code != "S000513":
        _fail(f"read-only token -> mail.send = {code}, expected S000513 (scope enforced)")
    print("read-only token -> mail.send S000513 (scope enforced)")
    checks += 1

    # last use of the token is over: do not leave a credential behind on a live box
    status = _revoke_token(voucher, token_id)
    if status != 200:
        _fail(f"DELETE /api-tokens/{token_id} -> HTTP {status} (gate token not revoked)")
    print("gate token revoked")

    print(f"MCP gate PASSED: {checks} checks via {MCP_URL}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
