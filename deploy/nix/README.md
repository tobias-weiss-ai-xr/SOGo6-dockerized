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
| `sogo6-server` | `sogo6-server.nix` + `sogo6-server.requirements.txt` | `sogo6-server/deploy/local/Dockerfile.local` | the `sogo6-server` submodule + PyPI |

Each image is built from a clean checkout of one source commit, tagged with that
commit (`<service>:<9-char pin>-nix`) and pinned in `.env`. The gitops deploy then
runs `docker compose up -d --no-build`: no build, no pull, no registry.

## Build and load (on the Docker host)

```bash
deploy/nix/build.sh sogo6-ui      # or sogo6-mcp / sogo6-server
# nix-build -> ~/builds/nix-images/sogo6-ui/result, docker load
# loaded: sogo6-ui:af76ffb67-nix  id=…
```

`build.sh` builds the recipe with `nix-build`, loads the result into the local
Docker daemon and prints the tag. Options: `--tag <tag>`, `--no-load` (only the
tarball), `--cores N`. It needs Nix (2.24+, `nix-build`) and network access to
`cache.nixos.org` plus the npm registry / PyPI during the build; the host needs
nothing else. Run it from a writable checkout (not the root-owned gitops
checkout — a scratch copy is fine; `src` is copied into the Nix store, so
`node_modules`, `.next`, `.venv` and `.env*` are excluded automatically). Behind
a proxy, export `HTTPS_PROXY`/`HTTP_PROXY`: the server recipe passes them to the
wheelhouse download explicitly (fixed-output builds do not inherit them).

**From a root-owned gitops checkout** (the normal case on a deploy host): stage
the sources into a directory you own and build there — `git archive` of the
checked-out commits, no `.git`, no sudo (`sudo` drops the Nix PATH anyway):

```bash
/opt/sogo-test/sogo6/deploy/nix/stage.sh ~/builds/nix-images/stage
#   sogo6-mcp-nix 3a62c9fd6   sogo6-server-nix 40ef12402   sogo6-ui-nix af76ffb67
cd ~/builds/nix-images/stage && HTTPS_PROXY=http://137.248.1.2:3128 deploy/nix/build.sh sogo6-ui
```

The staged tree carries `.pins/<service>`, so `build.sh` tags the image with the
pin of exactly what the checkout has — the same tag it would compute from a
writable checkout with `git`. Dest must be empty (nothing is overwritten).
`SRC=<other checkout>` stages from somewhere else; the submodules must be
checked out there (gitops runs `submodule update`).

## Deploy

1. Pin the tags in `.env` (like `STALWART_IMAGE`):

   ```dotenv
   SOGO_UI_IMAGE=sogo6-ui:af76ffb67-nix
   SOGO_MCP_IMAGE=sogo6-mcp:79f84ef-nix
   SOGO_SERVER_IMAGE=sogo6-server:40ef124ab-nix
   ```

2. Add the override file **last** to `COMPOSE_FILE` so it replaces the
   Dockerfile builds and image tags:

   ```bash
   export COMPOSE_FILE=docker-compose.yaml:docker-compose-sogo6.nix.yaml   # + any host override before the nix file
   docker compose up -d --no-build sogo6-ui sogo6-mcp sogo6-server
   ```

   Without the pins `docker compose` refuses to start anything: the override
   uses `${SOGO_UI_IMAGE:?…}` on purpose, so a half-configured host fails
   loudly instead of pulling. `build: !reset null` and `pull_policy: never`
   make sure a missing image is an error, never a fallback to `--build`/pull.
   `!reset` / `!override` need **Docker Compose ≥ 2.24.4** (vhrz2392 runs 2.26.1).

3. Gitops hosts set `GITOPS_NO_BUILD=1` (`deploy/gitops-update-nobuild.sh`,
   see `deploy/README.md`), so the cron only ever runs the `up -d --no-build`
   above. Cutover order for a new image: build + `docker load` → pin the tag in
   `.env` → push → one gitops run. **Rollback** = put the previous tag back into
   `.env` and run the same `up -d --no-build` again (keep the previous tag in
   `docker images` for that; tagging it `<pin>-nix-prev` before the cutover makes
   the rollback target obvious).

The service definitions (`environment`, healthcheck, ports, limits) are untouched
— the images carry exactly the runtime the Dockerfiles had (`NODE_ENV=production`,
`/app`, uid 1001 for the UI; the MCP sidecar's `python server.py` on 9000). The
one exception is `sogo6-server`: its code is baked into the image, so the
override drops the `./sogo6-server:/app` bind mount (`volumes: !override`, the
config and log mounts stay) and the image's CMD is the production start — the
Dockerfile's CMD is the debugpy/Flask-debug development server that a host
override otherwise has to replace.

## Updating an image

* New source commit → `deploy/nix/build.sh <service>` → new tag → pin it.
  Old tags stay in `docker images` until removed; remove the one you rolled
  away from (`docker rmi`) to keep the host tidy.
* The tag names the **source** commit, not the image: a rebuild of unchanged
  sources (or of sources that do not reach the image, e.g. tests or docs) is
  bit-identical — same image id under the new tag. Compare `docker image
  inspect -f '{{.Id}}'` before and after; if they match, keep the existing pin,
  nothing would change but a restart.
* **`sogo6-ui` only:** when `package-lock.json` changes, the build stops with
  `hash mismatch` for the npm cache. Put the reported `got:` hash into
  `npmDepsHash` in `sogo6-ui.nix` (or compute it up front, see the comment
  there) and build again. There is no need for any other change.
* **`sogo6-mcp`:** dependency changes in `deploy/sogo6-mcp/requirements.txt` are
  pinned in `sogo6-mcp.nix` (`fetchPypi` hashes); `nix-build` reports the new
  hash the same way.
* **`sogo6-server`:** dependencies are pinned in `sogo6-server.requirements.txt`
  (the `pip freeze` of the verified deployment). A changed line is a `hash
  mismatch` for the wheelhouse; put the reported `got:` hash into
  `wheelhouseHash` in `sogo6-server.nix`. To pick up new dependency versions,
  build the Dockerfile image first, verify it, `pip freeze` it (minus debugpy,
  watchdog, Flask-DebugToolbar) into the lock, then rebuild — see the lock's
  header.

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
* **`sogo6-server` pins what the Dockerfile leaves floating.** `Dockerfile.local`
  runs an unpinned `pip install flask flask-smorest …`, so each build resolves
  a different set (`Authlib 1.9.5 → 1.9.10` between two builds on one day). The
  Nix image installs exactly `sogo6-server.requirements.txt` into a venv, from
  wheels fetched by `pip download` in a fixed-output derivation.
* **python-ldap comes from nixpkgs.** It publishes no wheels on PyPI (the
  Dockerfile compiles it with `gcc libldap2-dev libsasl2-dev`); the nixpkgs
  build (same version, against nixpkgs' OpenLDAP and cyrus-sasl) is copied into
  the venv instead of a wheel.
* **No development tools in the server image:** debugpy, watchdog and
  Flask-DebugToolbar are out; `openssl` (S/MIME calls `openssl smime`), `curl`
  and a CA bundle at `/etc/ssl/certs/ca-certificates.crt` (nixpkgs' OpenSSL
  default path and the value of `SOGO_SMIME_TRUST_BUNDLE`) are in.
* The server image runs as root and writes nothing under `/app` (checked), so
  baking the code in is safe; a new commit is simply a new tag.

## Things that bit during development

* Healthchecks in compose are two-element lists: `["CMD-SHELL", "<cmd>"]`.
  The type must be exactly `CMD-SHELL` (or `CMD`) — a typo like `CMD-SH` is
  ignored with only a daemon warning and the container has no health state at all.
* `docker inspect` prints a **list** (take `[0]` in JSON tooling), and resource
  limits are top-level `HostConfig` keys (`NanoCpus`, `Memory`), not a
  `Resources` sub-object. `yaml.safe_load` throws on the `!reset`/`!override`
  tags — inspect models with `docker compose config --format json`, not PyYAML.

* Docker healthcheck types are `CMD`, `CMD-SHELL`, `NONE` — a `CMD-SH` entry is
  ignored with only a daemon warning (`Unknown healthcheck type`), and the
  container then has no health state at all.
* `prefetch-npm-deps <lockfile>` prints the SRI hash; a second positional
  argument is an **output directory** and prints nothing (there is no
  `--output` flag).
* Never hash an interrupted npm cache by hand — the sandboxed `fetchNpmDeps`
  mismatch message is the authoritative value.
* pip's `--abi` takes **one** value (the last one wins, silently) while
  `--platform` takes several; and pip never expands a PEP 600 platform tag
  (`manylinux_2_44_x86_64`) downwards. Every platform the image can run is
  listed explicitly, and each package is downloaded on its own: `--abi cp314`
  first, `--abi abi3` as fallback (`bcrypt` ships abi3 wheels only).
* `pip --python <venv>/bin/python install …`: install-command options must
  come **after** `install`; before it pip parses general options only and
  rejects `--progress-bar`.
* `nix-instantiate --eval --strict <recipe>` on a derivation that pulls in the
  Python package set blows the stack (strict forcing walks `passthru` cycles).
  Evaluate lazily, or just build.
