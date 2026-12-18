# agent-mcp-client Delta Spec

## Purpose

Defines the Open WebUI ↔ SOGo6 MCP contract: per-user identity via static `sogo_` bearer tokens, per-call confirmation for write actions, idempotency against client re-execution, and the documented client caveats (open-webui#34699/#35217/#35098).

## ADDED Requirements

### Requirement: Per-user bearer identity
Open WebUI SHALL authenticate to the MCP endpoint with a per-user SOGo6 `sogo_` bearer token stored as a user-level MCP secret; the sidecar SHALL forward that token unchanged to the facade, and the facade SHALL remain the sole enforcement point (no sidecar-side validation, no shared service token).

#### Scenario: User A's token sees only user A
- **WHEN** user A's Open WebUI session calls `mail.folders.list` with token(A)
- **THEN** the response contains only user A's folders (proven by the two-user A/B test, issue #20)

#### Scenario: Revoked token stops working
- **WHEN** a token is revoked via `DELETE /api/user/v1/api-tokens/{id}` and then used
- **THEN** the facade answers `S000512` and no data is returned

### Requirement: Read-only by default
Tokens issued for Open WebUI agent use SHALL default to `*:read` scope; write scopes (`mail:send`, `calendar:write`, `contacts:write`) SHALL be added only per explicit user request.

#### Scenario: Write scope cannot be confirmed into existence
- **WHEN** a `*:read` token calls `mail.send` with a valid confirmation marker
- **THEN** the facade answers `S000513 SCOPE_INSUFFICIENT`

### Requirement: Per-call confirmation for write actions
Write-capable MCP tools SHALL refuse execution unless the caller supplies a per-call confirmation marker (confirmation flag/header) that the sidecar passes through to the facade; the confirmation SHALL NOT grant scope (see read-only-by-default).

#### Scenario: Unconfirmed write refused
- **WHEN** a write tool is called without the confirmation marker
- **THEN** the sidecar refuses with a structured error naming the tool and the required confirmation

#### Scenario: Confirmed write executes once
- **WHEN** a write tool is called with the confirmation marker by a token holding the matching write scope
- **THEN** the action executes exactly once and an audit line (tool, token user, timestamp) is recorded

### Requirement: Idempotency against client re-execution
Every write tool call SHALL carry an idempotency key; the sidecar SHALL record executed keys per session and reject a replay of an executed key by returning the original result (open-webui#35098 re-executes already-executed tool calls).

#### Scenario: Replayed send does not send twice
- **WHEN** the same `mail.send` call (same idempotency key) is presented twice
- **THEN** the second call returns the original send result and no second message is sent

### Requirement: Documented client caveats
The integration documentation SHALL record: open-webui#34699 (OAuth 401 never refreshes — static tokens avoid it; tokens still carry `expires_at`), open-webui#35217 (sub-agent first-run tool calls dropped — user must re-prompt once), open-webui#35098 (re-execution — mitigated by idempotency keys).

#### Scenario: Caveats are discoverable
- **WHEN** an operator reads `deploy/sogo6-mcp/README.md`
- **THEN** the four caveats and their mitigations are listed with the issue numbers above
