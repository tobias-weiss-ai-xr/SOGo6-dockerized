# ══════════════════════════════════════════════════════════════════════════════
# SOGo 6 — Makefile
# ══════════════════════════════════════════════════════════════════════════════
# Usage:
#   make setup       # First-time setup (clone + build)
#   make start       # Start full production stack
#   make dev         # Start development stack
#   make test        # Run test suite
#   make shell       # Shell into server container
# ══════════════════════════════════════════════════════════════════════════════

.DEFAULT_GOAL := help

# ── Profile presets ─────────────────────────────────────────────
PROD_PROFILES   := --profile mail-stalwart --profile db-mariadb --profile auth-ldap
ALT_PROFILES    := --profile mail-stalwart --profile db-postgres --profile auth-ldap
DEV_COMPOSE     := -f docker-compose.dev.yaml

.PHONY: setup build start stop restart status logs clean reset init test-throttles
.PHONY: dev dev-stop dev-status dev-logs dev-clean dev-reset dev-debug
.PHONY: test test-smoke test-full test-e2e test-dev
.PHONY: validate-specs validate-links spec-check spec-validate
.PHONY: typecheck sbom translations verify-dev
.PHONY: nix-ui nix-mcp
.PHONY: validate-specs validate-links spec-check spec-validate
.PHONY: shell shell-ui shell-db shell-redis shell-ldap
.PHONY: help

# ── Setup ────────────────────────────────────────────────────────
setup:
	bash sogo6/scripts/setup.sh

init:
	bash sogo6/scripts/init-sogo6.sh

hooks:
	git config core.hooksPath deploy/githooks
	git -C sogo6-server config core.hooksPath .githooks
	@echo "hooks enabled: superproject (pre-commit, pre-push) + sogo6-server (pre-commit)"

secrets:
	bash sogo6/scripts/manage-secrets.sh

certs:
	bash sogo6/scripts/gen-certs.sh

# Test stacks only: raises stalwart sender throttles (50/s, 300/hour) so
# automated mail delivery doesn't 452. Shipped defaults stay low (5/s,
# 25/hour) for demo/prod. Run after 'make init' and after recreating the
# stalwart volume; restarts sogo6-stalwart (SMTP core reads throttles at boot).
test-throttles:
	docker run --rm -i --network sogo6_sogo6-net -e STALWART_SECRET python:3.12-alpine python - --test-stack < sogo6/scripts/raise-mail-throttles.py
	docker restart sogo6-stalwart
	@echo "Throttles raised + stalwart restarted."

# ── Nix images (registry-less hosts; deploy/nix/README.md) ───────
# Build + load on the Docker host, then pin the printed tag in .env.
nix-ui:
	deploy/nix/build.sh sogo6-ui

nix-mcp:
	deploy/nix/build.sh sogo6-mcp

# ── Production Stack ─────────────────────────────────────────────
build:
	docker compose build --parallel
	docker images --filter "reference=sogo6*" --format "{{.Repository}}:{{.Tag}}"

start: start-full

start-full:
	docker compose $(PROD_PROFILES) up -d --wait --wait-timeout 180
	docker compose ps

start-alt:
	docker compose $(ALT_PROFILES) up -d --wait --wait-timeout 180
	docker compose ps

start-minimal:
	docker compose up -d --wait --wait-timeout 60
	docker compose ps

stop:
	docker compose down

restart: stop start

status:
	docker compose ps

logs:
	docker compose logs --tail=100 -f

clean:
	docker compose down -v
	@echo "Volumes removed."

reset: clean start init
	@echo "Stack reset complete. Run 'make init' again for domain config."

# ── Development Stack ────────────────────────────────────────────
dev: dev-start

dev-build:
	docker compose $(DEV_COMPOSE) build --parallel

dev-start:
	docker compose $(DEV_COMPOSE) up -d --wait --wait-timeout 180
	docker compose $(DEV_COMPOSE) ps

dev-stop:
	docker compose $(DEV_COMPOSE) down

dev-restart: dev-stop dev-start

dev-status:
	docker compose $(DEV_COMPOSE) ps

dev-logs:
	docker compose $(DEV_COMPOSE) logs --tail=100 -f

dev-clean:
	docker compose $(DEV_COMPOSE) down -v
	@echo "Dev volumes removed."

dev-reset: dev-clean dev-start init
	@echo "Dev reset complete."

dev-debug:
	@echo "Starting dev stack with tools..."
	docker compose $(DEV_COMPOSE) up -d --wait
	@echo ""
	@echo "  UI:            http://localhost:3000"
	@echo "  API:           http://localhost:5001"
	@echo "  PgAdmin:       http://localhost:5050 (dev@example.org / password123)"
	@echo "  Redis Insight: http://localhost:5540"
	@echo "  Mailhog:       http://localhost:8025"
	@echo "  Prometheus:    http://localhost:9090"
	@echo "  Grafana:       http://localhost:3001"
	@echo "  LDAP Admin:    http://localhost:8081"

# ── Extra Dev Tools (profiles) ──────────────────────────────────
dev-pgadmin:
	docker compose $(DEV_COMPOSE) up -d sogo6-pgadmin

dev-redisinsight:
	docker compose $(DEV_COMPOSE) up -d sogo6-redisinsight

dev-mailhog:
	docker compose $(DEV_COMPOSE) up -d sogo6-mailhog

dev-ldap-tools:
	docker compose $(DEV_COMPOSE) up -d sogo6-ldapadmin sogo6-lam sogo6-ladon sogo6-wd-ldap

dev-agent:
	docker compose $(DEV_COMPOSE) --profile agent up -d

# Agent action layer: MCP sidecar (profile: agents)
dev-mcp:
	docker compose $(DEV_COMPOSE) --profile agents up -d sogo6-mcp

mcp-build:
	docker compose $(DEV_COMPOSE) --profile agents build sogo6-mcp

# Regenerate the MCP sidecar's manifest snapshot from the facade's ACTIONS
# registry (run after adding/renaming actions; the sidecar's tool list is
# registry-exact only while the snapshot is current).
snapshot:
	cd sogo6-server && ../deploy/sogo6-mcp/gen_manifest_snapshot.py

# MCP sidecar tests (needs ./deploy/sogo6-mcp/.venv with fastmcp+httpx+pytest)
#   python3 -m venv deploy/sogo6-mcp/.venv && deploy/sogo6-mcp/.venv/bin/pip install -r deploy/sogo6-mcp/requirements.txt pytest
test-mcp:
	deploy/sogo6-mcp/.venv/bin/python -m pytest deploy/sogo6-mcp/test_server.py -q

dev-minio:
	docker compose $(DEV_COMPOSE) --profile minio up -d

dev-monitoring:
	docker compose $(DEV_COMPOSE) --profile monitoring up -d

dev-db-alternative:
	docker compose $(DEV_COMPOSE) --profile db-mariadb up -d

# ── Shell Access ────────────────────────────────────────────────
shell:
	docker compose $(DEV_COMPOSE) exec sogo6-server /bin/sh

shell-ui:
	docker compose $(DEV_COMPOSE) exec sogo6-ui /bin/sh

shell-db:
	docker compose $(DEV_COMPOSE) exec sogo6-postgres psql -U sogo -d sogo

shell-redis:
	docker compose $(DEV_COMPOSE) exec sogo6-redis redis-cli

shell-ldap:
	docker compose $(DEV_COMPOSE) exec sogo6-ldap ldapsearch -x -H ldap://localhost:389 -b dc=example,dc=org

# ── Tests ───────────────────────────────────────────────────────
test:
	cd sogo6-server && python3 -m pytest tests/ -v --tb=short --ignore=tests/test_integration --ignore=tests/test_properties
	cd sogo6-ui && npx jest --passWithNoTests --maxWorkers=2

test-smoke:
	@command -v curl >/dev/null 2>&1 || { echo "curl not installed"; exit 1; }
	curl -sf http://localhost:5001/api/user/v1/system && echo " → API healthy" || echo "API not running (start with: make dev)"
	curl -sf http://localhost:3000 >/dev/null && echo " → UI healthy" || echo "UI not running"

test-full: test test-contract
	@echo "Full test suite complete."

test-dev:
	SOGO_INTEGRATION_TESTS=1 docker compose $(DEV_COMPOSE) exec sogo6-server \
	  python -m pytest /app/tests -v --tb=short

test-e2e:
	@echo "E2E tests are in the SOGo6-testsuite repository."
	@echo "Clone https://github.com/tobias-weiss-ai-xr/SOGo6-testsuite"
	@echo "Then: ./bin/sg run --target sogo6 --suite suites/feature/api-test.suite.sh"
	@exit 1

test-contract:
	cd sogo6-server && python3 -m pytest tests/test_properties/ -v --tb=short -x 2>/dev/null || \
	  echo "Install hypothesis: pip install hypothesis"

# ── OpenSpec Validation ────────────────────────────────────────
validate-specs:
	@echo "Validating OpenSpec structure..."
	./scripts/validate-specs.sh

validate-links:
	@echo "Validating OpenSpec links..."
	./scripts/validate-links.sh || true

spec-validate: validate-specs validate-links

spec-check: validate-specs
	@echo "OpenSpec validation complete."

# ── Developer Tools ─────────────────────────────────────────────
typecheck:
	@bash scripts/typecheck-gate.sh

sbom:
	@bash scripts/generate-sbom.sh

translations:
	@python3 scripts/generate-translations.py

verify-dev:
	@bash scripts/verify-dev.sh

# ── Info ────────────────────────────────────────────────────────
help:
	@echo "SOGo 6 Development & Production Makefile"
	@echo ""
	@echo "=== PRODUCTION STACK ==="
	@echo "  make setup       First-time setup (clone + build)"
	@echo "  make build       Build Docker images"
	@echo "  make start       Start full stack (Stalwart + MariaDB + LDAP)"
	@echo "  make start-alt   Start with PostgreSQL"
	@echo "  make start-minimal  Start core only"
	@echo "  make stop        Stop stack"
	@echo "  make status      Container status"
	@echo "  make logs        Tail logs"
	@echo "  make clean       Remove containers + volumes"
	@echo "  make reset       Clean + start + init"
	@echo "  make init        Initialize via Admin API"
	@echo "  make test-throttles  Raise stalwart throttles (TEST stacks only)"
	@echo "  make secrets     Generate secrets vault"
	@echo "  make certs       Generate TLS certs"
	@echo ""
	@echo "=== DEVELOPMENT STACK ==="
	@echo "  make dev         Start dev stack (hot reload + tools)"
	@echo "  make dev-stop    Stop dev stack"
	@echo "  make dev-debug   Start with all debugging tools"
	@echo "  make shell       Shell into server container"
	@echo "  make shell-ui    Shell into UI container"
	@echo "  make dev-pgadmin Start PgAdmin"
	@echo "  make dev-mailhog Start Mailhog"
	@echo "  make dev-ldap-tools Start LDAP admin tools"
	@echo "  make dev-monitoring Start Prometheus + Grafana"
	@echo ""
	@echo "=== TESTS ==="
	@echo "  make test        Backend + frontend unit tests"
	@echo "  make test-smoke  Quick health check (API + UI)"
	@echo "  make test-full   All unit tests + contract tests"
	@echo "  make test-dev    Run tests inside the dev container"
	@echo "  make test-e2e    E2E tests (requires SOGo6-testsuite repo)"
	@echo "  make test-contract  Hypothesis property-based tests"
	@echo ""
	@echo "=== DEVELOPER TOOLS ==="
	@echo "  make typecheck    TypeScript regression gate (sogo6-ui)"
	@echo "  make sbom         Generate CycloneDX SBOMs (CRA Art. 13)"
	@echo "  make translations  Generate locale translation files"
	@echo "  make verify-dev   Verify dev environment setup"
	@echo "  make spec-check   Validate OpenSpec specs"
