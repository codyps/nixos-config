# Downstream flakes

Hosts that should not live in this public repository (for example work
machines) belong in a separate flake that takes this one as an input. They are
built with the same shared modules and overlays as the hosts defined here.

```nix
inputs.nixos-config.url = "github:codyps/nixos-config";
```

Use `nixos-config.inputs.{nixpkgs,home-manager,...}` instead of separate pins,
so `nix flake update nixos-config` moves everything together.

## Interface

| Output | Use |
| --- | --- |
| `lib.nixosSystem` | `nixpkgs.lib.nixosSystem` plus the shared modules (nix cache, terminfo, `sys` admin commands, hardware identities, CA trust, GPG forwarding, Btrfs balance) |
| `lib.darwinSystem`, `lib.darwinSystem-26-05` | `nix-darwin` (unstable / 26.05 for Intel) with the shared modules |
| `lib.homeManagerConfiguration` | standalone Home Manager with the shared modules |
| `lib.nixpkgsConfig`, `lib.nixpkgsDarwinConfig` | overlays and the unfree allowlist, as `nixpkgs = ...` module values |
| `lib.mkHardwareIdentities` | hardware identities from the downstream flake's own schema, fixtures and SOPS files |
| `nixosModules.common`, `darwinModules.common` | `nixos/common.nix`, `nix-darwin/configuration.nix` |
| `homeModules.default`, `homeModules.darwin` | `home-manager/home.nix`, `nix-darwin/home.nix` |

Each builder takes the usual arguments and an optional `hardwareIdentities`.
Pass `specialArgs.self` set to the **downstream** flake: `nixos/common.nix`
points `system.autoUpgrade.flake` at it, and Darwin records its revision.
On Darwin, also set `environment.etc."nix/source-flake".source` to a copy of the
downstream tree.

`p.gpgAgentForwarding.forward` and `p.gpgAgentForwarding.accept` (both default
`true`) control whether a host forwards its GPG agent over SSH and whether it
accepts agents forwarded to it.

## Hardware identities

A downstream flake keeps the same layout as this repository:
`lib/hardware-identities-schema.json` for its hosts only, generated
`config/hardware-fixtures/`, and `secrets/hardware/HOST.json` encrypted with SOPS.

```nix
hardwareIdentities = nixos-config.lib.mkHardwareIdentities {
  source = ./config/hardware-fixtures;
  schemaFile = ./lib/hardware-identities-schema.json;
  fixturesFile = ./config/hardware-fixtures/hardware-identities.json;
  secretsDirectory = ./secrets/hardware;
};
```

Refresh or check the fixtures with this repository's script:

```sh
python3 /path/to/nixos-config/scripts/update-hardware-fixtures.py --repo . [--check]
```

Provisioning and export work as described in
[hardware identities](hardware-identities.md). Run the exporter with
`--repo /path/to/downstream`.
