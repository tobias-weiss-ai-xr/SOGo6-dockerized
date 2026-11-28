#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-only
# GitOps entry point for registry-less hosts (vhrz2392): the logic lives in
# deploy/gitops-update.sh, run from the checkout it deploys; this wrapper only
# switches pull/build off (GITOPS_NO_BUILD=1 — images are Nix-built on the host
# and pinned in .env, see deploy/nix/README.md). One script, one flag: the
# host carries no fork of the deploy logic that could drift.
#
# Install it OUTSIDE the checkout — the checkout is root-owned and hard-reset on
# every deploy — and point the cron at that path; REPO_DIR and COMPOSE_FILE come
# from the cron line exactly as for the tracked script:
#
#   install -m 755 -o root deploy/gitops-update-nobuild.sh /opt/sogo-test/gitops-update.sh
#   */15 * * * * REPO_DIR=/opt/sogo-test/sogo6 COMPOSE_FILE=docker-compose.yaml:<host>:docker-compose-sogo6.nix.yaml \
#               /opt/sogo-test/gitops-update.sh >> /opt/sogo-test/sogo6-gitops.log 2>&1
#
# Ansible-managed hosts set sogo6_gitops_no_build: true instead (the role puts
# the flag into its own cron line and calls the tracked script directly).
set -euo pipefail

[ -n "${REPO_DIR:-}" ] || { echo "REPO_DIR is not set — the wrapper does not guess the checkout" >&2; exit 1; }
[ -f "$REPO_DIR/deploy/gitops-update.sh" ] || { echo "missing $REPO_DIR/deploy/gitops-update.sh" >&2; exit 1; }
export GITOPS_NO_BUILD=1
exec bash "$REPO_DIR/deploy/gitops-update.sh" "$@"   # bash: the checkout's file mode is not ours to rely on
