# Incident Response Playbook

**Version**: 1.0 | **Date**: 2026-08-26 | **Scope**: SOGo6-dockerized deployment
**CRA Reference**: Art. 11 (monitoring), Art. 17 (reporting obligations)

---

## Severity Classification

| Level | Name | Criteria | Response Time | Notification |
|-------|------|----------|---------------|--------------|
| **P1** | Critical | Active exploitation, data breach, service-wide outage | Acknowledge: 1h, Contain: 4h | ENISA/CSIRT within 24h, all stakeholders |
| **P2** | High | Vulnerability with known exploit (but not yet exploited), single-service degradation | Acknowledge: 4h, Fix: 7 days | Security team within 24h |
| **P3** | Medium | Vulnerability without known exploit, non-critical service issue | Fix in next release | Security team in weekly review |
| **P4** | Low | Informational finding, minor misconfiguration | Track and fix opportunistically | No immediate notification |

## Incident Response Flow

```
1. DETECT → 2. TRIAGE → 3. CONTAIN → 4. ERADICATE → 5. RECOVER → 6. REVIEW
```

### 1. Detection Sources
- Traefik access logs (rate: 429 spikes)
- SOGo6 structured JSON logs (level: ERROR, CRITICAL)
- Prometheus alerts (high error rate, high latency)
- External report (security.txt, GitHub Security Advisories)
- Automated security tests (Playwright e2e security suite)

### 2. Triage

```bash
# Check error rate
curl -s http://localhost:9090/api/v1/query?query=rate(http_requests_total{status=~"5..",job="sogo6"}[5m])

# Check rate limit triggers
docker logs sogo6-server 2>&1 | grep -c "rate.limited"

# Check auth failures
docker logs sogo6-server 2>&1 | grep -c "auth.login.failure"
```

### 3. Containment
- **Network**: Block IP at Traefik level
- **Account**: Disable user account via admin API
- **Service**: Scale down or isolate affected container
- **Data**: Snapshot MariaDB and Redis for forensic analysis

### 4. Eradication
- Apply security patch
- Rotate compromised credentials
- Update firewall rules

### 5. Recovery
- Restore from backup if needed
- Monitor for recurrence (24h)
- Verify all security tests pass

### 6. Review (Post-Incident)

- **Timeline**: What happened, when, and how was it detected?
- **Root cause**: 5-Whys analysis
- **Impact**: Users affected, data exposed, duration
- **Actions**: What was done to contain and fix?
- **Lessons**: What could be improved?
- **Follow-ups**: Tracked issues with owners and deadlines

## Art. 14(3) — ENISA/CSIRT Notification Template

When a vulnerability is being actively exploited (P1), notify the national CSIRT.
Use `scripts/notify-csirt.sh` to generate the notification document.

**Required fields**:
- Product: SOGo6 (groupware suite)
- Version: affected version(s)
- Vulnerability: CVE ID (if assigned)
- Exploitation status: confirmed/ suspected/ theoretical
- Affected deployments: list of known affected instances
- Mitigation: steps users can take
- Fix availability: patch version and download URL

## Contact

- Security issues: https://github.com/tobias-weiss-ai-xr/SOGo6-dockerized/security/advisories/new
- Maintainer: https://tobias-weiss.org
- security.txt: https://sogo6.contextual-intelligence.org/.well-known/security.txt

---

# Breach Notification — GDPR Art. 33/34 & NIS2 (2026-11-29)

Applies to personal-data breaches (Confidentiality, Integrity or Availability of
personal data — Art. 4(12) GDPR). A backup that is lost in the clear is a
breach; losing only ciphertext is not (Art. 34(3)(a)).

## Timeline ladder (assessed in parallel, immediately after P1/P2 triage)

| Channel | Deadline | Trigger | Recipient | Template |
|---|---|---|---|---|
| GDPR Art. 33 | **72 h** (with rationale if later) | C/I/A loss of personal data | Hess. Beauftragter für Datenschutz u. Informationsfreiheit | § below, plus `docs/GDPR-COMPLIANCE.md` § 8 |
| GDPR Art. 34 | without undue delay | high risk to data subjects | affected users | plain-language notice, hotline, remedies |
| NIS2 | **24 h early warning**, **72 h full report**, 1 month final | significant incident of the underlying service (university as important entity) | BSI / national CSIRT + HRZ security (infra operator) | BSI platform / HRZ process |

> Coordination: in a university context the HRZ is the infrastructure operator;
> its security team leads, the stack owner provides technical details. Never
> notify supervisors about technical root causes not yet confirmed.

## GDPR Art. 33 notification contents

- nature of the breach incl. categories & approx. number of data subjects / records;
- contact of the data-protection officer (DSB) + security contact;
- likely consequences; measures taken or proposed.

## Breach register (Art. 33(5))

Maintain a running register: date, facts, effects, remedial action, notification
decisions. The audit log (`/api/admin/v1/audit-log`, SIEM export) is the
technical evidence base; retention per `SOGO_AUDIT_RETENTION_DAYS`.

## Evidence helpers in this repo

- backups: encrypted artifacts + sha256 manifest — `verify`/`restore` (tamper gate);
  decryptable only with `SOGO_AES_ENC_KEY` → document key custody/rotation.
- audit trail: hash-chained `_AUDIT_ZSET` + CEF/NDJSON export.
- incident template: sections above (CRA) reused, fields extended with GDPR/NIS2.
