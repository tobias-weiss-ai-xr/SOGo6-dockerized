# SPDX-License-Identifier: AGPL-3.0-only
# Nix image recipe for the AGPL-clean stalwart-rewrite fork, as consumed by the
# `sogo6-stalwart` service of this stack.
#
# This is NOT the openEduSuite image (openedusuite-stalwart-rewrite, k8s + fsGroup):
# it is the docker-compose variant. Differences, all forced by plain Docker:
#   * Entrypoint is a tiny root wrapper that chowns the data dir and then execs
#     the server, which drops privileges itself via RUN_AS_USER/RUN_AS_GROUP.
#     buildLayeredImage can only emit root-owned files, and Docker initialises a
#     fresh named volume from the image -> a non-root image (uid 2000) could not
#     write /var/lib/stalwart on first start. The server listens as uid 2000.
#   * VOLUMEs are not declared; compose mounts the store pointer + data volume.
#
# Build (needs a checkout of the PRIVATE fork, so the source is passed as a path):
#
#   git -C ~/git/stalwart-rewrite archive --format=tar.gz -o /tmp/srw.tar.gz <rev>
#   mkdir -p src && tar -xzf /tmp/srw.tar.gz -C src
#   cp deploy/stalwart-rewrite/image.nix . && nix-build image.nix --cores 12  # -> ./result
#   (src must be a Nix PATH value (default ./src) so it is copied into the store;
#   --argstr would hand the builder a plain string and the nixbld user cannot
#   read a home directory.)
#   docker load < result                                            # stalwart-rewrite:<tag>
#
# Cold build measured on vhrz2392 (12 jobs): ~20 min, peak ~8.5 GiB RSS for the
# largest rustc. Without the next-solver RUSTFLAGS below the build never ends.
{
  # Path to an extracted fork tree (no .git). Pinned rev: fork main 297f97659
  # (branch rebase-v1.2.1 fast-forwarded to main) = fork merged with upstream
  # tag v1.2.1 (incl. the Cargo.lock fix).
  src ? ./src,
  version ? "1.2.1",
  tag ? "${version}-nix",
  name ? "stalwart-rewrite",
  # Same feature set as the retired classic fork image / openedusuite recipe:
  # default features off, sqlite + postgres + rocks + redis.
  buildFeatures ? [ "sqlite" "postgres" "rocks" "redis" ],
  buildJobs ? 12,
  # FOD hash of the vendored crate dir (depends on Cargo.lock only).
  cargoHash ? "sha256-9I+/GV/JTP58X+4TI4T6eTgP1eGO41UQAOhm5yATVWo=",
}:

let
  lib = pkgs.lib;

  # nixpkgs pin with rustc 1.99.1 (the fork's dep tree needs rustc >= 1.98).
  # Same pin as openEduSuite-nix `nixpkgs-rust`.
  pkgs = import (
    builtins.fetchTarball {
      url = "https://github.com/NixOS/nixpkgs/archive/65a6e6868f1f57783a99c3026feb8691b792bf2c.tar.gz";
      sha256 = "sha256-f/NtY81YzCsBb0B0SoLTNQcouqmYg2Mmo5TQ501Wtow=";
    }
  ) {
    system = "x86_64-linux";
    config.allowUnfree = true;
  };

  stalwart = pkgs.rustPlatform.buildRustPackage {
    pname = "stalwart";
    inherit version src cargoHash;

    defaultBuildFeatures = false;
    inherit buildFeatures;
    cargoBuildFlags = [ "-p" "stalwart" ];

    # ⚠️ REQUIRED: the fork's `common` crate makes rustc's old trait solver diverge
    # in mir_borrowck (async-fn RPIT obligations vs the fork's store crate) — the
    # compile spins at 100% CPU forever (root-caused via gdb, see fork memory).
    # Only the next solver terminates. It is a nightly-only flag, hence the
    # bootstrap escape hatch. The matching #![recursion_limit] attributes live
    # in the fork's crate roots (next solver reports false E0275 otherwise).
    RUSTFLAGS = [ "-Znext-solver=globally" ];

    buildInputs = with pkgs; [
      bzip2
      openssl
      jemalloc
      sqlite
      zstd
      aws-lc
    ];
    nativeBuildInputs = with pkgs; [
      pkg-config
      cmake
      nasm # aws-lc-sys x86_64 assembly
      perl
      clang_19 # rocksdb/bindgen build scripts
      protobuf
    ];

    env = {
      RUSTC_BOOTSTRAP = "1"; # enables -Z flags (RUSTFLAGS) on stable rustc
      # librocksdb-sys uses bindgen -> libclang.so (libclang output of llvmPackages_19).
      LIBCLANG_PATH = "${pkgs.llvmPackages_19.libclang.lib}/lib";
      # cargo-setup-hook leaves JEMALLOC_OVERRIDE pointing at an unresolved
      # sentinel when nixpkgs is imported raw; pin it to the real library.
      JEMALLOC_OVERRIDE = "${pkgs.jemalloc}/lib/libjemalloc.so";
      # Upstream ships lto=true + codegen-units=1 for release. Skip the whole-program
      # link (long, memory hungry, no gain for a network-bound server) and do NOT
      # serialize codegen into a single unit: the fork's crate graph is a serial
      # chain (registry -> common -> jmap -> http/imap/smtp -> main), so with
      # codegen-units=1 only one core works for well over an hour.
      CARGO_PROFILE_RELEASE_LTO = "false";
      CARGO_PROFILE_RELEASE_CODEGEN_UNITS = toString buildJobs;
      CARGO_BUILD_JOBS = toString buildJobs;
    };
    NIX_BUILD_CORES = toString buildJobs;

    doCheck = false;

    meta = {
      description = "Stalwart Mail and Collaboration Server (AGPL-clean stalwart-rewrite fork, v${version})";
      license = lib.licenses.agpl3Only;
      mainProgram = "stalwart";
    };
  };

  # Root entrypoint: fix ownership of the (possibly freshly created) data dir,
  # then exec the server, which binds its ports and drops to uid/gid 2000 itself.
  entrypoint = pkgs.writeScriptBin "stalwart-entrypoint" ''
    #!/bin/sh
    set -eu
    if [ "$(id -u)" = "0" ]; then
      mkdir -p /var/lib/stalwart /etc/stalwart
      chown 2000:2000 /var/lib/stalwart /etc/stalwart 2>/dev/null || true
      # The server unpacks web application bundles (Stalwart Web Interface) into
      # std::env::temp_dir() = /tmp; the Nix image ships /tmp as root 0755.
      mkdir -p /tmp && chmod 1777 /tmp
      RUN_AS_USER="''${RUN_AS_USER:-2000}"
      RUN_AS_GROUP="''${RUN_AS_GROUP:-2000}"
      export RUN_AS_USER RUN_AS_GROUP
    fi
    exec stalwart "$@"
  '';

  runtime = pkgs.symlinkJoin {
    name = "stalwart-runtime";
    paths = with pkgs; [
      stalwart
      entrypoint
      curl # healthcheck
      bash # compose healthcheck (bash /dev/tcp probe)
      coreutils # entrypoint (id/mkdir/chown) + in-container debugging
      cacert
    ];
  };

  # Stalwart Web Interface (admin/account UI, JMAP registry browser) baked into
  # the image. Without it the server fetches the bundle from GitHub on every
  # start and logs ERRORs on hosts without direct internet access.
  # deploy/stalwart-post-upgrade.sh points the Application object's resourceUrl
  # at file:///opt/stalwart/webui.zip when this file is present.
  webui = pkgs.fetchurl {
    url = "https://github.com/stalwartlabs/webui/releases/download/v2/webui.zip";
    # "v2" is a rolling release: a new upstream build fails the hash on purpose,
    # so bump it consciously (sha256 of the release asset).
    hash = "sha256-LGUPnBVb23tAh8ClXdlPSiEdwLFg9JYRy1rYA4PRsbc=";
  };
  webuiBundle = pkgs.runCommand "stalwart-webui" { } ''
    mkdir -p $out/opt/stalwart
    ln -s ${webui} $out/opt/stalwart/webui.zip
  '';
in
pkgs.dockerTools.buildLayeredImage {
  inherit name tag;

  contents = [
    runtime
    webuiBundle
    pkgs.dockerTools.fakeNss
  ];

  config = {
    WorkingDir = "/var/lib/stalwart";
    Env = [
      "PATH=${runtime}/bin"
      "SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
      "STALWART_HEALTHCHECK_URL=http://127.0.0.1:8080/healthz/live"
    ];
    Entrypoint = [ "${entrypoint}/bin/stalwart-entrypoint" ];
    Cmd = [ "--config" "/etc/stalwart/config.json" ];
    ExposedPorts = {
      "25/tcp" = { };
      "110/tcp" = { };
      "143/tcp" = { };
      "443/tcp" = { };
      "465/tcp" = { };
      "587/tcp" = { };
      "8080/tcp" = { };
      "993/tcp" = { };
      "995/tcp" = { };
      "4190/tcp" = { };
    };
  };
}
