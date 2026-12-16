# GitOps auto-deploy

Each host polls its own repo's `main` every 15 min via cron and redeploys only
when the branch moved. No inbound access needed (works behind VPN/NAT).

Script: `deploy/gitops-update.sh` — flock-guarded (one run per host), skips if
local edits to tracked files or submodules would be lost, hard-resets to
`origin/main`, then `docker compose up -d --wait` (health-checked rollout). The
script only acts when `origin/main` moved, so a push is the staging lever: land
every change that should share one restart window in a single push. A deploy
applies whatever changed in the compose *model* (image, env, ports, volumes,
command …) — a push that only touches docs leaves the containers alone.
Exceptions and properties worth knowing:

- **nginx** is special-cased: its config is a single-file bind mount and git
  replaces the inode on checkout, so the script force-recreates `sogo6-nginx`
  whenever `sogo6/nginx/` changed between the two commits.
- **`depends_on` cascade**: recreating a dependency (e.g. redis) recreates the
  services that depend on it with `condition: service_healthy` (server, mcp).
- **No auto-rollback**: on failed health the new containers stay up for
  inspection; `git reflog` in the checkout has the previous SHA (`git reset
  --hard <sha>` plus a manual run rolls back).
- Log: the cron redirect target.

Two modes, one script:

| mode  | flag                | what `up` does                                                                                          | host                        |
|-------|---------------------|---------------------------------------------------------------------------------------------------------|-----------------------------|
| build | default             | `compose pull --ignore-buildable`, pre-pull of Dockerfile base images, `up -d --build --wait`            | 42.20 (direct internet)     |
| prebuilt | `GITOPS_NO_BUILD=1` | `up -d --no-build --wait` only — images are built on the host with `deploy/nix/build.sh` and pinned in `.env` via `docker-compose-sogo6.nix.yaml` (last in `COMPOSE_FILE`) | vhrz2392 (registry behind proxy) |

## Install (42.20, user `weiss`, repo at `~/sogo6-test`)

COMPOSE_FILE must list all three files — the running project uses traefik +
override (per `docker compose ls`); default resolution would miss traefik.

    cd ~/sogo6-test && git pull
    (crontab -l; echo '*/15 * * * * REPO_DIR=$HOME/sogo6-test COMPOSE_FILE=docker-compose.yaml:docker-compose.traefik.yaml:docker-compose.override.yaml $HOME/sogo6-test/deploy/gitops-update.sh >> $HOME/sogo6-test/deploy/gitops.log 2>&1') | crontab -

42.20 has direct internet + `gh auth git-credential` (logged in as
tobias-weiss-ai-xr). No proxy or manual credentials needed.

## Install (vhrz2392, root, repo at `/opt/sogo-test/sogo6`)

vhrz2392 is behind the HRZ proxy and has NO direct internet. Extra steps:

1. **Git proxy + credentials** (repo is private — needs a PAT):
   - `git config --global http.proxy http://137.248.1.2:3128`
   - `git config --global credential.helper store`
   - `echo 'https://x-access-token:<TOKEN>@github.com' > /root/.git-credentials`
   - `chmod 600 /root/.git-credentials`
   - Token: `gh auth token` on 42.20 (same GitHub account)

2. **Docker proxy** (`/etc/systemd/system/docker.service.d/*.conf`,
   `HTTP_PROXY=http://www-proxy3.uni-marburg.de:3128`) lets the daemon pull
   external images (redis, nginx, mariadb, openldap, stalwart) when their pin
   changes. BuildKit does **not** inherit it, so nothing is ever built here:
   the app images are Nix-built on the host (`deploy/nix/README.md`) and
   pinned in `.env`.

Cron (hand-installed line; ansible-hrz `roles/sogo6` installs an equivalent
entry from `sogo6_gitops_no_build: true` + `sogo6_compose_files`):

    */15 * * * * REPO_DIR=/opt/sogo-test/sogo6 COMPOSE_FILE=docker-compose.yaml:docker-compose-sogo6.vhrz2392.yaml:docker-compose-sogo6.nix.yaml /opt/sogo-test/gitops-update.sh >> /opt/sogo-test/sogo6-gitops.log 2>&1

- `/opt/sogo-test/gitops-update.sh` is `deploy/gitops-update-nobuild.sh`
  installed **outside the checkout** (which is root-owned and reset on every
  deploy): it sets `GITOPS_NO_BUILD=1` and execs the tracked script. Re-install
  after a fresh checkout with
  `install -m 755 -o root /opt/sogo-test/sogo6/deploy/gitops-update-nobuild.sh /opt/sogo-test/gitops-update.sh`.
- `docker-compose-sogo6.vhrz2392.yaml` lives on the host (untracked, loaded
  second): it pins port 9443, the external API URL, the server start command
  and the redis command. The same values are mirrored in ansible-hrz
  `host_vars/vhrz2392.hrz.uni-marburg.de.yml`, so a re-provision renders the
  live state.
- `docker-compose-sogo6.nix.yaml` (tracked, loaded last) switches the app
  services to the Nix images pinned in `.env` and fails loudly if a pin is
  missing.

## Manual run / status

    # 42.20
    REPO_DIR=$HOME/sogo6-test COMPOSE_FILE=docker-compose.yaml:docker-compose.traefik.yaml:docker-compose.override.yaml ./deploy/gitops-update.sh; echo $?
    # vhrz2392 (as root; sudo drops the Nix PATH but the script only needs docker + git)
    sudo -n env REPO_DIR=/opt/sogo-test/sogo6 COMPOSE_FILE=docker-compose.yaml:docker-compose-sogo6.vhrz2392.yaml:docker-compose-sogo6.nix.yaml /opt/sogo-test/gitops-update.sh; echo $?
    tail /opt/sogo-test/sogo6-gitops.log

Exit `0` = up-to-date or deployed, `1` = skipped (local edits) or failed. A
second run right after a deploy must be a no-op (`0`, nothing recreated).

## After a Stalwart image change

Stalwart keeps its whole config in the registry store, not in the mounted
TOML — a rebuilt or migrated store silently loses the LDAP auth objects,
the domain and `Imap.allowPlainTextAuth` (sogo6-server talks clear-text
IMAP inside the compose network). Run the bootstrap after any Stalwart
pin change, then prove the mail path:

```bash
STALWART_RECOVERY_ADMIN=admin:$STALWART_SECRET ./deploy/stalwart-post-upgrade.sh   # idempotent, re-runnable
SENDER_PASS=… RCPT_PASS=… python3 deploy/ci/mail-flow-gate.py   # SMTP auth -> IMAP INBOX
```

The recovery admin must be derived exactly like the compose file does
(`admin:${STALWART_SECRET:?…}` — STALWART_SECRET is required, generated into
secrets/sogo6.vault.env by manage-secrets.sh); any other value yields a
JMAP `401`. Failure modes A–D the script repairs are listed in its header.
