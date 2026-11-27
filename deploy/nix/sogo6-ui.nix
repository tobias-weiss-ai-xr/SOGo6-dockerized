# SPDX-License-Identifier: AGPL-3.0-only
# Nix image recipe for the `sogo6-ui` service (submodule sogo6-ui). Replaces
# sogo6-ui/Dockerfile.prod (node:22-alpine builder + runner) with an image built
# from nixpkgs and the npm registry — no base image, no container registry.
#
# Same steps as Dockerfile.prod: `npm ci`, compile-messages, `next build`
# (package.json `build` = prebuild + NODE_ENV=production next build), then the
# standalone tree (.next/standalone + .next/static + public + compiled-messages
# + package.json) becomes /app. Nothing that Next would inline at build time is
# set (NEXT_PUBLIC_*), exactly as in the Dockerfile build: the server-side
# catch-all route and /env read the backend URL from the environment at runtime.
#
# Native addons (@next/swc, @swc/core, sharp, ...) arrive as glibc
# optionalDependencies and stay unmodified; the image exposes the nixpkgs
# glibc/libstdc++/libgcc to them via LD_LIBRARY_PATH (no patchelf: it breaks
# libvips' initialisers).
#
# Build + load from the repo root:  deploy/nix/build.sh sogo6-ui
# Plain eval (no docker load):      nix-build deploy/nix/sogo6-ui.nix
{
  pkgs ? import ./nixpkgs.nix { },
  # submodule checkout as a Nix PATH value (copied into the store, filtered).
  src ? ../../sogo6-ui,
  name ? "sogo6-ui",
  tag ? "nix",
  # NAR hash of the npm cache generated from sogo6-ui/package-lock.json
  # (registry.npmjs.org; fetcher v2 also caches the packuments `npm ci`
  # asks for). Print the hash for the current lock from the repo root:
  #   NPM_FETCHER_VERSION=2 nix shell --impure --expr 'import ./nixpkgs.nix {}' \
  #     prefetch-npm-deps -c prefetch-npm-deps sogo6-ui/package-lock.json
  # When the lock changes, nix-build reports the new hash (hash mismatch).
  npmDepsHash ? "sha256-p3oZkbvU7EqsmFJPcqEP21coyf5txQ6Ffk5yqq5GvXg=",
  # Development shortcut: a cache directory written by
  # `prefetch-npm-deps <lockfile> <outdir>` to use directly.
  npmDeps ? null,
}:

let
  lib = pkgs.lib;
  nodejs = pkgs.nodejs_22;

  # Only what the build reads: no node_modules / .next from a developer
  # checkout and no .env* files (Next inlines them at build time).
  source = lib.cleanSourceWith {
    src = src;
    filter =
      path: type:
      let n = baseNameOf path; in
      n != "node_modules" && n != ".next" && n != ".git" && n != "coverage" && !(lib.hasPrefix ".env" n);
  };

  ui = pkgs.buildNpmPackage {
    pname = "sogo6-ui";
    version = tag;
    src = source;
    inherit nodejs;
    # v2 = cache packuments as well as tarballs (npm ci asks for both).
    npmDepsFetcherVersion = 2;
    npmDeps = if npmDeps != null then npmDeps else pkgs.fetchNpmDeps {
      src = source;
      hash = npmDepsHash;
      fetcherVersion = 2;
    };
    # Every package with an install script (@swc/core, @parcel/watcher,
    # unrs-resolver) ships its binary as an optionalDependency instead; the
    # build sandbox is offline, so no script may try to download anything.
    npmInstallFlags = [ "--ignore-scripts" ];
    npmBuild = "npm run build";
    env.NEXT_TELEMETRY_DISABLED = "1";
    # The native addons are left byte-for-byte intact: patchelf (autoPatchelfHook)
    # rewrites .dynamic and libvips then segfaults in call_init (unrelocated
    # .init_array). They only need glibc/libstdc++/libgcc, which the image
    # supplies through LD_LIBRARY_PATH (see config.Env below).
    installPhase = ''
      runHook preInstall
      mkdir -p $out/app
      # Same layout as Dockerfile.prod's runner stage.
      cp -r .next/standalone/. $out/app/
      cp -r .next/static $out/app/.next/static
      cp -r public $out/app/public
      mkdir -p $out/app/src/lib/i18n
      cp -r src/lib/i18n/compiled-messages $out/app/src/lib/i18n/compiled-messages
      cp package.json $out/app/package.json
      # Next's file tracing keeps sharp's packages for every platform; only
      # the glibc ones are loadable here — drop the rest.
      find $out/app/node_modules -maxdepth 2 -type d \
        \( -name "*musl*" -o -name "*darwin*" -o -name "*win32*" \) -prune -exec rm -rf {} +
      runHook postInstall
    '';
  };
in
pkgs.dockerTools.buildLayeredImage {
  inherit name tag;

  contents = [
    ui
    nodejs
    pkgs.busybox # wget for the healthcheck, sh for ad-hoc debugging
  ];

  config = {
    WorkingDir = "/app";
    Env = [
      "PATH=/bin"
      "NODE_ENV=production"
      "NEXT_TELEMETRY_DISABLED=1"
      "HOSTNAME=0.0.0.0"
      "PORT=3000"
      "LD_LIBRARY_PATH=${lib.makeLibraryPath [
        pkgs.glibc
        pkgs.libgcc
        pkgs.stdenv.cc.cc.lib
      ]}"
    ];
    User = "1001:1001"; # `sogo` in Dockerfile.prod
    ExposedPorts = {
      "3000/tcp" = { };
    };
    # Same as the compose healthcheck: the daemon injects http_proxy into
    # containers, which busybox wget would otherwise honour for 127.0.0.1.
    Healthcheck = {
      Test = [
        "CMD-SHELL"
        "-c"
        "env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY wget -q --spider http://127.0.0.1:3000/env"
      ];
      Interval = 30 * 1000 * 1000 * 1000;
      Timeout = 10 * 1000 * 1000 * 1000;
      StartPeriod = 30 * 1000 * 1000 * 1000;
      Retries = 3;
    };
    Cmd = [ "/bin/node" "server.js" ];
    Labels = {
      "org.opencontainers.image.title" = name;
      "org.opencontainers.image.revision" = tag;
    };
  };
}
