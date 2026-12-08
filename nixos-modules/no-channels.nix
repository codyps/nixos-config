{ lib, ... }:
{
  # NixOS normally advertises the root channels profile in NIX_PATH. Every
  # system here is built from flakes and never populates that profile, so Nix
  # warns that the entry does not exist each time it parses NIX_PATH. Disabling
  # channels also drops the nix-channel command; nixpkgs.flake.setNixPath then
  # defaults NIX_PATH to nixpkgs=flake:nixpkgs, resolved through the system's
  # pinned flake registry instead.
  nix.channel.enable = lib.mkDefault false;
}
