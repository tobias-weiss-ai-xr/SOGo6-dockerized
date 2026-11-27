# SPDX-License-Identifier: AGPL-3.0-only
# Shared nixpkgs pin for the Nix-built images of this stack (deploy/nix/*.nix).
#
# Same pin as deploy/stalwart-rewrite/image.nix, so a build box fetches exactly
# one nixpkgs and cache.nixos.org serves binaries for it. Every runtime
# (nodejs_22, python313/314, the Python packages) comes from here: the images
# need no base image and no container registry.
#
# Pinned toolchain (x86_64-linux): nodejs_22 22.23.5, python313 3.13.18,
# python314 3.14.10.
{ system ? builtins.currentSystem }:
import
  (builtins.fetchTarball {
    url = "https://github.com/NixOS/nixpkgs/archive/65a6e6868f1f57783a99c3026feb8691b792bf2c.tar.gz";
    sha256 = "sha256-f/NtY81YzCsBb0B0SoLTNQcouqmYg2Mmo5TQ501Wtow=";
  })
  {
    inherit system;
    config.allowUnfree = true;
  }
