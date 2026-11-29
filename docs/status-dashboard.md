# SOGo6 Feature Status Dashboard

| Last Updated | 2026-11-29 |
|-------------|------------|

| Layer | Status | Evidence |
|-------|--------|----------|
| Core groupware (mail, calendar, contacts, tasks, notes) | ✅ production | vhrz2392, 8 services healthy; SOGo5 parity suite |
| Auth: LDAP | ✅ production | login path on vhrz2392 |
| Auth: SAML2, WebAuthn, API tokens, S/MIME, PGP | ✅ shipped, tests | not deployed |
| Agent action layer (facade + MCP + UI) | ✅ production | `2026-11-27-agent-action-layer`; MCP via nginx `/mcp` (loopback `127.0.0.1:9443`), `sogo_` tokens read mail+calendar on server `ee9a32777-nix` (deployed 2026-11-29), `mcp-gate.py` 7 checks green in CI |
| Stalwart 1.2.x fork + registry bootstrap | ✅ production | `deploy/stalwart-post-upgrade.sh`, mail-flow CI gate |
| Admin surface (~50 routes) | ⚠️ wide, uneven | 16 admin APIs have no tests — see roadmap |
| Verticals (HIPAA, eIDAS, edu, non-profit), Matrix, helpdesk, CRM | ⚠️ prototype | API + page, no tests, no deployment |
| CI | ✅ 5/5 green | `test.yml`; testsuite checkout is `continue-on-error` |
| Helm chart | ⚠️ drifted | pins Stalwart 0.16.0, untouched since 2026-08 |

Feature stories F1–F6 (team invites, attachments, address books, open in
new window, threaded view, quick filters) are complete with tests — see
[`BACKEND-GAPS.md`](../BACKEND-GAPS.md) for the endpoint map.

Next work is tracked in [`guides/ROADMAP.md`](guides/ROADMAP.md); the full
feature catalogue is [`.openspec/specs/roadmap.spec.md`](../.openspec/specs/roadmap.spec.md).
