# SOGo 6 — Groupware Suite (Stalwart + OpenLDAP)

> ⚠️ **UNOFFICIAL — INDEPENDENT COMMUNITY PROJECT**
>
> This repository is an independent, community-driven evaluation of SOGo 6.
> It is **not affiliated with, endorsed by, or a product of Alinto** (the
> company behind SOGo). All work here is open source.
> **Alinto is invited to incorporate any code, fixes or ideas** into the
> official SOGo project.

[![Tests](https://img.shields.io/badge/Tests-passing-success?logo=github)](.github/workflows/test.yml)
[![Helm](https://img.shields.io/badge/Helm-v3-0F1689?logo=helm)](helm/sogo6/)
[![Loki](https://img.shields.io/badge/Logs-Loki-F19734?logo=grafana)](sogo6/loki/)

Docker-based deployment of **SOGo 6** — the next-generation groupware suite (Next.js + Flask/Python) with Stalwart mail server, OpenLDAP authentication, and full observability stack.

- **Blog (EN)**: [Technical Deep Dive](https://tobias-weiss.org/content/devops/sogo6-evaluation-technical-deep-dive)
- **Blog (DE)**: [Evaluierung — Technische Analyse](https://tobias-weiss.org/content/devops/sogo6-evaluierung-technische-analyse)

## Architecture

```mermaid
graph TD
    ingress["Ingress — Traefik / Nginx / K8s"]
    server["SOGo 6 Server<br/>Flask · Python · :5000"]
    ui["SOGo 6 UI<br/>Next.js 16 · :3000"]
    redis["Redis<br/>Cache / Sessions"]
    db["PostgreSQL / MariaDB<br/>Choose one"]
    ldap["OpenLDAP<br/>Authentication"]
    stalwart["Stalwart<br/>Mail / IMAP / SMTP"]
    monitoring["Monitoring <i>(optional)</i><br/>Prometheus · Grafana · Loki · Promtail"]
    mcp["MCP Sidecar <i>(optional)</i><br/>agent tools · :9000"]

    ingress -- "/api" --> server
    ingress -- "/" --> ui
    ui -.->|"REST API"| server
    server --> redis
    server --> db
    server --> ldap
    server --> stalwart
    mcp -.->|"agent facade"| server
    mcp -- "MCP tools" --> mcp_client["AI client<br/>Claude / Cursor / ..."]
    ldap --> monitoring
```
```

## Quick Start

```bash
# 1. Clone with submodules
git clone --recurse-submodules https://github.com/tobias-weiss-ai-xr/SOGo6-dockerized.git
cd SOGo6-dockerized

# 2. Copy and configure environment
cp .env.example .env
# Generate all required secrets (vault secrets/sogo6.vault.env, merged into .env;
# SOGO_P_DB_PASS = MARIADB_PASSWORD and SOGO_LDAP_BIND_PASSWORD = LDAP_ADMIN_PASSWORD
# are kept identical automatically):
make secrets
# Or edit .env manually — at minimum set:
#   SOGO_P_ADMIN_PWD, SOGO_P_VOUCHER_SECRET (exactly 32 chars), SOGO_SECRET_KEY,
#   SOGO_AES_ENC_KEY, SOGO_P_DB_PASS = MARIADB_PASSWORD (and MARIADB_ROOT_PASSWORD),
#   LDAP_ADMIN_PASSWORD, SOGO_LDAP_BIND_PASSWORD (= LDAP_ADMIN_PASSWORD)
#   — for a reverse-proxied deployment also SOGO_P_PUBLIC_BASE_URL (scheme, host, port)
#
# ⚠️  The server seeds its config from the init JSON **once, on first boot**.
#   If you set/change any of the above AFTER the first boot, login will start
#   returning 401/500 (stale config in DB). Re-apply the current .env with:
#     bash sogo6/scripts/reseed.sh

# 3. Generate TLS certs and start (MariaDB - default)
make certs
make start

# 4. Initialize SOGo (creates DB tables + default config)
make init

# 5. Open the UI
open http://localhost:3000
```

**Minimal** (SOGo only — bring your own DB, mail, auth):
```bash
docker compose up -d
```

**PostgreSQL** instead of MariaDB:
```bash
docker compose --profile mail-stalwart --profile db-postgres --profile auth-ldap up -d
```

📖 **Database Switch Guide**: See [`docs/guides/DATABASE_SWITCH.md`](docs/guides/DATABASE_SWITCH.md) for detailed instructions on switching between PostgreSQL and MariaDB.

## Profiles

| Profile | What it adds | Command |
|---------|-------------|---------|
| `mail-stalwart` | Stalwart IMAP/SMTP/Sieve | `docker compose --profile mail-stalwart up -d` |
| `db-mariadb` | MariaDB (default database) | `docker compose --profile db-mariadb up -d` |
| `db-postgres` | PostgreSQL (alternative) | `docker compose --profile db-postgres up -d` |
| `auth-ldap` | OpenLDAP user directory | `docker compose --profile auth-ldap up -d` |
| `nginx` | Nginx reverse proxy + TLS | `docker compose --profile nginx up -d` |
| `agent` | Celery async job worker | `docker compose --profile agent up -d` |
| `agents` | MCP sidecar (agent action tools on :9000) | `docker compose --profile agents up -d` |
| `minio` | S3-compatible object storage | `docker compose --profile minio up -d` |
| `monitoring` | Prometheus + Grafana + Loki | `docker compose --profile monitoring up -d` |

### Database Selection

The database is controlled by **one file**: `sogo6/config/process.conf`. Edit it to switch:

```bash
# 1. Stop everything
docker compose down -v

# 2. Edit process.conf — uncomment ONE database section:
vi sogo6/config/process.conf

#   For MariaDB (default):
#     SOGO_P_DB_TYPE=MySQL
#     SOGO_P_DB_HOST=sogo6-mariadb
#     SOGO_P_DB_PORT=3306

#   For PostgreSQL:
#     SOGO_P_DB_TYPE=PostgreSQL
#     SOGO_P_DB_HOST=sogo6-postgres
#     SOGO_P_DB_PORT=5432

# 3. Start with the matching profile

# MariaDB:
docker compose --profile mail-stalwart --profile db-mariadb --profile auth-ldap up -d
# or: make start

# PostgreSQL:
docker compose --profile mail-stalwart --profile db-postgres --profile auth-ldap up -d
# or: make start-alt

# 4. Initialize SOGo
bash sogo6/scripts/init-sogo6.sh
```

⚠️ **Important**: Always `docker compose down -v` when switching — the process.conf is mounted read-only into the container. Only enable ONE database profile at a time.

### Mail Server Image (Stalwart)

`mail-stalwart` defaults to stock `stalwartlabs/stalwart:v0.16.21`. To run the AGPL
**stalwart-rewrite fork (1.2.1)** instead, build the image from the private fork
with Nix (`deploy/stalwart-rewrite/image.nix`, see its header) and switch by env
only — no compose edit needed:

```bash
docker load < result                                   # stalwart-rewrite:1.2.1-nix
# .env:
#   STALWART_IMAGE=stalwart-rewrite:1.2.1-nix
#   STALWART_CONFIG_JSON=./sogo6/stalwart/config.v12.json   # fresh store data-v12.db
docker compose --profile mail-stalwart up -d --force-recreate --no-deps sogo6-stalwart
deploy/stalwart-post-upgrade.sh                        # converges the registry (idempotent)
```

* The 1.x fork **refuses pre-1.0 stores** (schema gate), hence the fresh DB in the
  same volume; the 0.16 `data.db` is left untouched. **Rollback** = remove both
  env lines (or set them back) and recreate the container.
* The server config lives in the registry (JMAP API), not in a TOML/JSON file;
  `deploy/stalwart-post-upgrade.sh` is the single convergence tool for both
  images (LDAP directory, default auth, domain, `imap` :143 listener, plain-text
  IMAP for sogo6-server, stdout logging, baked Web UI). Re-run it after every
  image or store change.
* **Outgoing mail from sogo6-server goes through Stalwart's authenticated
  `submissions` listener** (implicit TLS :465, `AUTH PLAIN` as the logged-in
  user). Port 25 is the MX listener and offers no AUTH — mail handed over there
  unauthenticated fails SPF/DMARC for the sender's own domain and is classified
  straight into Junk Mail. Set it once per sogo6-server database (default domain
  settings; every domain without overrides inherits them):
  `python3 deploy/sogo6-outgoing-smtp.py <admin-user> <admin-pass> --apply`
  (admin API only, no restart; idempotent and verified by read-back).

### App Images without a Registry (Nix)

`sogo6-ui` and `sogo6-mcp` can be built as **standalone Nix images** instead of
Dockerfile builds, for hosts that cannot pull base images. Same nixpkgs pin as
the stalwart-rewrite image, same tag-in-`.env` switch:

```bash
deploy/nix/build.sh sogo6-ui          # -> loaded: sogo6-ui:<pin>-nix
# .env:  SOGO_UI_IMAGE=sogo6-ui:<pin>-nix   (SOGO_MCP_IMAGE, SOGO_SERVER_IMAGE likewise)
# COMPOSE_FILE=…:docker-compose-sogo6.nix.yaml          (override file last)
docker compose up -d --no-build sogo6-ui sogo6-mcp sogo6-server
```

Details, update procedure (npm lock hash) and rollback: `deploy/nix/README.md`.

## Features

**In production on vhrz2392**: LDAP auth, mail/calendar/contacts/tasks/
notes, Stalwart (1.2.x fork) with registry bootstrap, nginx TLS, agent
action layer (MCP sidecar + UI assistant).

**Shipped with test coverage, not yet operated**: SAML2 federation,
WebAuthn passkeys, API tokens, S/MIME + PGP, CalDAV/CardDAV sync,
shared mailboxes + team calendars, resource booking, Sieve editor, DNS
wizard, audit log, backup, quotas, webhooks, SCIM, JMAP/ActiveSync.

**Wide but shallow** (API + admin page, no tests, no deployment): the
verticals (HIPAA, eIDAS, education, non-profit), Matrix chat, helpdesk,
CRM-light, workflow builder, mobile-app pairing.

The feature catalogue is [`.openspec/specs/roadmap.spec.md`](.openspec/specs/roadmap.spec.md);
what is actually proven, and what is next, is
[`docs/guides/ROADMAP.md`](docs/guides/ROADMAP.md).

## Deployment Options

### Docker Compose (local/production)
Full production stack with 8+ services. See `docker-compose.yaml`.

### Kubernetes (Helm)
```bash
helm upgrade --install sogo6 helm/sogo6 \
  --set secrets.postgresPassword="..." \
  --set secrets.ldapAdminPassword="..." \
  --set secrets.intercomSharedSecret="..." \
  --set secrets.scimBearerToken="..."
```
See `helm/sogo6/` for all options (6 services, autoscaling, network policies, monitoring).

### Remote Deployment
```bash
cd deploy/mariadb-e2e
./deploy-remote.sh --host vhrz2392
```

### E2E Test Suite
```bash
cd deploy/mariadb-e2e
docker compose up -d
./run-e2e-tests.sh
```
Supports any target host: `./run-e2e-tests.sh --host vhrz2392`

## Agent Action Layer

SOGo6 exposes a machine-usable **agent action facade** under `/api/user/v1/agent/*` — 27 actions
covering mail (send/drafts/folders/search/batch), calendar (events/free-busy/slots/invitations),
contacts (CRUD/search) and AI assist (summarize/suggest-reply/natural-language search).

- **Single source of truth**: every action is registered in the facade's `ACTIONS` registry and
  advertised through `GET /api/user/v1/agent/manifest` (scopes, methods, paths, descriptions).
- **Auth**: API-token bearer tokens (`sogo_…` user tokens, `sogoimp_…` impersonation) with explicit
  scopes (`mail:read`, `mail:send`, `calendar:read`, `contacts:read`, …) — see `docs/specs` and
  the agent-auth spec. The facade **never** serves anonymous calls; verified error codes:
  missing bearer → `S000208`, invalid token → `S000512`, insufficient scope → `S000513`.
  Mint a token as a logged-in user: `POST /api/user/v1/api-tokens` with
  `{"label": "…", "scopes": ["mail:read", …]}` (the raw token is returned once; revoke with
  `DELETE /api/user/v1/api-tokens/{id}`). A token carries the creator's mail login, so mail and
  calendar tools act as that user — verified live on vhrz2392 (`mail.folders.list` → `S000000`).
- **MCP sidecar** (`deploy/sogo6-mcp`, profile `agents`): exposes the whole facade as one MCP
  tool per action (27 tools) on `127.0.0.1:9000`, forwarding the client's bearer token verbatim.
  It registers **tools only** — no sampling/prompts/resources, and it holds no credentials.
  On vhrz2392 the sidecar is additionally routed through the nginx vhost
  (`location /mcp` in `sogo6/nginx/nginx.conf`), reachable as `https://127.0.0.1:9443/mcp`
  (the container publishes loopback-only; external ingress is an open host-level decision).
  CI gate: `deploy/ci/mcp-gate.py` — 7 checks (initialize, 27 tools, `S000208`/`S000512`
  negatives, token reads incl. `mail.folders.list`, `S000513` scope refusal, token revoked),
  green on `main`. See [`deploy/sogo6-mcp/README.md`](deploy/sogo6-mcp/README.md) and the
  agent-layer section of [`docs/THREAT-MODEL.md`](docs/THREAT-MODEL.md).
- **UI assistant actions**: the AI panel can attach reviewable one-click actions (send draft,
  create event, create contact) executed through the same facade with the browser session.

```bash
# Bring up the sidecar
make dev-mcp            # or: docker compose --profile agents up -d sogo6-mcp

# Check it (login -> manifest -> MCP tool)
curl -s -X POST http://127.0.0.1:5001/api/user/v1/auth/login -H "Content-Type: application/json" \
  -d '{"username":"you@example.org","password":"..."}' | jq .data.jwt_token
docker compose --profile agents ps          # sogo6-mcp  healthy
```

## Observability

### Metrics (Prometheus)
All services expose `/metrics` endpoints. Enable with `--profile monitoring`.

### Logs (Loki)
Structured JSON logs auto-parsed by Promtail (extracts `request_id`, `user`, `domain`, `level`).
Grafana datasource with `request_id` derived fields for log→trace correlation.

### Testing
Backend unit tests live in `sogo6-server/tests/`; frontend tests in
`sogo6-ui/src/**/__tests__/` (jest). The protocol/feature suite (API,
parity, soak) lives in the sibling
[`SOGo6-testsuite`](https://github.com/tobias-weiss-ai-xr/SOGo6-testsuite) repo (`bin/sg`).
Test matrix and CI internals: [`docs/development/TESTING.md`](docs/development/TESTING.md).

The agent action layer has its own suites: `tests/test_service/test_AgentSpecContract.py`
(spec-contract + scenario traceability, server), `src/components/__tests__/action-executor.test.tsx`
(UI), and `deploy/sogo6-mcp/test_server.py` (sidecar).

```bash
make test           # backend + frontend unit tests
make test-mcp       # MCP sidecar tests (needs deploy/sogo6-mcp/.venv)
make test-smoke     # quick health check (API + UI)
make test-contract  # hypothesis property-based tests
make test-dev       # tests inside the dev container
```

## Security & CRA Readiness

Software used by large organizations and public institutions must soon
comply with the **EU Cyber Resilience Act (CRA)** — CE marking for software,
SBOMs, coordinated vulnerability disclosure, and guaranteed security
updates.

**Important:** CRA conformity is **not** a technical feature and cannot be
claimed by an open-source project. Conformity assessment (technical file,
CE marking, ENISA/CSIRT reporting) is the responsibility of the
manufacturer or the operating organization. What this project provides is
the **technical and organizational groundwork** that makes that conformity
assessment significantly less costly:

- **SBOM generation** (CycloneDX) in CI — repo and all container images
- **Trivy vulnerability scanning** (HIGH/CRITICAL) on every CI run
- **Hardened containers** — minimal images, non-root where possible,
  healthchecks, no debug tooling in production
- **Tamper-evident audit log** with hash chain + SIEM export (backend)
- **At-rest encryption** — AES-256-GCM (HIPAA-grade, backend)
- **Security-focused CI** — shellcheck, secrets in vault (never in git),
  dependency pinning
- **Coordinated disclosure policy** — SECURITY.md + security.txt
- **Structured JSON logging** + Prometheus metrics for security monitoring

> ⚠️ The operator still carries the formal conformity obligations (CRA
> conformity assessment, technical documentation, vulnerability reporting).
> We welcome discussion and contributions on closing the remaining gaps —
> see `CRA-READINESS.md`.

## Project Structure

```
├── sogo6-server/         # Flask/Python backend (submodule)
├── sogo6-ui/             # Next.js frontend (submodule)
├── docker-compose.yaml   # Production stack
├── helm/sogo6/           # Kubernetes Helm chart
├── deploy/               # Deployment configs + gitops
│   └── sogo6-mcp/        #  MCP sidecar (agent action tools)
├── sogo6/                # Service configs
│   ├── loki/             #  Loki/Promtail configuration
│   ├── grafana/          #  Grafana datasource provisioning
│   └── prometheus/       #  Prometheus rules, alerts, dashboards
├── scripts/              # typecheck-gate, validate-specs, validate-links
├── openspec/             # Spec-driven development artifacts
└── docs/                 # Documentation
```

## CI Pipeline

`.github/workflows/test.yml` — five jobs per push, all required green:

1. **Security scan** — Trivy (HIGH/CRITICAL) on repo + Dockerfiles, SBOM
2. **Lint** — shellcheck on `sogo6/scripts/*.sh`
3. **UI Build & Test** — type gate, jest, Next.js build
4. **Stack build + backend tests** — compose stack, Stalwart registry
   bootstrap, SMTP→IMAP mail-flow gate, integration + contract tests
5. **OWASP ZAP Baseline** — passive scan of the UI

Private submodules are checked out with the `CI_SUBMODULE_TOKEN` secret.
Details and debugging recipes: [`docs/development/TESTING.md`](docs/development/TESTING.md).

## Environment Variables

See `.env.example` for all options (every variable `docker-compose.yaml`
interpolates, with its compose default). **Required** — the server refuses to
start or login fails without them; `make secrets` generates them:

| Variable | Purpose |
|----------|---------|
| `SOGO_P_ADMIN_PWD` | Admin API password (server refuses to start if empty/default) |
| `SOGO_P_VOUCHER_SECRET` | JWT/Fernet secret, exactly 32 chars |
| `SOGO_SECRET_KEY` | Flask app secret key |
| `SOGO_AES_ENC_KEY` | AES key for sensitive DB data (32 chars) |
| `SOGO_P_DB_PASS` / `MARIADB_PASSWORD` | DB password, both identical (db-mariadb profile) |
| `MARIADB_ROOT_PASSWORD` | MariaDB root password (db-mariadb profile) |
| `LDAP_ADMIN_PASSWORD` | OpenLDAP admin password |
| `SOGO_LDAP_BIND_PASSWORD` | LDAP bind password, identical to `LDAP_ADMIN_PASSWORD` |
| `PG_PASSWORD` | only for the db-postgres profile |
| `SOGO_P_PUBLIC_BASE_URL` | public origin behind a reverse proxy (scheme, host, port) |

The DB is seeded **once, on first boot** from these; changing one later needs
`bash sogo6/scripts/reseed.sh`.

Optional tokens with an empty default: `INTERCOM_SHARED_SECRET` (OpenCloud
intercom), `SCIM_BEARER_TOKEN` (SCIM provisioning), `STALWART_SECRET`
(Stalwart fallback admin).

## Development

```bash
# Dev stack with hot reload
docker compose up -d --build

# Tests
cd sogo6-ui && npx jest        # Frontend
cd sogo6-server && pytest       # Backend
cd ../SOGo6-testsuite && bin/sg run --target sogo6  # Full suite (moved)

# Shell access
docker compose exec sogo6-server bash
docker compose exec sogo6-ui sh
docker compose exec sogo6-postgres psql -U sogo
```

## License

MIT
