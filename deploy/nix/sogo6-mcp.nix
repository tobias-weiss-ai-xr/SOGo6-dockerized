# SPDX-License-Identifier: AGPL-3.0-only
# Nix image recipe for the `sogo6-mcp` service (deploy/sogo6-mcp). Replaces
# deploy/sogo6-mcp/Dockerfile (python:3.13-slim + pip install -r requirements.txt)
# with an image built entirely from nixpkgs — no base image, no registry.
#
# requirements.txt asks for fastmcp>=4.0,<5.0; the pin ships fastmcp-slim 3.4.7
# (and marks it broken because it predates mcp 2.x). fastmcp 4.x also declares
# floors above the pin for five of its dependencies. All six are version-bumped
# in one package-set overlay below, pinned to the versions the pip build
# resolved on 2026-11-27 (the closure the service was tested against):
#
#   fastmcp-slim 4.1.8   authlib 1.9.5        openapi-pydantic 0.6.0
#   joserfc 1.8.0        py-key-value-aio 0.4.6   beartype 0.23.1
#
# Everything else (mcp 2.3.0, httpx2, cyclopts, uvicorn, ...) comes from the pin.
#
# Build + load from the repo root:  deploy/nix/build.sh sogo6-mcp
# Plain eval (no docker load):      nix-build deploy/nix/sogo6-mcp.nix
{
  pkgs ? import ./nixpkgs.nix { },
  # deploy/sogo6-mcp as a Nix PATH value (copied into the store); only server.py
  # and manifest_snapshot.json end up in the image.
  src ? ../../deploy/sogo6-mcp,
  name ? "sogo6-mcp",
  tag ? "nix",
}:

let
  inherit (pkgs) fetchPypi;

  # Python 3.13 as in the Dockerfile, with the six packages above bumped.
  py = pkgs.python313.override {
    packageOverrides =
      final: prev:
      let
        # `pypi` is the sdist filename prefix, which PyPI normalises differently
        # from the nixpkgs attribute name for some packages (underscores).
        bump = pname: pypi: version: hash: extras: prev."${pname}".overridePythonAttrs (old: {
          inherit version;
          src = fetchPypi {
            pname = pypi;
            inherit version hash;
          };
          # PyPI sdists of these packages ship no tests; the nixpkgs test
          # suite targets the old version anyway.
          doCheck = false;
        } // extras);
      in
      {
        beartype = bump "beartype" "beartype" "0.23.1" "sha256-i4BfJGsykxx08rMh6gk5/luy/0PBKj7/GcxMhUuDLh0=" { };
        authlib = bump "authlib" "authlib" "1.9.5" "sha256-PwMdXptkhgiekej38baPNidfMVHGZGDWUPyQ1CBUX9c=" { };
        joserfc = bump "joserfc" "joserfc" "1.8.0" "sha256-y/A8ssbbjMUonx74cYhC5T26JEtMDeX++gwOruS96Ns=" { };
        # 0.6.0 switched its build backend from poetry-core to hatchling.
        openapi-pydantic = bump "openapi-pydantic" "openapi_pydantic" "0.6.0"
          "sha256-EfOsatQVIfwVY4HsWHJGsMDs6lI72VZe100+f6ydkc0="
          { build-system = [ final.hatchling ]; };
        # The pin's postPatch (uv_build pin, xdist flags) still applies to 0.4.6.
        py-key-value-aio = bump "py-key-value-aio" "py_key_value_aio" "0.4.6" "sha256-JnwDw+JMuZ0wl2Evilz9jhF4XGopdeJy2w4wPqGFC/0=" { };

        # Same source mechanism as the pin (upstream monorepo tag tarball), so
        # the pin's sourceRoot/build-system handling stays valid. The 3.4.7
        # py3.14 patch, the pytest-timeout tweak and the 3.4.7-specific install
        # check do not apply to 4.x.
        fastmcp-slim = prev.fastmcp-slim.overridePythonAttrs (old: {
          version = "4.1.8";
          src = pkgs.fetchFromGitHub {
            owner = "PrefectHQ";
            repo = "fastmcp";
            tag = "v4.1.8";
            hash = "sha256-KtPRZK92/D1x0hoVtnddrjXB8k3p28FgZtN55a35XeU=";
          };
          patches = [ ];
          postPatch = "";
          doCheck = false;
          doInstallCheck = false;
          # 4.x depends on mcp-types (the pin's list predates it); the runtime
          # dependency check of the wheel enforces this.
          dependencies = old.dependencies ++ [ final.mcp-types ];
          meta = old.meta // { broken = false; };
        });
      };
  };

  # fastmcp-slim's own dependencies plus the 4.1.8 `client` and `server` extras
  # (fastmcp 4.x is just fastmcp-slim[client,server] — the meta package is not
  # needed for `import fastmcp`). httpx stays in: server.py imports it directly.
  pythonEnv = py.withPackages (ps: [
    ps.fastmcp-slim
    ps.mcp-types
    ps.httpx
    ps.exceptiongroup
    ps.httpx2
    ps.mcp
    ps.opentelemetry-api
    ps.starlette
    ps.authlib
    ps.beartype
    ps.py-key-value-aio
    # py-key-value-aio's `filetree` and `memory` extras (fastmcp 4.1.8 requires
    # py-key-value-aio[filetree,memory]; anyio arrives via httpx/starlette).
    ps.aiofile
    ps.cachetools
    ps.certifi
    ps.cyclopts
    ps.griffelib
    ps.joserfc
    ps.jsonref
    ps.jsonschema
    ps.jsonschema-path
    ps.openapi-pydantic
    ps.packaging
    ps.pyperclip
    ps.python-multipart
    ps.pyyaml
    ps.uncalled-for
    ps.uvicorn
    ps.watchfiles
    ps.websockets
  ]);

  app = pkgs.runCommand "sogo6-mcp-app" { } ''
    install -Dm644 ${src}/server.py $out/app/server.py
    install -Dm644 ${src}/manifest_snapshot.json $out/app/manifest_snapshot.json
  '';
in
pkgs.dockerTools.buildLayeredImage {
  inherit name tag;

  contents = [
    pythonEnv
    app
  ];

  config = {
    WorkingDir = "/app";
    Env = [
      "PATH=${pythonEnv}/bin"
      "PYTHONUNBUFFERED=1"
      "PYTHONDONTWRITEBYTECODE=1"
      "SSL_CERT_FILE=${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt"
      # Same default as the Dockerfile (server.py falls back to it as well).
      "SOGO_AGENT_API_URL=http://sogo6-server:5000/api/user/v1"
    ];
    User = "10001:10001"; # `sogo` in the Dockerfile
    ExposedPorts = {
      "9000/tcp" = { };
    };
    Cmd = [ "${pythonEnv}/bin/python" "server.py" ];
    Labels = {
      "org.opencontainers.image.title" = name;
      "org.opencontainers.image.revision" = tag;
    };
  };
}
