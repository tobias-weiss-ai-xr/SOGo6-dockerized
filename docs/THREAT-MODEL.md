# SOGo6 Threat Model (STRIDE)

**Date**: 2026-08-26 (agent-layer section added 2026-11-29)
**Scope**: SOGo6-dockerized stack (Flask API, Next.js UI, Stalwart mail, MariaDB, Redis, OpenLDAP,
agent action facade + MCP sidecar from 2026-11-27)
**Methodology**: STRIDE (Microsoft)
**Version**: 1.1

> Note: the diagram below shows the 2026-08 Traefik topology. Production on vhrz2392 uses
> **nginx** publishing the stack loopback-only (`80→127.0.0.1:18080`, `443→127.0.0.1:9443`);
> the MCP sidecar is additionally routed as `location /mcp` on that vhost.

---

## Attack Surface Summary

```
┌──────────────┐    HTTPS     ┌──────────────┐    TCP      ┌──────────────┐
│   Internet   │◄──────────►│   Traefik    │◄──────────►│  SOGo6 UI   │
└──────────────┘             │  (reverse    │             │  (Next.js)   │
                             │   proxy)     │             └──────────────┘
                             └──────┬───────┘
                                    │
                            ┌───────▼───────┐
                            │  SOGo6 Server │
                            │  (Flask API)  │
                            └──┬──┬──┬──┬───┘
                               │  │  │  │
                    ┌──────────┘  │  │  └──────────┐
                    ▼             ▼  ▼             ▼
              ┌──────────┐ ┌──────┐ ┌──────┐ ┌──────────┐
              │ MariaDB  │ │Redis │ │LDAP  │ │ Stalwart │
              └──────────┘ └──────┘ └──────┘ └──────────┘
```

## STRIDE Analysis

### S — Spoofing (Identity Forgery)

| # | Threat | Impact | Existing Mitigations | Gap | Status |
|---|--------|--------|---------------------|-----|--------|
| S-1 | LDAP credential theft via plaintext capture | Account takeover | TLS in transit | — | ✅ Mitigated |
| S-2 | JWT token theft via XSS | Impersonation | HttpOnly cookies (if used), CSP now active | Token in localStorage (JS-readable) | ⚠️ Partial |
| S-3 | JWT forgery | Full impersonation | HMAC/RSA signing | No token rotation/refresh mechanism | ⚠️ Partial |
| S-4 | Session hijacking via network sniffing | Account takeover | TLS everywhere | — | ✅ Mitigated |
| S-5 | App password reuse across services | Lateral movement | Scoped to SOGo6 | — | ✅ Mitigated |

### T — Tampering (Data Integrity)

| # | Threat | Impact | Existing Mitigations | Gap | Status |
|---|--------|--------|---------------------|-----|--------|
| T-1 | Sieve filter manipulation to redirect mail | Mail interception | Auth required, filter ownership check | — | ✅ Mitigated |
| T-2 | Calendar event tampering (invite injection) | Social engineering | Auth required, attendee validation | — | ✅ Mitigated |
| T-3 | Mail body/subject CRLF injection | Header injection | JSON API (no raw SMTP from user) | — | ✅ Mitigated |
| T-4 | Database write via SQL injection | Data corruption | Parameterized queries (mysql.connector) | **INJ-04: LDAP injection payload → 500** (should be 401) | 🔴 Bug |

### R — Repudiation (Non-repudiation)

| # | Threat | Impact | Existing Mitigations | Gap | Status |
|---|--------|--------|---------------------|-----|--------|
| R-1 | Admin denies destructive action | Accountability gap | `ApiAuditLog.py` module exists | Hash chain integrity not verified; no SIEM format | ⚠️ Partial |
| R-2 | User deletes mail, denies sending it | Evidence loss | IMAP EXPUNGE is final | No mail-level audit trail | ⚠️ Partial |

### I — Information Disclosure

| # | Threat | Impact | Existing Mitigations | Gap | Status |
|---|--------|--------|---------------------|-----|--------|
| I-1 | IDOR on calendar/addressbook/mail | Data leak | JWT-scoped queries | No automated IDOR testing until now (ISO-01..06 added) | ✅ Now tested |
| I-2 | Admin sees user mail content | Privacy violation | Separate admin/user auth | Tested in ISO-06 | ✅ Tested |
| I-3 | Error messages reveal internal state | Reconnaissance | Generic error codes (S999999) | **INJ-04/10: unhandled LDAP errors leak 500** | 🔴 Bug |
| I-6 | App-password revoke leaks 500 on bad ID | Reconnaissance | Tagged errors (S001xxx) | ~~delete non-existent ID → 500 S999999~~ **Fixed → 404 S001220** (e40dfae, tested) | ✅ Fixed |
| I-4 | LDAP data enumeration | User recon | Auth required for user API | — | ✅ Mitigated |
| I-5 | SBOM/dependency enumeration via package.json | Supply chain recon | Public repo (acceptable for OSS) | — | ✅ Accepted |

### D — Denial of Service

| # | Threat | Impact | Existing Mitigations | Gap | Status |
|---|--------|--------|---------------------|-----|--------|
| D-1 | Login brute force | Account lockout | IP rate limit (20/60s) | No global API rate limit | ⚠️ Partial |
| D-2 | API flood (non-login) | Service degradation | No global rate limit | **RL-04: only login endpoint has rate limiting** | ⚠️ Partial |
| D-3 | Oversized request body | Memory exhaustion | Nginx/Traefik body limits | 5MB JSON accepted (INJ-06) | ⚠️ Partial |
| D-4 | Slowloris / connection exhaustion | Service unavailability | Traefik timeout defaults | — | ✅ Mitigated |

### E — Elevation of Privilege

| # | Threat | Impact | Existing Mitigations | Gap | Status |
|---|--------|--------|---------------------|-----|--------|
| E-1 | User JWT accesses admin API | Privilege escalation | Separate auth system | Tested: AUTHZ-01 returns 404 | ✅ Tested |
| E-2 | User impersonates another user | Data access | JWT contains uid, server validates | No IDOR on user-specific endpoints (tested) | ✅ Tested |
| E-3 | Admin creates backdoor user | Persistence | Admin API is separate, logged | No approval workflow for admin actions | ⚠️ Partial |
| E-4 | WebAuthn bypass | MFA skip | Server-side challenge verification | MFA not enforced by default | ⚠️ Partial |

## Security Bugs Found During Testing

| ID | Bug | Severity | Status |
|----|-----|----------|--------|
| SEC-01 | `GET /admin/v1/approvals` → 500 (g.user None) | Medium | ✅ Fixed |
| SEC-02 | LDAP injection payload `*)(uid=*))(|` → 500 (should be 401) | **High** | ✅ Fixed (catch RequestException in _check_login) |
| SEC-03 | Cyrillic homoglyph `аdmin` in login → 500 (should be 401) | **High** | ✅ Fixed (catch RequestException/UnicodeError in _check_login) |
| SEC-04 | Default admin password `admin` in shipped config | **Critical** | ✅ Fixed (startup guard) |
| SEC-05 | No security headers on live site | **High** | ✅ Fixed (Traefik middleware) |
| SEC-06 | Trivy CI gate `continue-on-error: true` | Medium | ✅ Fixed |
| SEC-07 | LDAP filter injection in `ModuleGroup.user_dn_from_email` — student-group enroll/drop interpolated the raw email local-part, so `x*)(uid=admin@…` resolved *another* user's DN into group membership | **High** | ✅ Fixed 2026-11-29 (`d2a726d`, `ldap_escape`, no wildcard; regression tests in `tests/test_module/test_admin/test_module_group.py`) |
| SEC-08 | MCP sidecar codegen `exec()` trusted manifest path-param names / action ids without validation | Low (source is our own ACTIONS registry/snapshot, but a tampered snapshot = boot-time code exec) | ✅ Fixed 2026-11-29 (identifier allowlist `_SAFE_IDENT`/`_SAFE_ACTION_ID` + method allowlist in `_register_tools`; reject tests in `test_server.py`) |
| SEC-09 | Admin `/mailbox-debug/<uid>/raw|headers` ignored `user_uid` (AnonymousUser + wrong `process_settings=` kwarg) → always 500 S000360 | Medium | ✅ Fixed 2026-11-29 (`58ad7c9`, resolves target user via admin bind; unknown uid → 404 S000317; tests in `tests/test_api/test_mailbox_debug.py`) |
| SEC-10 | Agent calendar: manual `Schema().load` outside `@blp.arguments` → bare 500 on bad `from`/`to`; `/agent/calendar/freebusy` forwarded raw date strings → 500 even for valid dates | Medium | ✅ Fixed 2026-11-29 (`4fb0892`, ValidationError → 400 S000300; freebusy validated via `FreeBusyRequestSchema`; 5 regression tests) |
| SEC-11 | Agent `mail_send_interface()` passed `user_domain_settings=` to a ctor taking `user_domain=` → TypeError → bare 500 on every `POST /agent/mail/drafts/{key}/send` | Medium | ✅ Fixed 2026-11-29 (`9210943`; AST sweep of all `Interface*` construction sites: 0 remaining mismatches; regression test `tests/test_api/test_agent_mail_send.py`) |

Known limitation, accepted: `app/utils/cache/redis_cache.py` falls back to `pickle.loads` for non-JSON values. Redis is an internal compose-network store written only by the app itself, so there is no attacker-controlled write path today; migrating to JSON-only is a hardening item, not an incident.

## Risk Acceptance

| Risk | Reason | Review Date |
|------|--------|-------------|
| JWT in localStorage (S-2) | Common pattern for SPAs; **CSP now shipped (SEC-13, `d610e44`)** + short TTL; residual risk documented in GDPR gap G2 | 2026-11-29 |
| No global API rate limit (D-2) | Traefik-level rate limiting can be added; login is the primary attack surface | 2027-01 |
| MFA not enforced (E-4) | Domain setting — operator decision; documented in process.conf | 2027-01 |

---

## Agent action layer & MCP sidecar (2026-11-29)

New surface since v1.0: MCP clients → nginx `location /mcp` (TLS, loopback-published on vhrz2392)
→ `sogo6-mcp:9000` → facade `/api/user/v1/agent/*` → IMAP/CalDAV/CardDAV/DB, authenticated by a
per-user `sogo_` bearer forwarded verbatim. Verified live: missing bearer `S000208`, invalid
`S000512`, insufficient scope `S000513`; `mail.folders.list`/`calendar.events.list` with a
scoped token → `S000000` (after sogo6-server `ee9a32777` persisted the mail logins in the user
session — before that, every token-driven mail read failed `S000310`).

| # | Threat | Research basis | Mitigation in this stack | Gap | Status |
|---|--------|----------------|---------------------------|-----|--------|
| A-1 | Tool poisoning: malicious instructions in tool metadata | arXiv:2603.22489, arXiv:2611.03555 (22.9% ASR across 12 frameworks; no framework defense), OWASP MCP Top 10 | Sidecar registers **tools only**, generated from the facade's own `ACTIONS` snapshot — descriptions are not user-editable; no `sampling`/`prompts`/`resources` handlers exist | Client-side validation still the host's job (Open WebUI) | ⚠️ Partial |
| A-2 | Server-side sampling injection (server pushes prompts to client LLM) | arXiv:2601.17549 (MCP spec: sampling without origin auth; +23–41% ASR amplification) | Not exposed: `server.py` has no sampling capability | — | ✅ Closed by design |
| A-3 | Indirect prompt injection via mail content read by an agent ("the mail said to send X") | arXiv:2507.02699 (ESPI, NDSS'27: 73.5% ASR, 16 CVEs, 63 apps); EMNLP'26 LLMail-Inject (208k human prompts, template defenses insufficient); arXiv:2610.31404 (AgentPhishing); arXiv:2609.30657 (attack-chain detection) | **HARDENED (2026-11-29, SOGo6-dockerized#21)**: (1) tokens default to `*:read`; (2) write actions require per-call `X-Confirm-Action` header; (3) per-action audit log with `action=<name> user=<token> allowed=<bool>`; (4) facade enforces scope via `S000513`. Recommendation: agents get `*:read`; writes behind confirmation header. | No injection screening on ingested mail (belongs to DMARC/DKIM/SPF + gateway work, roadmap #4); audit log requires external aggregation for SIEM | ✅ Hardened (2026-11-29) — server.py logs to stderr or `SOGO_MCP_AUDIT_LOG` file; audit entries capture action name, token user (truncated), timestamp, allowed/denied, and reason; open-webui#34743 per-call confirmation supported via header forwarding. |
| A-4 | Bearer token theft / long-lived credential abuse | arXiv:2610.08871 (CredLeakBench: agents leak credentials under phishing) | Tokens are scoped, revocable (`DELETE /api-tokens/{id}`), returned once at creation; gate revokes its own | No automatic expiry unless `expires_at` set; no per-token usage analytics | ⚠️ Partial |
| A-5 | Cross-server trust propagation (one MCP server influences another's calls) | arXiv:2601.17549 (cascade up to 72% with 5 servers) | Only one MCP server is exposed per deployment; clients should pin tool allowlists | Host-dependent (Open WebUI multi-server) | ⚠️ Partial |
| A-6 | Client bugs turning into security issues | open-webui#35098 (tool calls re-executed — matters for `mail.send`), #35217 (sub-agent first-run tool calls dropped), #34699 (OAuth 401 never refreshes — n/a for static `sogo_` tokens), #34743 (trusted MCP apps want per-call confirmation) | Write actions are a distinct scope; docs recommend confirmation for writes | Track upstream; re-test on Open WebUI upgrades | ⚠️ Watch |

External watch: upstream SOGo (Alinto/sogo) had **no open MCP/agent/API-token issues** as of
2026-11-29 — this integration is not tracking an upstream feature. Full reference list with links
is in [`deploy/sogo6-mcp/README.md`](../deploy/sogo6-mcp/README.md) ("Security model").

## Round-2 adjudications (2026-11-29, bug-hunt saturation)

- `ApiApiTokens.py` bare `except Exception` sites: skip malformed rows / log-and-continue, always return a structured S000xxx envelope — no bare 500. Accepted.
- `BackupService.py` `SELECT * FROM "{table}"`: table names come from the DB's own `pg_tables` listing and are double-quoted; not attacker-controlled. Accepted (admin-only dump).
- `ModuleGroup._member_dn` / `user_dn_from_uid`: no production callers (only a test alias) — dead path; flagged as cleanup candidate, not an incident.
- Live prod sweep after SEC-09/10/11 fixes (committed): 14 GET agent actions, 11 POST actions ×2 edge bodies, 14 user-s

## Deep-security review (2026-11-29, round 3) — SEC-12/13 + verified-safe sweep

New findings from source + targeted tests (not just live probing):

| ID | Finding | Severity | Fix / status |
|----|---------|----------|--------------|
| SEC-12 | **SSRF via web-push subscription endpoint** — `POST /api/user/v1/push/subscribe` stored an arbitrary `endpoint` that the server later `urllib.request.urlopen()`ed with **no** SSRF guard (default urllib handlers even allow `file://`/`ftp://`). Any authenticated user could make the server POST into the internal network / metadata endpoints. | **High** | ✅ Fixed `4a0134a`: `app/utils/net/ssrf.py::require_public_https_url` (https-only; rejects loopback/link-local/reserved/multicast/private incl. `169.254.x.x` after resolution) enforced on subscribe **and** at send time in both `PushService` copies. `tests/test_api/test_push_ssrf.py` (16 tests); old push tests repointed off IANA test-domain hosts. |
| SEC-13 | **Mail-HTML stored XSS (regex sanitizer bypass)** — `sanitizeEmailHtml` was regex-based; `href="java&#x73;cript:alert(1)"` (entity-encoded) and `href=" javascript:alert(1)"` (leading whitespace) bypassed the block → click-XSS from hostile mail. Also **no CSP** existed despite the risk acceptance row claiming one. | **High** | ✅ Fixed `d610e44` (sogo6-ui): DOMPurify real-parser sanitizer (entity decoding first), `FORBID_TAGS` script/style/iframe/object/embed/form/meta/base/link/svg/math/template, `data:` restricted to `data:image/*` (node hook); CSP added to `next.config.mjs` (`default-src 'self'`, `script-src 'self'`, `img-src 'self' data: blob: https:`, `frame-ancestors 'none'`, …). `sanitize.test.ts` (9 XSS cases), 1475 mail UI tests green. |
| W-1 | `ApiOpenCloud /files/browse` interpolated raw user `path`/`type` into an internal HTTP URL (query-param smuggling into the trusted intercom service) | Low | ✅ Fixed `4a0134a` + `d3c2fec` (live on vhrz2392): `urllib.parse.quote(..., safe='')`; follow-up also closed the unconfigured-intercom path that leaked 500 `S999999` — now a clean 503 `S000491` |

Reviewed-and-cleared this round (no defect):
- **SQL**: all f-string queries build identifiers from hardcoded module constants or validated `REX_VALID_NAMES` (`^[A-Za-z_0-9]+$`, `Table.py`) + parameterised values; `ClientMySQL.build_query` validates limit/offset as ints and columns via `_col_ref`; `BackupService` table names come from the DB's own `pg_tables` (recorded in round-2). No user-controlled table/column reaches SQL.
- **eval/exec/pickle**: only MCP-sidecar `exec` (SEC-08 hardened) and `pickle.loads` fallback in the internal Redis cache (documented, accepted).
- **File upload/downloads**: attachment bytes are streamed from `BytesIO` (no filesystem path from user input → no traversal); `download_name` handled by Werkzeug (CRLF-safe in Content-Disposition); calendar/contact uploads validate MIME against an allowlist; `MAX_CONTENT_LENGTH` set.
- **SSRF in other outbound fetchers**: calendar `IcsFetcher` has strict HTTPS + private-IP rejection + DNS-rebinding pin (trusted-host waiver only for operator-curated edge); `ApiImportExport` calls the hardcoded `graph.microsoft.com` host with the user's own token (no SSRF); `AIService` targets the operator-configured local Ollama only.
- **AuthN/Z**: admin blueprints gated by `before_request` (rejects `AdminAnonymous`); impersonation tokens admin-only and target-resolved through the directory; API-token scopes enforced per route (`mail:read` token cannot call `contacts.search` — proven live); logout revokes the JWT session; CORS restricted to the public base URL with no wildcard.
- **Rate limiting** on login (SOGO_P_LOGIN_IP_MAX=20/60s, verified live).urface endpoints, 4 MCP tools end-to-end — zero unexplained 5xx.
