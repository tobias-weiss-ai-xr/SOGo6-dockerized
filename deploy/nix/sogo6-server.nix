# SPDX-License-Identifier: AGPL-3.0-only
# Nix image recipe for the `sogo6-server` service (submodule sogo6-server).
# Replaces sogo6-server/deploy/local/Dockerfile.local (python:3.14-slim plus an
# UNPINNED `pip install flask flask-smorest ...` that resolves a different
# dependency set on every build) with an image built from nixpkgs and PyPI —
# no base image, no container registry — and pins the dependencies to the set
# that is verified in production (sogo6-server.requirements.txt).
#
# Differences to the Dockerfile, all deliberate:
#   * The source is baked in (/app = the submodule at its pinned commit) instead
#     of being bind-mounted from the checkout: a new commit is a new image tag
#     and therefore a new deploy, like the ui and mcp images.
#   * The CMD is the production start (python app/run.py ... --no-debug). The
#     Dockerfile's CMD is the debugpy + Flask-debug development server that the
#     compose override had to replace on every start.
#   * No debugpy / watchdog / Flask-DebugToolbar (development tools).
#   * Ships what the code calls at runtime: openssl (`openssl smime`, see
#     app/service/smime/SMimeCrypto.py), curl (healthcheck), a CA bundle at
#     /etc/ssl/certs/ca-certificates.crt (the default verify path of nixpkgs'
#     OpenSSL and the value of SOGO_SMIME_TRUST_BUNDLE) and a writable /tmp.
#
# The wheels are fetched from PyPI with `pip download` in a fixed-output
# derivation (platform manylinux / cp314) and installed unmodified into a venv.
# Nothing is patched: the manylinux binaries only need glibc / libstdc++ /
# libgcc, which the image supplies through LD_LIBRARY_PATH (see config.Env).
# The one package without wheels on PyPI, python-ldap (the Dockerfile compiles
# it), comes from nixpkgs, built against nixpkgs' OpenLDAP.
#
# Build + load from the repo root:  deploy/nix/build.sh sogo6-server
# Plain eval (no docker load):      nix-build deploy/nix/sogo6-server.nix
{
  pkgs ? import ./nixpkgs.nix { },
  # submodule checkout as a Nix PATH value (copied into the store, filtered)
  src ? ../../sogo6-server,
  name ? "sogo6-server",
  tag ? "nix",
  # Exact dependency set, see the header of that file for how it is regenerated
  requirements ? ./sogo6-server.requirements.txt,
  # NAR hash of the wheelhouse. When requirements change, nix-build reports the
  # hash of the new download in its hash-mismatch message; put it here.
  wheelhouseHash ? "sha256-cBJrm6umJRNrJip2B57JTUgl8iIPRxBH6vEbLDt7Sus=",
}:

let
  lib = pkgs.lib;
  python = pkgs.python314.withPackages (ps: [ ps.pip ]);

  # Everything the Dockerfile copies (COPY ./ ./) minus VCS, local virtualenvs
  # and caches; nothing is mounted over /app in this image.
  source = lib.cleanSourceWith {
    src = src;
    filter =
      path: type:
      let n = baseNameOf path; in
      n != ".git"
      && n != "node_modules"
      && n != ".venv"
      && n != "__pycache__"
      && n != ".pytest_cache"
      && n != ".hypothesis"
      && !(lib.hasPrefix ".env" n);
  };

  pipFlags = [
    "--disable-pip-version-check"
    "--no-cache-dir"
    "--no-input"
    "--progress-bar"
    "off"
  ];

  lockLines = lib.filter (l: l != "" && !(lib.hasPrefix "#" l)) (
    lib.splitString "\n" (builtins.readFile requirements)
  );
  # python-ldap has no wheels on PyPI: it is installed from nixpkgs below.
  pipText = lib.concatStringsSep "\n" (lib.filter (l: !(lib.hasPrefix "python-ldap==" l)) lockLines) + "\n";
  pipRequirements = pkgs.writeText "sogo6-server-pip-requirements.txt" pipText;

  pythonLdap = pkgs.python314Packages.python-ldap;

  # pip takes one --abi but several --platform values, and never expands a
  # PEP 600 tag downwards, so every manylinux tag the image's glibc (2.44)
  # can run is listed explicitly.
  platformFlags = lib.concatMapStringsSep " " (p: "--platform ${p}") [
    "manylinux2014_x86_64"
    "manylinux_2_28_x86_64"
    "manylinux_2_34_x86_64"
    "manylinux_2_44_x86_64"
  ];

  # The locked set as manylinux wheels for the image's platform, independent of
  # what the build host runs. --no-deps: the lock is complete. The hash covers
  # the whole directory, so a changed file on PyPI is a hash mismatch.
  # The wheelhouse does not depend on the image tag: key its store path on the
  # lock file instead, so a new tag re-uses the downloaded wheels (a tag in the
  # name made every release re-fetch ~71 wheels from PyPI).
  wheelhouse = pkgs.stdenv.mkDerivation {
    pname = "sogo6-server-wheelhouse";
    version = builtins.substring 0 12 (builtins.hashString "sha256" pipText);
    nativeBuildInputs = [ python ];
    # Fixed-output builds do not inherit the caller's environment everywhere;
    # pass the proxy through explicitly (it does not influence the hash).
    HTTPS_PROXY = builtins.getEnv "HTTPS_PROXY";
    HTTP_PROXY = builtins.getEnv "HTTP_PROXY";
    NO_PROXY = builtins.getEnv "NO_PROXY";
    outputHashAlgo = "sha256";
    outputHashMode = "recursive";
    outputHash = wheelhouseHash;
    buildCommand = ''
      export HOME=$(mktemp -d)
      # pip's --abi takes one value, so each package is fetched on its own:
      # a cp314 wheel (plus pure Python), else an abi3 wheel (bcrypt, ...).
      download() { # $1 = abi, $2 = requirement
        python -m pip download ${lib.concatStringsSep " " pipFlags} \
          --no-deps --only-binary=:all: \
          ${platformFlags} \
          --python-version 3.14 --implementation cp \
          --abi "$1" --dest "$out" "$2"
      }
      while IFS= read -r req; do
        download cp314 "$req" || download abi3 "$req" || {
          echo "no cp314/abi3 wheel on PyPI for: $req" >&2
          exit 1
        }
      done < ${pipRequirements}
    '';
  };

  # The runtime tree: /app = source, /venv = a venv over the nixpkgs
  # interpreter holding exactly the locked packages (pip itself is not in it).
  server = pkgs.stdenv.mkDerivation {
    pname = "sogo6-server";
    version = tag;
    src = source;
    nativeBuildInputs = [ python ];
    buildCommand = ''
      python -m venv --without-pip "$out/venv"
      export HOME=$(mktemp -d)
      python -m pip --python "$out/venv/bin/python" install \
        ${lib.concatStringsSep " " pipFlags} \
        --no-index --no-deps \
        --find-links ${wheelhouse} \
        --requirement ${pipRequirements}
      # python-ldap from nixpkgs (its .so carries the RPATHs to OpenLDAP and
      # cyrus-sasl, so those stay in the image's closure).
      cp -r ${pythonLdap}/${python.sitePackages}/. "$out/venv/${python.sitePackages}/"
      cp -r "$src" "$out/app"
    '';
  };

  # SOGO_SMIME_TRUST_BUNDLE=/etc/ssl/certs/ca-certificates.crt (the Debian
  # path) and nixpkgs' OpenSSL default verify file at once.
  caBundle = pkgs.runCommand "sogo6-ca-certificates" { } ''
    install -Dm444 ${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt $out/etc/ssl/certs/ca-certificates.crt
  '';

  tmpDir = pkgs.runCommand "sogo6-tmp" { } "mkdir -p $out/tmp";
in
pkgs.dockerTools.buildLayeredImage {
  inherit name tag;

  contents = [
    server
    pkgs.busybox # sh for ad-hoc debugging
    pkgs.curl # healthcheck
    pkgs.openssl # `openssl smime` for S/MIME
    caBundle
    tmpDir
  ];

  config = {
    WorkingDir = "/app";
    Env = [
      "PATH=/venv/bin:/bin" # gunicorn, celery, flask console scripts
      "PYTHONPATH=/app"
      "LANG=C.UTF-8" # same default locale as the python:3.14-slim image
      "PYTHONDONTWRITEBYTECODE=1"
      "PYTHONUNBUFFERED=1"
      "FLASK_ENV=production"
      "FLASK_DEBUG=0"
      "LD_LIBRARY_PATH=${lib.makeLibraryPath [
        pkgs.glibc
        pkgs.libgcc
        pkgs.stdenv.cc.cc.lib
      ]}"
    ];
    ExposedPorts = {
      "5000/tcp" = { };
    };
    # Same as the compose healthcheck; the daemon injects http_proxy into
    # containers, which curl would otherwise have to be told to ignore.
    Healthcheck = {
      Test = [
        "CMD-SHELL"
        "env -u http_proxy -u https_proxy -u HTTP_PROXY -u HTTPS_PROXY curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:5000/api/user/v1/health | grep -qE '^(200|503)$'"
      ];
      Interval = 15 * 1000 * 1000 * 1000;
      Timeout = 10 * 1000 * 1000 * 1000;
      StartPeriod = 30 * 1000 * 1000 * 1000;
      Retries = 3;
    };
    Cmd = [
      "/venv/bin/python"
      "app/run.py"
      "--host=0.0.0.0"
      "--port=5000"
      "--no-debug"
    ];
    Labels = {
      "org.opencontainers.image.title" = name;
      "org.opencontainers.image.revision" = tag;
    };
  };
}
