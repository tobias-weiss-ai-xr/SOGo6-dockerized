# Proposal: Open WebUI Integration

## Why

The SOGo6 MCP sidecar is live on vhrz2392 (nginx `location /mcp`, 27 tools, per-user `sogo_` bearer tokens, 7-check gate in `deploy/ci/mcp-gate.py`), and Open WebUI runs at `ai.openedusuite.org` (k8s ns `llm`, v0.13.5). Users want SOGo mail/calendar/contacts inside Open WebUI conversations — with identity tied to the individual SOGo user, not a shared service account, and with write actions gated by explicit confirmation. Today nothing wires the two together: no documented identity flow, no ingress decision, no confirmation UX contract. This change defines all three.

## What Changes

- **Identity**: Open WebUI authenticates to the MCP endpoint with per-user static `sogo_` bearer tokens (one token per SOGo user, stored as a user-level secret in Open WebUI's MCP config). Keycloak JWT is explicitly deferred — Keycloak is not in production (see `docs/THREAT-MODEL.md`); the design keeps the door open for it.
- **Ingress**: external exposure of `/mcp` is a host-level decision tracked separately (issue #19); this change consumes it as a stable URL and does not decide port/vhost/tunnel here.
- **Confirmation UX**: write-capable MCP tools (`mail.send`, calendar/contacts writes) require an explicit per-call confirmation from the Open WebUI user before execution — aligned with open-webui#34743 ("per-call confirmation for trusted MCP apps") and the read-only-by-default policy shipped with #21 (issue tobias-weiss-ai-xr/SOGo6-dockerized#21).
- **Client caveats**: the design accounts for open-webui#34699 (OAuth 401 never refreshes — not triggered by static tokens, but `expires_at` is set on issued tokens anyway), open-webui#35217 (sub-agent first-run tool calls dropped), and open-webui#35098 (already-executed tool calls re-executed — the dangerous one for `mail.send`, addressed with an idempotency key).

## Impact

- Affected specs: `agent-mcp-client` (new capability: Open WebUI ↔ MCP contract).
- Affected code: none yet — this is the design artifact. Implementation tasks are enumerated in `tasks.md` and land behind this change's approval.
- Dependencies: issue #19 (ingress) provides the public URL; issue #21 (prompt-injection hardening, already merged) provides the read-only default and per-call confirmation flag the confirmation UX builds on.
