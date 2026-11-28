# Testing

> The runnable end-to-end/protocol suite (shell + Playwright, `sg` harness,
> SOGo5 parity) lives in
> [SOGo6-testsuite](https://github.com/tobias-weiss-ai-xr/SOGo6-testsuite).
> This page covers the tests in this repo and how CI runs them.

## What runs where

| Layer | Suite | Command | Needs a stack |
|-------|-------|---------|---------------|
| Server unit | `sogo6-server/tests/` minus integration/properties | `make test` | no |
| Server contract | hypothesis property tests, `tests/test_properties/` | `make test-contract` | no |
| Server integration | `tests/test_integration/` (Flask test client, real DB/LDAP/Redis) | `make test-dev` | yes |
| UI | jest, `sogo6-ui/src/**/__tests__/` | `make test` | no |
| MCP sidecar | `deploy/sogo6-mcp/test_server.py` | `make test-mcp` | no |
| Smoke | API + UI health endpoints | `make test-smoke` | yes |
| Mail flow | `deploy/ci/mail-flow-gate.py` | see below | yes |
| E2E / protocol parity | SOGo6-testsuite | `cd ../SOGo6-testsuite && bin/sg run --target sogo6` | yes |

`make test` runs the server unit suite and the UI jest suite and is the
local gate before pushing; the UI's own pre-push hook runs its full jest suite.

### Integration tests

`tests/test_integration/` boots the Flask app against the real services
(MariaDB, LDAP, Redis) and needs the server's environment — secrets, DB
credentials and `SOGO_TEST_USER` / `SOGO_TEST_PASSWORD` — exactly as the
container has them. Run them inside the stack, not on the host:

```bash
make start-dev && make test-dev
```

### Mail-flow gate

`deploy/ci/mail-flow-gate.py` submits one message over Stalwart's
authenticated submission port and waits for it in the recipient's IMAP
INBOX — the path taken by password-reset mails and by users' outgoing
mail. It runs in CI after `deploy/stalwart-post-upgrade.sh` (idempotent
registry bootstrap) and works against a live box via the published
loopback ports:

```bash
SENDER_PASS=… RCPT_PASS=… python3 deploy/ci/mail-flow-gate.py
# exit 0 = delivered to INBOX, 2 = junked, 1 = not delivered
```

## CI (`.github/workflows/test.yml`)

Five jobs run on every push to `main`/`dev`:

| Job | Does |
|-----|------|
| Lint shell scripts | shellcheck (`--severity=error`, same as the pre-commit hook) |
| Security scan | Trivy fs scan of the repo and the two Dockerfiles, SBOM upload; fails on HIGH/CRITICAL |
| UI Build & Test | `tsc --noEmit` gated against `scripts/tsc-error-baseline.txt` (new type errors block), jest, Next build |
| Stack build + backend tests | build images, compose up, init, Stalwart gate, mail-flow gate, integration + contract tests |
| OWASP ZAP Baseline Scan | passive scan of the UI, report artifact |

**Private checkouts.** `sogo6-server` and `sogo6-ui` are private
submodules; `actions/checkout` does not hand its token to `git submodule`,
so every job configures a global `insteadOf` credential from the
`CI_SUBMODULE_TOKEN` secret and runs `git submodule update --init
--recursive` itself. Without that, every job except lint dies at checkout
with `could not read Username for 'https://github.com'`.

The cross-repo SOGo6-testsuite checkout is `continue-on-error`: its step
is skipped when the clone fails, so a missing PAT never masks a real
test result — but it also means the testsuite is **not** a gate today.

**Dependencies.** Trivy reads `sogo6-server/poetry.lock` and
`sogo6-ui/package-lock.json`. To clear a finding, bump the lock file
(`poetry update <pkg> --lock` / `npm update <pkg>`), run the local gate,
and bump the submodule pointer:

```bash
cd sogo6-server && poetry update certifi --lock && git commit -am "deps: …" && git push
cd .. && git add sogo6-server && git commit -m "submodules: sogo6-server <sha>" && git push
```

Push submodules **before** the superproject; `deploy/githooks/pre-push`
enforces that order (install with `git config core.hooksPath deploy/githooks`).

### Debugging a red run

```bash
gh run list --limit 1                       # id, head sha, conclusion
gh run view <id> --json jobs                # which job, which step
gh run view <id> --log-failed               # the failing step's log
```

A run cancelled right after a passing step is usually a superseded run
(the workflow-level concurrency group cancels in-progress runs on the next
push), not a failure.

## Writing tests

- Server: pytest, plain functions or `Test*` classes; fixtures in
  `tests/conftest.py` (env defaults) and `tests/test_integration/conftest.py`
  (`app`, `client`). Config lives in `pyproject.toml` (`[tool.pytest.ini_options]`).
- UI: jest + React Testing Library, files next to the code as
  `__tests__/*.test.tsx`. These suites use jest globals — run them with
  `npx jest <path>`, not vitest.
- UI test realms: `sogo6-ui/jest.global-polyfills.cjs` is the single table of
  Node globals the jest realms lack (`AsyncLocalStorage` is not a Node global
  on v20 or v22, and jsdom never has it). It is installed in the parent
  (`jest.config.mjs`, *before* `next/jest.js` creates Next's ALS singletons)
  and in every worker (`jest.setup.ts`). Do not polyfill in tests by hand —
  add a row. `JEST_NO_GLOBAL_POLYFILLS=1` (or the `workflow_dispatch` toggle
  `ui_no_global_polyfills`) disables all of them on purpose, e.g. to confirm a
  `Invariant: AsyncLocalStorage accessed in runtime where it is not available`
  really comes from here.
- `flask-smorest` validates the request body (`@blp.arguments`) **before**
  the view body runs. A test that asserts a handler-internal rejection
  (e.g. a scope `403`) must send a schema-valid payload, otherwise the
  schema's `422` short-circuits it.
- Integration tests that need the services fail fast on the host with
  `Redis server is unavailable` — that is the signal to use `make
  test-dev`, not a bug.

## References

- Server coverage: `sogo6-server/tests/run-coverage.sh`
- MCP smoke against a live sidecar: `deploy/sogo6-mcp/e2e_smoke.py`,
  `deploy/sogo6-mcp/README.md`
- Agent action-layer suites (facade/auth/spec contract):
  `openspec/specs/agent-actions/`, `openspec/specs/agent-auth/`
