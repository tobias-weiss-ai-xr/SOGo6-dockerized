#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-only
# Build one of the Nix image recipes in this directory and load it into the local
# Docker daemon. Never pulls a base image and never talks to a registry: the only
# network use is nixpkgs / fixed-output fetches (and the binary cache).
#
#   deploy/nix/build.sh <sogo6-mcp|sogo6-ui|sogo6-server> [--tag <tag>] [--no-load] [--cores N]
#
# Tag defaults to "<source-pin>-nix", where <source-pin> is the short commit of
# whatever the recipe packages: the submodule for sogo6-ui / sogo6-server, this
# repo for sogo6-mcp. A staged tree (stage.sh) carries it in .pins/<service>
# because it has no .git. Print it at the end; pin it in .env (SOGO_MCP_IMAGE ...)
# like STALWART_IMAGE, then recreate the service.
#
# Output links go to $NIX_IMAGE_OUT (default ~/builds/nix-images/<name>) so this
# also works from a root-owned gitops checkout — or from a staged tree, see
# stage.sh.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"

service="${1:-}"
[ -n "$service" ] && shift || { sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
recipe="$here/$service.nix"
[ -f "$recipe" ] || { echo "unknown service '$service' (no $recipe)" >&2; exit 2; }

tag=""
load=1
cores="$(nproc 2>/dev/null || echo 4)"
while [ $# -gt 0 ]; do
  case "$1" in
    --tag) tag="$2"; shift 2 ;;
    --no-load) load=0; shift ;;
    --cores) cores="$2"; shift 2 ;;
    *) echo "unknown option $1" >&2; exit 2 ;;
  esac
done

case "$service" in
  sogo6-ui | sogo6-server) src_dir="$root/$service" ;;
  *) src_dir="$root" ;;
esac
pin="$(cat "$root/.pins/$service" 2>/dev/null || git -C "$src_dir" rev-parse --short=9 HEAD 2>/dev/null || echo local)"
tag="${tag:-$pin-nix}"

out="${NIX_IMAGE_OUT:-$HOME/builds/nix-images}/$service"
mkdir -p "$out"
echo "nix-build $service -> $out/result (tag $tag, $cores cores)"
nix-build "$recipe" --cores "$cores" --argstr tag "$tag" --out-link "$out/result"

image="$service:$tag"
if [ "$load" = 1 ]; then
  docker load < "$out/result"
  echo "loaded: $image  id=$(docker image inspect -f '{{.Id}}' "$image" | cut -c8-19)"
else
  echo "built (not loaded): $image  <- $out/result"
fi
