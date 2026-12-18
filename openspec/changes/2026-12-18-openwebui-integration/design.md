# Design: Open WebUI Integration

## Context

The MCP sidecar (`deploy/sogo6-mcp/server.py`) forwards the caller's SOGo6 bearer token to the facade (`/api/user/v1/agent/...`) and holds no credentials of its own. Tokens are per-user (`sogo_…`), scope-enforced facade-side (`S000513` on insufficient scope), and revocable. Open WebUI v0.13.5 runs in k8s ns `llm` at `ai.openedusuite.org` and speaks MCP over streamable HTTP. The sidecar is reachable on-box at `https://127.0.0.1:9443/mcp`; public exposure is issue #19's decision (recommendation filed: dedicated host-published port on vhrz2392, facade bearer auth as the security boundary either way).

## Goals / Non-Goals

Goals: one documented identity model (per-user `sogo_` tokens), a confirmation contract for write actions that survives Open WebUI's retry/re-execution bugs, and an explicit deferral of Keycloak.

Non-Goals: deciding ingress topology (#19), changing the facade or sidecar auth (shipped with #21), Open WebUI theming, multi-tenant Open WebUI organizations.

## Decisions

### D1: Per-user static `sogo_` tokens, not OAuth/Keycloak

Each SOGo user gets their own `sogo_` token (issued via `POST /api/user/v1/api-tokens`), stored in Open WebUI as a user-level MCP server secret. Rationale: Keycloak is not in prod; open-webui#34699 shows OAuth 401 handling is broken in current releases (a 401 never triggers a refresh, so sessions would silently die); static tokens have no refresh path to break. Tokens carry `expires_at` anyway (90-day rotation), which open-webui#34699 does not trigger but which bounds compromise. The facade is the enforcement point — the sidecar never validates tokens itself.

*Rejected:* shared service token (destroys per-user ACLs and audit); Keycloak JWT now (not in prod, and the OAuth path is broken upstream today).

### D2: Confirmation UX via a per-call confirmation flag + idempotency key

Write-capable tools are refused without a confirmation marker the user supplies per call (the sidecar's `X-Sogo-Confirm` header / tool argument shipped with #21). Open WebUI surfaces this as a confirm dialog before the tool call (open-webui#34743 asks for exactly this for trusted MCP apps). Because open-webui#35098 re-executes already-executed tool calls, every write tool call carries an idempotency key (the sidecar records it per session and rejects a replay of an already-executed key with the original result). open-webui#35217 (sub-agent first-run tool calls dropped) is documented as a client caveat: the first tool call in a fresh sub-agent session may need a manual re-prompt; the confirmation dialog is the retry point.

### D3: Ingress consumed, not decided

This change assumes a stable public MCP URL (issue #19) and requires only: TLS, no `auth_request` on the `/mcp` location (the facade enforces auth), and per-client token passthrough. If #19 lands as a host-published port, Open WebUI's MCP config points at `https://vhrz2392.hrz.uni-marburg.de:<port>/mcp` (or the vhost URL, if that is what #19 picks).

### D4: Read-only default stays the default

Tokens issued for Open WebUI agents default to `*:read` (shipped with #21). Write scope is added per user request, never by default. The confirmation flag cannot upgrade scope — it only confirms an action the token is already allowed to perform.

## Risks / Trade-offs

- **Token leakage via Open WebUI config**: a per-user token in Open WebUI's config is readable by anyone with admin access to that Open WebUI instance. Mitigation: 90-day expiry, revocation procedure documented, per-user scope is read-only by default.
- **Idempotency replay store**: the sidecar must remember executed idempotency keys per session (bounded LRU). Memory-only is acceptable for v1 — a restart re-arms at most the in-flight window.
- **open-webui#35217**: first-run sub-agent tool calls are dropped by the client; users must re-prompt once. Documented, not fixed here.

## Migration Plan

1. Land issue #19 ingress decision (out of scope here).
2. Issue per-user read-only tokens; configure Open WebUI MCP server per user (documented in `deploy/sogo6-mcp/README.md`).
3. Enable write scope per user on request; confirmations apply automatically.
4. Revisit Keycloak when it reaches production (tracked in `docs/THREAT-MODEL.md`).

## Open Questions

- Should write confirmations be per-call or per-session (batch of sends)? v1: per-call (matches open-webui#34743); revisit if UX is too heavy.
- Token rotation cadence: 90 days assumed; confirm with the SOGo6 operators.
