#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-only
# Materialise the sources deploy/nix/build.sh needs from ANY checkout — also a
# root-owned, read-only gitops checkout — into a writable directory:
#
#   deploy/nix/stage.sh <dest>                      # from the checkout this script is in
#   SRC=/opt/sogo-test/sogo6 deploy/nix/stage.sh ~/builds/nix-images/stage
#
# <dest> gets the layout build.sh expects (deploy/nix, deploy/sogo6-mcp,
# sogo6-ui/, sogo6-server/ as `git archive` of the checked-out commits — i.e.
# exactly what is deployed, no uncommitted edits) plus .pins/<service>, so the
# build tags carry the pins of the deployed sources. Then build there, as the
# user that owns the Nix store (no sudo — it drops the Nix PATH):
#
#   cd ~/builds/nix-images/stage && HTTPS_PROXY=http://proxy:3128 deploy/nix/build.sh sogo6-ui
#
# The submodules must be checked out in SRC (gitops runs `submodule update`).
# safe.directory is set per git call: no sudo, no global git config needed.
set -euo pipefail

dest="${1:-}"
[ -n "$dest" ] || { sed -n '2,19p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
src="${SRC:-$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)}"

g() { git -c safe.directory='*' -C "$src" "$@"; }
g rev-parse -q --verify HEAD >/dev/null 2>&1 || { echo "not a git checkout: $src" >&2; exit 1; }

for sub in sogo6-ui sogo6-server; do
  [ -e "$src/$sub/.git" ] || { echo "$sub is not checked out in $src (git submodule update --init --recursive)" >&2; exit 1; }
done

if [ -e "$dest" ] && [ -n "$(ls -A "$dest")" ]; then
  echo "refusing to stage into non-empty $dest" >&2
  exit 1
fi
mkdir -p "$dest"

g archive --format=tar HEAD deploy/nix deploy/sogo6-mcp | tar -x -C "$dest"
mkdir "$dest/.pins"
echo "$(g rev-parse --short=9 HEAD)" > "$dest/.pins/sogo6-mcp"

for sub in sogo6-ui sogo6-server; do
  pin="$(git -c safe.directory='*' -C "$src/$sub" rev-parse --short=9 HEAD)"
  mkdir "$dest/$sub"
  git -c safe.directory='*' -C "$src/$sub" archive --format=tar HEAD | tar -x -C "$dest/$sub"
  echo "$pin" > "$dest/.pins/$sub"
done

echo "staged $(g rev-parse --short HEAD) -> $dest"
for f in "$dest"/.pins/*; do printf '  %-12s %s\n' "$(basename "$f")-nix" "$(cat "$f")"; done
