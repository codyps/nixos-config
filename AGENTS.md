# Repository Guidelines

## Project Structure & Module Organization

`flake.nix` defines NixOS, nix-darwin, Home Manager, package, and development-shell outputs; `flake.lock` pins dependencies. Host-specific settings live in `hosts/<hostname>/`. Shared configuration lives in `nixos/`, `nix-darwin/`, and `home-manager/`; reusable modules are in `modules/` and `nixos-modules/`. Package overrides live in `nixpkgs/`. Supporting tools and tests are in `scripts/`, application configuration in `config/`, and image assets in `images/`. GitHub Actions workflows live in `.github/workflows/`.

## Build, Test, and Development Commands

- `nix develop`: enter the development shell with SOPS, age, and related key-management tools; `.envrc` also supports direnv.
- `nix fmt`: format Nix code using the flake's `nixpkgs-fmt` formatter. Keep formatting changes scoped to your work.
- `nix flake check --no-build`: check flake evaluation without building outputs.
- `nix build .#nixosConfigurations.robin.config.system.build.toplevel --no-link`: build a NixOS system without activation; replace `robin` with the affected host.
- `nix build .#darwinConfigurations.u3.system --no-link`: build the macOS configuration without activation.
- `python3 scripts/test-configuration-pilot.py` and `python3 scripts/test-update-caddy-hashes.py`: run the Python tests used by CI.

Use a compatible native runner or configured remote builder for platform-specific builds.

## Coding Style & Naming Conventions

Work machines live in a separate private flake that consumes this one through the `lib.*`, `nixosModules`, `darwinModules` and `homeModules` outputs (`docs/downstream-flakes.md`). Keep employer-specific hosts and settings out of this repository, and keep those outputs stable.

Follow existing Nix formatting: two-space indentation, explicit attribute sets, and small reusable modules. Use descriptive kebab-case filenames such as `nix-cache.nix`. Keep host-specific choices under `hosts/`; move shared behavior into the appropriate common module. Preserve the separate Intel Darwin dependency set when changing flake inputs.

Expose custom user-facing administration commands through `sys <kebab-case-command>` by registering `programs.adminCommands.commands` in the owning module. Import `modules/admin-commands.nix` when the module may be used independently. Use absolute store paths for the underlying executables, document the `sys` invocation, and retain existing helper names needed by scripts or services. Upstream-compatible wrappers and private service/PAM helpers keep their required names. See `docs/admin-commands.md` for the convention and scope.

## Testing Guidelines

Python helper tests use `unittest`; follow the existing `test-*.py` and `test_*` method conventions. Run tests for changed helpers and build affected configuration outputs. No numeric coverage threshold is configured. CI discovers and builds exported configurations and packages; successful builds do not prove activation or running-service behavior.

## Commit & Pull Request Guidelines

Use concise imperative commit subjects, following history: `Configure shared Cachix caches across all systems and homes`. Keep commits focused. PR descriptions should identify affected hosts, explain behavior changes, and list validation results and platform limitations. Report activation separately from evaluation and builds.

## Secrets & Configuration

Keep secrets encrypted with SOPS using `.sops.yaml`; never commit decrypted credentials or private keys. Review host-specific documentation before installation, disk changes, or deployment.

Do not add unique hardware identifiers, such as MAC addresses, serial numbers, or EUIs, to any repository file without explicit user approval. This applies to configuration, documentation, tests, and generated files. Use placeholders in examples; discovering an identifier or finding existing identifiers in the repository does not authorize adding it.

Hardware identifiers are stored per host in `secrets/hardware/HOST.json` with SOPS. Normal builds and rebuilds use the repository flake directly. Provision machine-local state with `sys hardware-provision` before NixOS installation/activation; the target decrypts only its own file using its local SSH host identity. Controller exports require `--host HOST`; local state must retain only that host, including when importing a legacy combined inventory. No wrapper, override input or deployment flake is required. Keep production values out of evaluation: device aliases and public template markers are resolved locally, and the initrd is personalized before signing/measuring. See `docs/hardware-identities.md`. Preserve values and behavior when refactoring. Plaintext is allowed on trusted machines, never in Git, public logs or public caches. Public CI must use synthetic fixtures without production keys and verify fixtures before uploading. Do not upload personalized boot files or enable public whole-store push hooks.
