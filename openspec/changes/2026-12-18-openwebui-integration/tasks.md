# Tasks: Open WebUI Integration

## 1. Pre-conditions (out of scope for this change)

- [ ] 1.1 Issue #19 ingress decision landed: stable public MCP URL on vhrz2392 (TLS, no `auth_request` on `/mcp`)

## 2. Identity & token issuance (sogo6-server / ops)

- [ ] 2.1 Document per-user token issuance: `POST /api/user/v1/api-tokens` with `*:read` default + `expires_at` (90d)
- [ ] 2.2 Document Open WebUI per-user MCP config: server URL from 1.1, bearer token as user-level secret
- [ ] 2.3 Rotation/revocation runbook in `deploy/sogo6-mcp/README.md` (revoke → reissue → reconfigure)

## 3. Confirmation UX (sidecar + docs)

- [ ] 3.1 Verify the `X-Sogo-Confirm` flag from #21 covers every write tool (mail.send, calendar writes, contacts writes) — extend `deploy/sogo6-mcp/server.py` if any write tool lacks it
- [ ] 3.2 Add per-session idempotency-key store (bounded LRU) in `deploy/sogo6-mcp/server.py`; replay returns the original result
- [ ] 3.3 Tests: unconfirmed write refused, confirmed write executes once, replay returns original result (`deploy/sogo6-mcp/test_server.py`)

## 4. Documentation & caveats

- [ ] 4.1 Record open-webui#34699/#35217/#35098 caveats + mitigations in `deploy/sogo6-mcp/README.md`
- [ ] 4.2 Cross-link issue #19 (ingress) and #21 (read-only default) from the README

## 5. Verification

- [ ] 5.1 End-to-end: Open WebUI session with user A token → read works, write asks confirmation, confirmed write executes once
- [ ] 5.2 Two-user A/B (issue #20 procedure) passes against the Open WebUI-configured endpoint
- [ ] 5.3 `deploy/ci/mcp-gate.py` 7/7 still green
