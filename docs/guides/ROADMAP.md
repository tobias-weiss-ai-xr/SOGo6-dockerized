# SOGo 6 — Roadmap

**Last updated:** 2026-11-29 · **Production:** vhrz2392 (8 services,
gitops, Nix-built images) · **CI:** 5/5 jobs green on `main`

This roadmap tracks work, not features. The feature catalogue — what
exists in code, by tier — is in [`.openspec/specs/roadmap.spec.md`](../../.openspec/specs/roadmap.spec.md)
(76 items, all with API + UI). The gap between "exists" and "proven" is
what this page is about.

## Where we are

| Area | State |
|------|-------|
| Core mail / calendar / contacts / tasks / notes | In daily use on vhrz2392; protocol parity tracked against a SOGo5 reference (`SOGo6-testsuite`) |
| Auth: LDAP, SAML2 federation, WebAuthn, API tokens, S/MIME, PGP | Implemented; LDAP is the production path, the rest have unit coverage only |
| Stalwart mail server | Runs the `stalwart-rewrite` 1.2.x fork (Nix image); registry bootstrap is automated (`deploy/stalwart-post-upgrade.sh`), SMTP→IMAP flow is a CI gate |
| Agent action layer | Facade + MCP sidecar + UI executor shipped (`2026-11-27-agent-action-layer`); MCP routed via nginx `/mcp` on vhrz2392 (loopback `https://127.0.0.1:9443/mcp`); `sogo_` tokens read mail+calendar since server `ee9a32777` (deployed 2026-11-29, A/B-proven); 7-check `deploy/ci/mcp-gate.py` green in CI; AI features behind it are admin-panel-only |
| Build & deploy | Nix images keyed on lockfile hashes; gitops via cron + Ansible role; CVE bumps in lockfiles flow to Trivy |
| Admin surface | ~50 admin_panel routes exist. ~16 admin APIs have **no tests** (see below) |
| Broad-but-shallow verticals | HIPAA, eIDAS, Matrix, MobileApp, Helpdesk, CRM-light, Workflow builder, Student groups, Donor mgmt, Volunteering: API + page, no tests, never deployed |

Honest summary: the product is wide. The next phase is making the core
*deep and provable* before adding breadth.

## Now — hardening the proven core

Everything here is a concrete gap surfaced by production or CI.

| # | Item | Why | Done when |
|---|------|-----|-----------|
| 1 | ~~Deploy the CI-green images to vhrz2392~~ **done 2026-11-29** | Server `ee9a32777` (CVE bumps + token-mail fix), UI `067b7880f`, MCP `79f84ef` all live; A/B on the box: same `sogo_` token → `S000000` + folders on the new image vs `S000310` on the old | `docker ps` shows `ee9a32777-nix`; `mcp-gate.py` 7/7 via the nginx front door; CI 5/5 on `3a92f88` |
| 8 | **External ingress for `/mcp` (Open WebUI at ai.openedusuite.org)** — #19 | SOGo6 nginx is loopback-only on the shared host; host `:443` belongs to another stack's proxy — `/mcp` is reachable on-box via `127.0.0.1:9443` only | Host-level ingress decision documented + implemented (port/vhost) | 
| 9 | **Two-user identity-isolation proof on prod** — #20 | Token of user A must not read user B's mail/contacts (facade scopes are per-token-user, but never proven with two real users) | Scripted A/B with two LDAP users, both directions refused | 
| 10 | **Prompt-injection hardening for agent reads** — #21 | 2026 research (arXiv:2507.02699 ESPI 73.5% ASR/16 CVEs; LLMail-Inject EMNLP'26; AgentPhishing arXiv:2610.31404): mail content in model context is the top email-agent attack. See `docs/THREAT-MODEL.md` A-3 | Read-only tokens by default for agents, per-call confirmation on writes, injection screening on the mail path (ties into #4 DMARC/DKIM/SPF + gateway) | 
| 11 | **OpenSpec design for the Open WebUI integration** — #22 | Prototype path (per-user `sogo_` tokens) is live; full design (identity, ingress, confirmation UX, watch open-webui#34699/#34743/#35098/#35217) needs approval | `openspec/changes/…` approved + implemented | 
| 2 | **Make `SOGo6-testsuite` a real CI gate** | Its checkout is `continue-on-error` today — a dead PAT silently skips the parity suite | Checkout uses a PAT with repo scope (or `GITHUB_TOKEN` with org access); step fails the job |
| 3 | **Tests for the untested admin APIs** | `MatrixChat`, `MobileApp`, `HipaaCompliance`, `StudentGroups`, `WorkflowBuilder`, `QuickActions`, `Helpdesk`, `CrmLight`, `FileSharing`, `DbMigration`, `DnsWizard`, `ImportExport`, `ApprovalWorkflows`, `ConfigAsCode`, `OAuthProvider`, `OpenCloud` — 0 test files each | Each has at least auth + happy-path + one rejection test; coverage gate in `make test` |
| 4 | **DMARC/DKIM/SPF on the dev stack and prod** | `docs/guides/dmarc-todo.md` is a 306-line unchecked checklist; the DNS wizard exists but the stack itself doesn't sign | Stalwart signs with DKIM, SPF/DMARC evaluated; `dmarc-todo.md` reduced to the done list |
| 5 | **Helm chart catch-up** | Chart pins Stalwart `0.16.0`, images `:latest`; untouched since 2026-08 while prod moved to Nix images + fork 1.2.x | Chart renders the same pins as `docker-compose-sogo6.nix.yaml`; `helm template` in CI lint |
| 6 | **Lock down CI secrets** | `SOGO6_TESTSUITE_PAT` appears valid but fails; `CI_SUBMODULE_TOKEN` works for submodules but not cross-repo | One documented PAT with the minimum scope; dead secret removed |
| 7 | **Trivy gate at `--ignore-unfixed` → `false`?** | Currently unfixed vulns pass silently; decide explicitly | Documented decision either way in TESTING.md |

## Next — depth on the daily-use path

Ordered by what users touch most.

- **Mail:** conversation view polish, undo/schedule send verified end-to-end
  in the UI (not just unit), attachment drag-drop on the compose toolbar
  (WIP in `compose-toolbar.tsx`), offline outbox flush proven on a real
  PWA install.
- **Calendar:** free/busy lookup UI, recurring-event exceptions, iCal
  subscription refresh monitoring. CalDAV sync is shipped; needs a
  Thunderbird + iOS parity pass in the testsuite.
- **Search:** global search (Cmd+K) is shipped; full-text attachment
  indexing and saved-search folders are the gap.
- **Real-time:** SSE is wired end-to-end (`ApiLiveUpdates` → `lib/redux/sse`).
  Gap: coverage of which events actually reach the UI, and behaviour
  across reconnects/proxy timeouts.
- **Accessibility:** WCAG 2.2 AA audit of the three-pane mail view; the
  2026-10 "classic UX polish" fixed layout, not a11y.
- **Testsuite as product:** SOGo5 parity coverage for CalDAV/CardDAV/
  ActiveSync/JMAP in addition to the current API suite; run it nightly
  against vhrz2392, not only in CI.

## Later — broad features that earned their place

Candidates, each contingent on a real user pulling it forward:

- **Backup automation + PITR** — the backup API exists; no scheduled job
  runs in prod. Needs a tested restore before it counts.
- **Usage quotas** — API + tests exist; enforcement not wired into
  Stalwart's own quota. One source of truth needed.
- **SCIM / SAML2 beyond one IdP** — SAML2 SP shipped; Keycloak
  co-deployment profile is untested in prod.
- **OpenCloud / Nextcloud file picker** — UI picker + 30-locale strings
  + `docker-compose.nubus.yaml` bridge exist; nothing deploys the bridge.
  Decide with the HRZ: ship on vhrz2392 or drop the profile.
- **JMAP / ActiveSync** — both have tests; neither has a client parity
  suite. Pick one (JMAP) and make it excellent.

## Parked — exists in code, not on the roadmap

These have API routes and admin pages but no tests and no user. They stay
in the tree; they do not get cycles until a vertical demands them:
Brain-Computer Interface, AR/VR Calendar, DAO Governance, Blockchain
Timestamping, DID, Edge/Wearable, Fediverse/ActivityPub, Geo-redundancy,
Post-quantum crypto, built-in Matrix chat, native mobile app, VoIP/SIP,
video mail, gamification, sustainability dashboards, gamified streaks.

Removing the routes would shrink the attack surface and the Trivy/ZAP
scan; keeping them costs only maintenance. Revisit when a Penetration-test
report flags them.

## Selection rule

1. A bug or CVE on the production path beats any new feature.
2. A feature without a test is a prototype, regardless of its tier label.
3. A feature no deployment enables is parked, regardless of its tier label.
4. Breadth is added only when a named deployment asks for it.
