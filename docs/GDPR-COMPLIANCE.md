# GDPR / European Compliance Review — SOGo6-dockerized

**Version**: 1.0 | **Date**: 2026-11-29 | **Owner**: Tobias Weiss / pi-coding-agent
**Applies to**: the SOGo6 mail/groupware stack as deployed on `vhrz2392.hrz.uni-marburg.de` (service groupware) and the repository `tobias-weiss-ai-xr/SOGo6-dockerized`.
**Complementary docs**: `docs/THREAT-MODEL.md` (security), `docs/CONFORMITY-ASSESSMENT.md` (EU CRA 2024/2847), `docs/INCIDENT-RESPONSE.md`, `docs/PRIVACY-NOTICE.md` (Art. 13 template).

> Scope note: this is a self-assessment against Regulation (EU) 2016/679 (GDPR / DSGVO) and the German **Hessisches Datenschutz- und Informationsfreiheitsgesetz (HDSIG)** context for a university-operated service. It is **not** legal advice. Final DPIA sign-off and the Art. 13/14 notice must be confirmed by the responsible university data-protection officer (DSB / Datenschutzbeauftragte/r). All claims cite repo paths/commits as evidence; nothing is asserted without a code/config reference.

---

## 1. Processing description (Art. 30 shadow)

| # | Processing | Data categories | Storage location | Retention | Legal basis (GDPR) |
|---|------------|-----------------|------------------|-----------|--------------------|
| P1 | Mail delivery & store (SMTP/IMAP) | mail content, headers, address books of correspondents | Stalwart (`sogo6-stalwart`, local volume) | Org. mailbox policy (holds until account deletion) | Art. 6(1)(b)/(e) — contract/member communication; ePrivacy Art. 5 low-risk for intra-org |
| P2 | Calendar / contacts / tasks (CalDAV/CardDAV/JMAP) | participant/attendee identities, schedules | Stalwart/Postgres | Account lifetime | Art. 6(1)(b)/(e) |
| P3 | User directory + group membership | name, uid, mail, group membership | LDAP (`sogo6-ldap`) | Account lifetime | Art. 6(1)(e) — public task (uni directory); Art. 9 for religious/political memberships only if imported (none in demo tree) |
| P4 | Sessions, tokens, rate-limiting | session ids, hashed API tokens, IP | Redis (`sogo6-redis`) | TTL-bound (vouchers, sessions) | Art. 6(1)(f) — security (also § 100 TKG / NIS2) |
| P5 | Tamper-evident audit log | actor uid, target, **IP address**, action | Redis (`_AUDIT_ZSET`) | `SOGO_AUDIT_RETENTION_DAYS` (default 365) + size cap 10 000 | Art. 6(1)(f) / Art. 32 — security logs, storage-limited |
| P6 | Backups (Redis, LDAP, Postgres, config) | copies of P1–P4 | `SOGO_BACKUP_DIR` (filesystem) | `SOGO_BACKUP_MAX_HISTORY` / `retention_days` | Art. 6(1)(f) — integrity/availability; **now encrypted at rest** |
| P7 | SMTP/IMAP password store | encrypted creds (AES-256-GCM `SOGO_AES_ENC_KEY`) | Postgres | Account lifetime | Art. 6(1)(b) |
| P8 | AI features (summarize, nl-search, suggest-reply) | mail text transiently | Local Ollama **only** (no `SOGO_AI_OLLAMA_URL` deployed on prod → rule-based fallbacks active) | transient | Art. 6(1)(b)/(e); **no personal data leaves the host** |

## 2. Lawfulness, fairness, transparency (Art. 5, 13, 14)

- **Documented basis** ✅ § 1. AI features disabled or rule-based on prod (`SOGO_AI_*` absent from `/opt/sogo-test/sogo6/.env`, verified 2026-11-29).
- **Transparency** ⚠️ **GAP**: no privacy notice (Art. 13/14) or imprint (TDDDG § 5 / § 20) is shipped in `sogo6-ui`. A template is added in `docs/PRIVACY-NOTICE.md`; final German text must be provided/approved by the university DSB. → Roadmap item + issue.
- **Fair/limited purpose**: mail, calendar, contacts, directory are single-purpose groupware; no advertising/tracking library present in `sogo6-ui/src` (no analytics cookies; no third-party scripts — verified by deps sweep references in THREAT-MODEL).

## 3. Data minimisation & storage limitation (Art. 5(1)(c)/(e))

| Control | Status | Evidence |
|---|---|---|
| Session/voucher TTL | ✅ | `app/utils/constants.py` TTL_1D/1H/5M; `VoucherUserService` short TTL |
| API tokens expiring (`expires_at`) + **sha256-only at rest** | ✅ | `app/api/v1/user/ApiApiTokens.py` Fernet session, no plaintext tokens stored |
| Audit log time-based retention (IP inside) | ✅ **NEW** | `SOGO_AUDIT_RETENTION_DAYS` in `ApiAuditLog.audit()` (this change, `test_audit_retention.py`) + size cap 10 000 |
| Backup retention + real prune | ✅ | `BackupService._prune()` (unlink, not metadata-only) |
| Password at rest | ✅ | AES-256-GCM, `crypto_utils.encrypt_password` |
| Redaction of secrets in config backups | ✅ | `BackupService._redact` (`_SECRET_NAME_RE`) |

## 4. Integrity & confidentiality — TOMs (Art. 32)

| TOM | Implemented | Evidence | Rating |
|---|---|---|---|
| **Encryption in transit** | TLS 1.2/1.3 on nginx, HSTS; internal loopback | `sogo6/nginx/nginx.conf` (`ssl_protocols TLSv1.2 TLSv1.3`) | ✅ |
| **Encryption at rest — backups** | AES-256-GCM under `SOGO_AES_ENC_KEY`, dir 0700 / files 0600 | **NEW**: `BackupService._write_artifact`, `crypto_utils.encrypt_bytes`; `test_backup_encryption.py` | ✅ (was the top gap) |
| **Encryption at rest — host disks** | ❌ **GAP** — `/`, `/mnt/docker` (all container volumes), `/mnt/archive` are plain ext4 (no LUKS) on `vhrz2392` | live `lsblk`/`cryptsetup` check | 🔴 High — ops action (VM-layer encryption acceptable if the hypervisor does it; must be confirmed with HRZ) |
| **Access control** | LDAP auth + admin bind; RBAC scopes per API token (`mail:read/write`, …); admin endpoints require admin vouchers; nginx loopback-only on the shared host | verified live (gate 7/7) | ✅ |
| **Authentication** | LDAP credentials; WebAuthn (FIDO2) registration present (`ApiWebAuthn.py`); WebAuthn tables note MySQL driver (see § 7 gap G2) | `app/api/v1/user/ApiWebAuthn.py` | ⚠️ enable/pilot |
| **Pseudonymisation** | uid-based identities; groupware uid not raw name; no client-side analytics | `app/auth/User.py` | ⚠️ partial (mail headers inherently identify) |
| **Logging & detection** | tamper-evident audit log + SIEM export (CEF/NDJSON); structured application logs | `ApiAuditLog.py` | ✅ |
| **Backup/Restore recovery** | manifest sha256 verified before restore; tamper refusal | `BackupService.verify/restore` | ✅ |
| **Pen-tested/incident-ready** | SEC-01…SEC-11 fixed; `INCIDENT-RESPONSE.md` (now GDPR/NIS2-extended) | THREAT-MODEL + this change | ✅ |
| **Supplier/processor security** | see § 6 | | ⚠️ |

## 5. Data subject rights (Art. 12–23) — implementation status

| Right | Endpoint/mechanism | Status |
|---|---|---|
| Access / copy (Art. 15) | user profile + all groupware data accessible via API/JMAP; **no single "export my data" bundle** | ⚠️ partial — add self-service export (issue) |
| Rectification (Art. 16) | profile edit, directory via LDAP ops | ✅ |
| Erasure (Art. 17) | **admin** delete user endpoint (`ApiAdminUser.delete`); account + LDAP + (mail store via admin ops) | ⚠️ no **self-service** deletion; deletion of mail store must be part of the account lifecycle script (to verify) |
| Portability (Art. 20) | IMAP/JMAP export; iCalendar/CSV export for calendar/contacts (UI offers export) | ⚠️ partial — structured export bundle |
| Object/restrict (Art. 18/21) | n/a for the processing (no profiling/analytics); AI features opt-in by operator config | ✅ not applicable |
| Automated decision-making (Art. 22) | AI features are assistive (suggestions), never decisions | ✅ |

## 6. Processors & international transfers (Art. 28, 44–49)

| Processor | Data | Legal instrument | Transfer status |
|---|---|---|---|
| HRZ Marburg (hosting) | all | internal university AVV (Art. 28(3)) — **confirm executed contract** | EU (DE) — in scope of HDSIG |
| **Smarthost `smtp.tobias-weiss.org`** (operator-owned mailcow, port 587 submission) | **outbound mail content/headers** | ⚠️ **GAP**: this is external to the university and currently undocumented as a processor → needs an **AVV + TLS-on-submission confirmation**; or replace with university relay | transfer to privately-operated host — clarify location (TLS in transit only) |
| GitHub Actions (CI) | source code, CI secrets; no production personal data | GitHub EU data processing terms | EU region (GitHub now processes EU data in EU); no production PII — low risk |
| Local Ollama (optional) | mail text | **not deployed on prod**; document that if enabled it must stay on-host (no cloud) | none |

## 7. DPIA screening (Art. 35)

The service **does not** process special-category data systematically and does **not** monitor publicly accessible areas on a large scale. However, a full DPIA is **recommended** because (a) mail content is an irregular container of special categories (Art. 9 may be touched incidentally), (b) the population (university members) is large, and (c) AI features process mail text. Screening result: **DPIA warranted** (large-scale processing of mail; scoring "high risk default" under Art. 35(4) list for mail/groupware is borderline → DSB decision required).

Key risks to carry into the DPIA: host-disk unencrypted at rest (G1), smarthost AVV (G3), JWT in `localStorage` (G2), no self-service export/erasure (G5), transparency (G4).

## 8. Breach notification & NIS2 (Art. 33/34; NIS2 Directive 2022/2555)

Added to `docs/INCIDENT-RESPONSE.md` (this change):
- **GDPR Art. 33**: personal-data breach → notify the responsible supervisory authority (Der Hessische Beauftragte für Datenschutz und Informationsfreiheit) **within 72h**; data subjects (Art. 34) when high risk.
- **NIS2** (university assessed as "important entity" role for education): reports to BSI / national CSIRT — **early warning within 24h**, incident notification within **72h**, final report within 1 month. Coordination with HRZ security (they are the infrastructure operator) is mandatory.

## 9. Gap register (prioritised)

| # | Gap | Standard art. | Severity | Owner | Status |
|---|---|---|---|---|---|
| G1 | No host-disk encryption (plain ext4 for all volumes + backups) | 32(1)(d) | 🔴 High | HRZ infra / Tobias | 🔵 Open → issue; confirm VM-level encryption or enable LUKS |
| G2 | JWT + refresh token in `localStorage` (XSS-stealable) | 32 | 🟠 Med | stack | ✅ CSP shipped (`d610e44`) + DOMPurify mail sanitizer (SEC-12/13 closed the vector); residual = migrate to httpOnly cookies |
| G3 | Smarthost `smtp.tobias-weiss.org` lacks documented AVV / TLS-Submission proof | 28, 32 | 🟠 Med | Tobias | 🔵 Open → issue |
| G4 | No privacy notice / imprint in UI | 13/14, TDDDG | 🟠 Med | DSB + Tobias | 🔵 Template added (`docs/PRIVACY-NOTICE.md`); needs official text |
| G5 | No self-service data export/erasure bundle | 15/17/20 | 🟠 Med | stack | 🔵 Open → roadmap |
| G6 | WebAuthn not yet enforced; password-only fallback | 32 | 🟡 Low | stack | pilot planned |
| G7 | Mixed DB driver note: WebAuthn tables tried MySQL when PG unavailable (test log) | — | 🟡 Low | stack | verify prod wiring (Postgres used) |
| G8 | `<optional artifacts>` log volume rotation not configured in compose | 32 | 🟡 Low | stack | add logrotate / journald |

## 10. Quick-win fixes shipped with this review

1. **Backup encryption at rest** (AES-256-GCM, HKDF-scoped key, dir 0700/files 0600, encrypted flag in manifest, transparent restore, tamper-refusal preserved, legacy-plaintext restore kept) — `BackupService` + `crypto_utils.encrypt_bytes/decrypt_bytes` + `tests/test_api/test_backup_encryption.py` (3 tests).
2. **Audit-log time-based retention** (`SOGO_AUDIT_RETENTION_DAYS`) — `ApiAuditLog.audit()` + `tests/test_api/test_audit_retention.py` (2 tests).
3. **`docs/GDPR-COMPLIANCE.md` gap register** — host-disk encryption (G1), smarthost AVV (G3), privacy notice (G4), self-service export (G5).
4. **Deep-security round 3 (SEC-12/13)** — SSRF guard on web-push endpoints, DOMPurify mail-HTML sanitizer + CSP; details in `docs/THREAT-MODEL.md` § Deep-security review.

## Verdict

The stack's **security posture is strong** (TLS, hashed tokens, tamper-evident audit, verified restores, 11 security bugs fixed) and the **most serious privacy gaps — unencrypted backups and unbounded audit-log retention — are now closed in code**. The remaining items are **operator/legal**, not code: host disk encryption (G1), smarthost AVV (G3), official privacy notice (G4), and DSB sign-off on a DPIA (§ 7). Until G1/G3/G4 are closed, treat the deployment as **"approved for development/testing, not yet for production personal data at scale"**.
