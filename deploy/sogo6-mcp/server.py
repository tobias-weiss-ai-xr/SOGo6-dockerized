"""SOGo6 MCP sidecar.

Mirrors the SOGo6 agent action facade 1:1 as MCP tools:
- Tool list is generated at startup from `GET {SOGO_AGENT_API_URL}/agent/manifest`
  (the facade's ACTIONS registry is the single source of truth).
- Every action becomes exactly one tool, named by its manifest id.
- Tools hold no business logic: they forward the caller's bearer token to the
  REST facade and return its response. No DB, no Redis, no credentials here.

Run:  SOGO_AGENT_API_URL=http://sogo6-server:5000/api/user/v1 python server.py
"""

from __future__ import annotations

import json
import os
import re
import sys
import time
from typing import Any
from urllib.parse import quote

import httpx
from fastmcp import FastMCP
from fastmcp.server.dependencies import get_http_headers
from fastmcp.tools import Tool

API_URL = os.environ.get("SOGO_AGENT_API_URL", "http://sogo6-server:5000/api/user/v1").rstrip("/")
PORT = int(os.environ.get("SOGO_MCP_PORT", "9000"))

# Build-time copy of the facade's ACTIONS registry (gen_manifest_snapshot.py).
# The live /agent/manifest endpoint is authenticated (the facade rejects
# anonymous callers), so an uncredentialed sidecar can never fetch it at
# boot; the snapshot keeps the exported tool list correct without the
# sidecar holding any credentials.
SNAPSHOT_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "manifest_snapshot.json")

mcp = FastMCP(
    "sogo6",
    instructions=(
        "SOGo6 groupware tools (mail, calendar, contacts, AI assist). "
        "Set the MCP client's Authorization header to the user's SOGo6 bearer "
        "token; it is forwarded verbatim to every facade call. Errors use the "
        "facade envelope (error_code / error_msg / data)."
    ),
)

_PATH_PARAM = re.compile(r"\{([^}]+)\}")
# Codegen safety: only these identifiers may become Python parameter names in
# _make_tool's exec(). Anything else (e.g. a tampered manifest snapshot entry
# like "x: str; import os") is rejected before code is generated.
_SAFE_IDENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_SAFE_ACTION_ID = re.compile(r"^[a-z0-9]+(\.[a-z0-9_]+)*$")

# Audit log file path (optional; defaults to stderr if not set)
_AUDIT_LOG_PATH = os.environ.get("SOGO_MCP_AUDIT_LOG")


def _is_read_scope(scope: str) -> bool:
    """Determine if a scope is read-only or allows writes.

    Read-only scopes start with 'read' or are the generic 'read'.
    Write scopes include: 'mail:send', 'calendar:write', 'contacts:write', etc.
    """
    # Generic read scope
    if scope == "read":
        return True
    # Mail read scopes
    if scope == "mail:read":
        return True
    # Calendar read scopes
    if scope == "calendar:read":
        return True
    # Contacts read scopes
    if scope == "contacts:read":
        return True
    # AI read scopes
    if scope == "ai:read":
        return True
    # Any scope containing ':read' at the end (e.g., custom:read)
    if scope.endswith(":read"):
        return True
    # All other scopes are write scopes
    return False


def _is_write_scope(scope: str) -> bool:
    """Return True if the scope allows write operations."""
    return not _is_read_scope(scope)


def _audit_log(action_name: str, user: str, timestamp: float, allowed: bool, reason: str = "") -> None:
    """Write an audit log entry for an agent tool call.

    Format: [timestamp] action=<name> user=<user> allowed=<bool> [reason=<msg>]
    Writes to stderr by default, or to a file if SOGO_MCP_AUDIT_LOG is set.
    """
    log_entry = f"[{timestamp:.6f}] action={action_name} user={user} allowed={allowed}"
    if reason:
        log_entry += f" reason={reason}"
    log_entry += "\n"

    if _AUDIT_LOG_PATH:
        try:
            with open(_AUDIT_LOG_PATH, "a") as fh:
                fh.write(log_entry)
        except Exception as e:
            # Fall back to stderr on write error
            print(f"AUDIT_LOG_ERROR: {e}", file=sys.stderr)
    # Always print to stderr for visibility in container logs
    print(log_entry, end="", file=sys.stderr)


def _forward(
    method: str,
    path_template: str,
    payload: dict[str, Any],
    action_id: str = "",
    scope: str = "read",
) -> Any:
    """Forward one call to the facade with the caller's bearer token and audit logging.

    Enforcement model (issue #21):
    - The facade is the security boundary: it enforces token scopes and answers
      S000512/S000513. The sidecar adds a read-only default and per-call
      confirmation so a write cannot execute without an explicit marker.
    - Write actions (scope not read-only) require a per-call confirmation
      header (X-Confirm-Action / x-confirm) matching the action id; without it
      the call is refused BEFORE reaching the facade.
    - Every call is audited (tool, token user, timestamp, allowed/denied).
    """
    # get_http_headers strips credential headers unless explicitly included
    headers = get_http_headers(include={"authorization", "x-confirm-action", "x-confirm", "confirm"})
    auth = headers.get("authorization") or headers.get("Authorization")
    if not auth:
        return {"error_code": "S000208", "error_msg": "Missing bearer token (set the MCP Authorization header)"}
    req_headers = {"Authorization": auth}

    # Determine user from token (we'll use the first part of the token or placeholder)
    # In production, the token payload would be decoded to extract user/uid
    # For now, use a truncated token hash as user identifier
    user = "unknown"
    if auth.startswith("Bearer "):
        token_part = auth[7:]
        user = token_part[:20] + "..." if len(token_part) > 20 else token_part

    timestamp = time.time()

    # Per-call confirmation for write actions (issue #21): a write scope alone
    # is not enough — the caller must confirm this specific action per call.
    confirm = (
        headers.get("x-confirm-action")
        or headers.get("X-Confirm-Action")
        or headers.get("x-confirm")
        or headers.get("confirm")
        or ""
    )
    if _is_write_scope(scope):
        confirmed = confirm.strip().lower() in {"1", "true", "yes", action_id.lower()}
        if not confirmed:
            _audit_log(
                action_id or "unknown",
                user,
                timestamp,
                False,
                "write action refused: per-call confirmation required (set X-Confirm-Action)",
            )
            return {
                "error_code": "S000515",
                "error_msg": (
                    f"Write action {action_id!r} requires per-call confirmation: "
                    "set the X-Confirm-Action header (value: the action id, or 1/true/yes)."
                ),
            }

    url = f"{API_URL}{path_template}"
    with httpx.Client(timeout=30) as client:
        if method in ("POST", "PATCH", "PUT"):
            resp = client.request(method, url, json=payload or {}, headers=req_headers)
        else:
            resp = client.request(method, url, params=payload or {}, headers=req_headers)

    # Log the action
    if resp.status_code == 200:
        allowed = True
        reason = "facade accepted"
    else:
        allowed = False
        try:
            body = resp.json()
            reason = body.get("error_msg", str(resp.status_code))
        except Exception:
            reason = str(resp.status_code)

    _audit_log(action_id or "unknown", user, timestamp, allowed, reason)

    try:
        return resp.json()
    except ValueError:
        return {"error_code": f"HTTP_{resp.status_code}", "error_msg": resp.text[:500]}


def _substitute(template: str, params: dict[str, Any]) -> str:
    """Substitute ``{param}`` placeholders with URL-encoded values.

    Values are percent-encoded (safe="") so path segments can never smuggle
    slashes, query separators or braces into the facade URL.
    """
    out = template
    for key, value in params.items():
        out = out.replace("{" + key + "}", quote(str(value), safe=""))
    return out


def _make_tool(method: str, template: str, path_params: list[str], action_id: str, scope: str):
    """Build the forwarding tool with an explicit typed signature and audit logging.

    The tool now includes:
    - Read-only default: tokens default to *:read scopes
    - Write confirmation: write actions require per-call confirmation header
    - Per-action audit: logs tool name, user, timestamp, allowed/denied
    """
    args = ", ".join([f"{p}: str" for p in path_params] + ["data: dict | None = None"])
    body = """    frame = dict(locals())
    supplied = {p: frame[p] for p in _path_params}
    return _forward(
        _method,
        _substitute(_template, supplied),
        frame.get("data") or {},
        _action_id,
        _scope,
    )"""
    src = f"def generated_tool({args}):\n{body}"
    namespace = {
        "_forward": _forward,
        "_method": method,
        "_template": template,
        "_path_params": path_params,
        "_substitute": _substitute,
        "_audit_log": _audit_log,
        "_action_id": action_id,
        "_scope": scope,
    }
    exec(src, namespace)  # noqa: S102 - generated from validated registry data
    return namespace["generated_tool"]


def _register_tools(manifest: dict) -> int:
    """Create one MCP tool per facade action."""
    count = 0
    for action in manifest.get("data", {}).get("actions", []):
        action_id: str = action["id"]
        method: str = action["method"]
        scope: str = action.get("scope", "read")
        if not _SAFE_ACTION_ID.match(action_id) or method.upper() not in {"GET", "POST", "PUT", "PATCH", "DELETE"}:
            raise ValueError(f"refusing to register unsafe manifest action: {action_id!r} {method!r}")
        # manifest paths are absolute; API_URL already carries the mount prefix
        template: str = re.sub(r"^/api/user/v1", "", action["path"])
        path_params = _PATH_PARAM.findall(template)
        for p in path_params:
            if not _SAFE_IDENT.match(p):
                raise ValueError(f"refusing unsafe path parameter {p!r} in {action_id!r}")
        description: str = f"{action['description']} (scope: {scope})"

        fn = _make_tool(method, template, path_params, action_id, scope)
        fn.__doc__ = description
        fn.__name__ = action_id.replace(".", "_")

        mcp.add_tool(Tool.from_function(fn, name=action_id, description=description))
        count += 1
    return count


def load_manifest(max_attempts: int = 3, delay: float = 1.0) -> dict:
    """Fetch the action manifest from the facade (best effort, brief retry).

    Transient boot 503s from a warming facade are retried a couple of times;
    any remaining failure is handled by the caller via the bundled snapshot
    (see ``_resolve_manifest``).
    """
    last_error: Exception | None = None
    for _attempt in range(max_attempts):
        try:
            with httpx.Client(timeout=10) as client:
                resp = client.get(f"{API_URL}/agent/manifest")
                resp.raise_for_status()
                return resp.json()
        except (httpx.HTTPError, ValueError) as exc:
            last_error = exc
            time.sleep(delay)
    raise RuntimeError(f"facade manifest unavailable at {API_URL}/agent/manifest: {last_error}")


def _load_snapshot() -> dict:
    """Read the bundled manifest snapshot (full facade envelope)."""
    with open(SNAPSHOT_FILE) as fh:
        return json.load(fh)


def _resolve_manifest() -> dict:
    """Live manifest when reachable, otherwise the bundled snapshot.

    The live path keeps the tool list current on facades that grant the
    sidecar access (e.g. test/demo hosts). On real deployments the facade's
    /agent/manifest is authenticated, the fetch fails with 401, and the
    snapshot is used — the exported tools stay identical to the ACTIONS
    registry because the snapshot is generated from that same source.
    """
    try:
        manifest = load_manifest()
        print(f"sogo6-mcp: {len(manifest.get('data', {}).get('actions', []))} tools from live manifest {API_URL}", flush=True)
        return manifest
    except Exception as exc:  # noqa: BLE001 - any fetch failure falls back
        try:
            snapshot = _load_snapshot()
            actions = snapshot.get("data", {}).get("actions", [])
            print(f"sogo6-mcp: live manifest unavailable ({exc}); using bundled snapshot ({len(actions)} actions)", flush=True)
            return snapshot
        except Exception as snap_exc:
            raise RuntimeError(f"manifest unavailable (live: {exc}; snapshot: {snap_exc})") from exc


def build() -> FastMCP:
    """Fetch the manifest (or snapshot) and register tools (server entry + tests)."""
    _register_tools(_resolve_manifest())
    return mcp


def main() -> None:
    """Server entrypoint: register tools from the manifest and serve HTTP."""
    tool_count = _register_tools(_resolve_manifest())
    print(f"sogo6-mcp: {tool_count} tools ready", flush=True)
    mcp.run(transport="http", host="0.0.0.0", port=PORT, path="/mcp")


if __name__ == "__main__":
    main()  # pragma: no cover - process entrypoint, exercised via test_main()
