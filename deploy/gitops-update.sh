#!/usr/bin/env bash
# GitOps pull-deploy: if origin/$BRANCH moved ahead of HEAD, hard-reset to it and
# recreate changed containers. Runs from cron; safe to re-run manually.
# GITOPS_NO_BUILD=1 (registry-less hosts with Nix-built images, see
# deploy/nix/README.md): skip pull/build, `up --no-build` only.
# GITOPS_FORCE=1: reconcile even when the branch did not move (a changed .env
# pin or a config edit outside git is not a commit; the wrapper then just
# runs the same `up`). Note: the script updates itself via git during a deploy
# and bash keeps reading the old inode - a change to this script takes effect
# on the NEXT run.
# ponytail: no auto-rollback — on failed health the new containers stay up for
# inspection (git reflog has the old SHA); add auto-rollback if paged at 3am.
set -euo pipefail
exec 9>/tmp/sogo6-gitops.lock
flock -n 9 || exit 0
cd "${REPO_DIR:-$(dirname "$0")/..}"
BRANCH="${BRANCH:-main}"

if [ -z "${COMPOSE_FILE:-}" ] && [ ! -f docker-compose.yml ] && [ ! -f docker-compose.yaml ]; then
  echo "$(date -Is) ERROR: no compose file found in $PWD"
  exit 1
fi

# Services behind a profile (ldap, db, stalwart, ...) are invisible to a bare
# `up`: without the profile active compose neither reconciles nor recreates
# them, so their config changes never reach them. An explicit COMPOSE_PROFILES
# wins, then the value in .env, else the profiles are derived from the
# services of this project that actually run.
activate_profiles() {
  local explicit="${COMPOSE_PROFILES:-}"
  if [ -z "$explicit" ] && [ -f .env ]; then
    explicit=$( { grep -E '^COMPOSE_PROFILES=' .env || true; } | tail -1 | cut -d= -f2- | tr -d '"'"'"'')
  fi
  if [ -n "$explicit" ]; then
    export COMPOSE_PROFILES="$explicit"
    return
  fi
  local project running base detected="" p only s
  project="${COMPOSE_PROJECT_NAME:-$( { grep -E '^COMPOSE_PROJECT_NAME=' .env 2>/dev/null || true; } | tail -1 | cut -d= -f2- | tr -d '"'"'"'')}"
  project="${project:-$(basename "$PWD")}"
  running=$(docker ps --filter "label=com.docker.compose.project=$project" \
              --format '{{.Label "com.docker.compose.service"}}' | sort -u)
  base=$(docker compose config --services 2>/dev/null | sort)
  [ -n "$base" ] || return
  for p in $(docker compose config --profiles 2>/dev/null); do
    only=$(comm -13 <(printf '%s\n' "$base") <(docker compose --profile "$p" config --services 2>/dev/null | sort))
    for s in $only; do
      if printf '%s\n' "$running" | grep -qx "$s"; then
        detected="${detected:+$detected,}$p"
        break
      fi
    done
  done
  export COMPOSE_PROFILES="$detected"
}

git -c submodule.recurse=false fetch origin "$BRANCH" --quiet
before=$(git rev-parse --short HEAD)
after=$(git rev-parse --short FETCH_HEAD)
forced=0
if [ "$before" = "$after" ]; then
  if [ "${GITOPS_FORCE:-0}" != 1 ]; then
    exit 0
  fi
  forced=1
fi

# never clobber hand-edits: parent tracked files AND submodule content
# (checked only when a deploy would actually happen — no log noise otherwise)
if [ -n "$(git status --porcelain --untracked-files=no --ignore-submodules=all)" ]; then
  echo "$(date -Is) SKIP: local edits to tracked files in $PWD would be destroyed"
  exit 1
fi
for sub in $(git submodule status --recursive | awk '$1 !~ /^[-U]/ {print $2}'); do
  if [ -n "$(git -C "$sub" status --porcelain --untracked-files=no)" ]; then
    echo "$(date -Is) SKIP: submodule $sub has local edits — reconcile first"
    exit 1
  fi
done

if [ "$forced" = 1 ]; then
  echo "$(date -Is) forced reconcile at $after"
else
  echo "$(date -Is) deploying $before -> $after ($(git log -1 --format=%s FETCH_HEAD))"
fi
git reset --hard "$after"
git submodule update --init --recursive

activate_profiles
echo "$(date -Is) profiles: ${COMPOSE_PROFILES:-<none>}"

# nginx.conf is a single-file bind mount: git replaces the inode, so the
# running container keeps the old file and `up` does not notice the change.
# Recreate nginx whenever its config or certs changed between the two commits.
if ! git diff --quiet "$before" "$after" -- sogo6/nginx/; then
  echo "$(date -Is) nginx config changed -> recreating sogo6-nginx"
  docker compose up -d --no-build --no-deps --force-recreate --wait --wait-timeout 120 sogo6-nginx
fi
if [ "${GITOPS_NO_BUILD:-0}" = 1 ]; then
  # Registry-less hosts (vhrz2392): every image is built on the host
  # (deploy/nix/build.sh, tags pinned in .env) or already in the local cache,
  # and BuildKit cannot reach a registry through the proxy. Never pull, never
  # build: a missing image is an explicit error, not a pull attempt.
  docker compose up -d --no-build --wait --wait-timeout 300
else
  # Pull external images (e.g. ghcr stalwart-rewrite) so image-based services
  # update too; build-based services are skipped, failures are logged and non-fatal.
  docker compose pull --ignore-buildable || echo "WARN: image pull failed, using local images"

  # Pre-pull base images for BuildKit (docker compose build --build uses buildx
  # which does NOT inherit the docker daemon's proxy; on hosts behind a proxy
  # it times out reaching auth.docker.io). The daemon CAN pull (systemd
  # HTTP_PROXY), so we pre-pull here — fast no-op if already cached.
  # ponytail: grep FROM from Dockerfiles instead of a hardcoded list — stays
  # correct when base images change.
  grep -rh '^FROM ' sogo6-server/deploy/local/Dockerfile.local \
    sogo6-ui/Dockerfile.prod sogo6/ldap/Dockerfile 2>/dev/null \
    | awk '{print $2}' | sed 's/ AS .*//' | sort -u \
    | while read -r img; do docker pull "$img" 2>/dev/null || true; done

  docker compose up -d --build --wait --wait-timeout 300
fi
echo "$(date -Is) OK: $(docker compose ps --format '{{.Name}}={{.Health}}' | tr '\n' ' ')"
