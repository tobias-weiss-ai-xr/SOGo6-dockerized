# Nix images (no container registry)

`Dockerfile`s start from base images pulled from a registry (`node:22-alpine`,
`python:3.x-slim`). Hosts without registry access cannot run them, so the three
app services are also built as **standalone Nix images** from this repository and
its submodules — same idea as the stalwart-rewrite image, same single nixpkgs pin
(`nixpkgs.nix`).

| Service      | Recipe          | Replaces                               | Packages                                   |
| ------------ | --------------- | -------------------------------------- | ------------------------------------------ |
| `sogo6-mcp`  | `sogo6-mcp.nix` | `deploy/sogo6-mcp/Dockerfile`          | `deploy/sogo6-mcp/` (in this repo)         |
| `sogo6-ui`   | `sogo6-ui.nix`  | `sogo6-ui/Dockerfile.prod`             | the `sogo6-ui` submodule                   |
| `sogo6-server` | — (planned)   | `sogo6-server/deploy/local/Dockerfile.local` | the `sogo6-server` submodule          |

Each image is built from a clean checkout of one source commit, tagged with that
commit (`<service>:<9-char pin>-nix`) and pinned in `.env`. The gitops deploy then
runs `docker compose up -d --no-build`: no build, no pull, no registry.

## Build and load (on the Docker host)

```bash
deploy/nix/build.sh sogo6-ui      # or sogo6-mcp
# nix-build -> ~/builds/nix-images/sogo6-ui/result, docker load
# loaded: sogo6-ui:af76ffb67-nix  id=…
```

`build.sh` builds the recipe with `nix-build`, loads the result into the local
Docker daemon and prints the tag. Options: `--tag <tag>`, `--no-load` (only the
tarball), `--cores N`. It needs Nix (2.24+, `nix-build`) and network access to
`cache.nixos.org` plus the npm registry / PyPI during the build; the host needs
nothing else. Run it from a writable checkout (not the root-owned gitops
checkout — a scratch copy is fine; `src` is copied into the Nix store, so
`node_modules`, `.next` and `.env*` are excluded automatically).

## Deploy

1. Pin the tag in `.env` (like `STALWART_IMAGE`):

   ```dotenv
   SOGO_UI_IMAGE=sogo6-ui:af76ffb67-nix
   SOGO_MCP_IMAGE=sogo6-mcp:79f84ef-nix
   ```

2. Add the override file **last** to `COMPOSE_FILE` so it replaces the
   Dockerfile builds and image tags:

   ```bash
   export COMPOSE_FILE=docker-compose.yaml:docker-compose-sogo6.nix.yaml   # + any host override before the nix file
   docker compose up -d --no-build sogo6-ui sogo6-mcp
   ```

   Without the pins `docker compose` refuses to start anything: the override
   uses `${SOGO_UI_IMAGE:?…}` on purpose, so a half-configured host fails
   loudly instead of pulling. `build: !reset null` and `pull_policy: never`
   make sure a missing image is an error, never a fallback to `--build`/pull.

3. That is the whole deploy. **Rollback** = put the previous tag (or the previous
   image line) back into `.env` and run the same `up -d --no-build` again.

The service definitions (`environment`, healthcheck, ports, limits) are untouched
— the images carry exactly the runtime the Dockerfiles had (`NODE_ENV=production`,
`/app`, uid 1001 for the UI; the MCP sidecar's `python server.py` on 9000).

## Updating an image

* New source commit → `deploy/nix/build.sh <service>` → new tag → pin it.
  Old tags stay in `docker images` until removed; remove the one you rolled
  away from (`docker rmi`) to keep the host tidy.
* **`sogo6-ui` only:** when `package-lock.json` changes, the build stops with
  `hash mismatch` for the npm cache. Put the reported `got:` hash into
  `npmDepsHash` in `sogo6-ui.nix` (or compute it up front, see the comment
  there) and build again. There is no need for any other change.
* **`sogo6-mcp`:** dependency changes in `deploy/sogo6-mcp/requirements.txt` are
  pinned in `sogo6-mcp.nix` (`fetchPypi` hashes); `nix-build` reports the new
  hash the same way.

## What the recipes do differently from a Dockerfile build

* **npm cache is a fixed-output derivation** (`fetchNpmDeps`, fetcher v2): the
  sandboxed build is offline, `npm ci` runs against the cache only. Fetcher v2
  is required — v1 caches tarballs but not packuments, and `npm ci` fails with
  `ENOTCACHED` for the first package it resolves.
* **No install scripts** (`npmInstallFlags = [ "--ignore-scripts" ]`): every
  package that has one ships its binary as an `optionalDependency`, which is
  what the offline build needs anyway.
* **Native addons are not patched.** `autoPatchelfHook` rewrites the prebuilt
  `sharp`/libvips binaries and the result segfaults while running libvips'
  initialisers (unrelocated `.init_array` → `call_init` jumps into zeroes). The
  addons only need glibc / libstdc++ / libgcc, which the image provides through
  `LD_LIBRARY_PATH`; the musl/darwin/win32 platform packages are dropped.
* **Healthcheck is proxy-proof.** Docker injects the daemon's `http_proxy` into
  containers; busybox `wget` would send the `127.0.0.1` probe through the proxy
  and get a 403. The image's healthcheck strips the proxy variables first, same
  as the compose healthcheck.
* `sogo6-ui` bakes no `NEXT_PUBLIC_*` and no `.env*` files, exactly like
  `Dockerfile.prod`: those would be inlined into the client bundle at build
  time. The backend URL stays a runtime setting (`/env`, API routes).

## Things that bit during development

* Docker healthcheck types are `CMD`, `CMD-SHELL`, `NONE` — a `CMD-SH` entry is
  ignored with only a daemon warning (`Unknown healthcheck type`), and the
  container then has no health state at all.
* `prefetch-npm-deps <lockfile>` prints the SRI hash; a second positional
  argument is an **output directory** and prints nothing (there is no
  `--output` flag).
* Never hash an interrupted npm cache by hand — the sandboxed `fetchNpmDeps`
  mismatch message is the authoritative value.
