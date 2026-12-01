{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    dedupit = {
      url = "git+ssh://git@github.com/codyps/dedupit.git?ref=main";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    zpl.url = "github:codyps/zpl";
    zpl.inputs.nixpkgs.follows = "nixpkgs";
    zpl.inputs.nixpkgs-intel-darwin.follows = "nixpkgs-darwin";
    zpl.inputs.flake-utils.follows = "flake-utils";
    atuin.url = "github:codyps/atuin/fuzzy-scoring-allocations-18.24.5";
    atuin.inputs.nixpkgs.follows = "nixpkgs";
    nix-darwin.url = "github:LnL7/nix-darwin";
    nix-darwin.inputs.nixpkgs.follows = "nixpkgs";
    home-manager.url = "github:nix-community/home-manager";
    home-manager.inputs.nixpkgs.follows = "nixpkgs";
    clipway.url = "github:krisztianfekete/clipway";
    clipway.inputs.nixpkgs.follows = "nixpkgs";

    # Nixpkgs 26.05 is the final release with an x86_64-darwin stdenv.
    nixpkgs-darwin.url = "github:NixOS/nixpkgs/nixpkgs-26.05-darwin";
    nix-darwin-26-05.url = "github:LnL7/nix-darwin/nix-darwin-26.05";
    nix-darwin-26-05.inputs.nixpkgs.follows = "nixpkgs-darwin";
    home-manager-26-05.url = "github:nix-community/home-manager/release-26.05";
    home-manager-26-05.inputs.nixpkgs.follows = "nixpkgs-darwin";

    nixos-wsl.url = "github:nix-community/NixOS-WSL/main";
    nixos-wsl.inputs.nixpkgs.follows = "nixpkgs";
    nixos-vscode-server.url = "github:nix-community/nixos-vscode-server";
    flake-utils.url = "github:numtide/flake-utils";
    disko.url = "github:codyps/disko";
    disko.inputs.nixpkgs.follows = "nixpkgs";
    lanzaboote.url = "github:nix-community/lanzaboote";
    lanzaboote.inputs.nixpkgs.follows = "nixpkgs";

    impermanence.url = "github:nix-community/impermanence";
    impermanence.inputs.nixpkgs.follows = "nixpkgs";
    sops-nix.url = "github:Mic92/sops-nix";
    sops-nix.inputs.nixpkgs.follows = "nixpkgs";
    #thereum-nix = {
    #  url = "github:codyps/ethereum.nix";
    #  inputs.nixpkgs.follows = "nixpkgs";
    #  inputs.flake-utils.follows = "flake-utils";
    #};
  };

  # Flake metadata must be literal; modules/nix-cache.nix reuses these values.
  nixConfig = {
    extra-substituters = [
      "https://nix-community.cachix.org"
      "https://codyps.cachix.org"
    ];
    extra-trusted-public-keys = [
      "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs="
      "codyps.cachix.org-1:T2SgQFUIPVsszIqt74ku8XhkfVDVm3sVzn4qOfUoEFY="
    ];
  };

  outputs = { self, dedupit, zpl, atuin, nixpkgs, nixpkgs-darwin, flake-utils, nix-darwin, nix-darwin-26-05, home-manager, home-manager-26-05, nixos-wsl, nixos-vscode-server, impermanence, sops-nix, disko, lanzaboote, clipway }:
    let
      hardwareSettings = import ./lib/hardware-identities.nix ./config/hardware-fixtures;
      withCommonModules = constructor: args: constructor (args // {
        modules = [
          { _module.args = { hardwareIdentities = hardwareSettings.runtimeGet; }; }
          ./modules/nix-cache.nix
          ./modules/terminfo.nix
          ./modules/admin-commands.nix
          ./modules/hardware-identities.nix
        ] ++ args.modules;
      });
      mkOverlays = nixpkgsSource: [
        (final: prev:
          let
            # Evaluate atuin's pinned fenix and crane inputs against this
            # host's package set (otherwise fenix fetches its own nixpkgs at
            # eval time). Plain isDarwin/isLinux values ride along in case a
            # pin still reads the deprecated stdenv aliases.
            compatStdenv = prev.stdenv // {
              isDarwin = prev.stdenv.hostPlatform.isDarwin;
              isLinux = prev.stdenv.hostPlatform.isLinux;
            };
            compatPkgs = prev // {
              stdenv = compatStdenv;
              callPackage = prev.lib.callPackageWith compatPkgs;
            };
            # Use each host's package set, including the pinned Intel Darwin
            # stdenv, with the Rust version required by the Atuin fork.
            atuinToolchain = ((prev.callPackage atuin.inputs.fenix {
              pkgs = compatPkgs;
            }).fromManifestFile (builtins.fetchurl {
              # Avoid import-from-derivation when flake check evaluates systems
              # whose fetch derivations have not yet been instantiated.
              url = "https://static.rust-lang.org/dist/channel-rust-${(builtins.fromTOML (builtins.readFile (atuin + "/rust-toolchain.toml"))).toolchain.channel}.toml";
              sha256 = "sha256-P30Tm3O7vQAE725YtDCDHGjNrSsfZO4us11UwJGZSJo=";
            })).defaultToolchain;
            caddy =
              let
                package = nixpkgsSource + "/pkgs/by-name/ca/caddy/package.nix";
                args = builtins.functionArgs (import package);
              in
              # Older pins need an explicit self-reference for withPlugins;
                # newer nixpkgs uses finalAttrs.finalPackage internally.
              prev.callPackage package (prev.lib.optionalAttrs (args ? caddy) {
                inherit caddy;
              });
          in
          {
            inherit caddy;
            # nixpkgs' cargo setup hook now forces system libraries, so
            # libsqlite3-sys links -lsqlite3 instead of vendoring SQLite.
            # dedupit's own expression predates that and ships no library.
            dedupit =
              (dedupit.packages.${prev.stdenv.hostPlatform.system}.dedupit).overrideAttrs
                (old: {
                  buildInputs = (old.buildInputs or [ ]) ++ [ prev.sqlite ];
                });
            atuin = prev.callPackage (atuin + "/atuin.nix") {
              stdenv = compatStdenv;
              # The fork's atuin.nix builds with crane. Crane resolves cargo
              # and rustc from its own scope (never from rustPlatform), so the
              # pinned toolchain must be injected with overrideToolchain.
              craneLib = (atuin.inputs.crane.mkLib compatPkgs).overrideToolchain atuinToolchain;
            };
            caddyFull = caddy.withPlugins {
              plugins = [
                "github.com/caddy-dns/cloudflare@v0.2.4"
                "github.com/caddyserver/cache-handler@v0.17.0"
                # The Intel Darwin package set still uses Go 1.26.
                (if nixpkgsSource.outPath == nixpkgs.outPath
                  then "github.com/darkweak/storages/badger/caddy@v0.0.23"
                  else "github.com/darkweak/storages/badger/caddy@v0.0.20")
                "github.com/WeidiDeng/caddy-cloudflare-ip@v0.0.0-20231130002422-f53b62aa13cb"
              ];
              # The pinned Darwin package set has a separate Caddy source bundle.
              hash =
                if nixpkgsSource.outPath == nixpkgs.outPath
                then (builtins.fromJSON (builtins.readFile ./nixpkgs/caddy-hashes.json)).nixpkgs
                else (builtins.fromJSON (builtins.readFile ./nixpkgs/caddy-hashes.json)).nixpkgs-darwin;
            };

            audiobookshelf-headless =
              let
                package = nixpkgsSource + "/pkgs/by-name/au/audiobookshelf/package.nix";
                args = builtins.functionArgs (import package);
              in
              prev.callPackage package (builtins.intersectAttrs args {
                ffmpeg_8-full = prev.ffmpeg_8-headless;
                ffmpeg-full = prev.ffmpeg-headless;
              });
          })
        (import ./nixpkgs/overlays/overlay.nix)
        #ethereum-nix.overlays.default
      ];

      getName = pkg: pkg.pname or (builtins.parseDrvName pkg.name).name;
      mkNixpkgsConfig = nixpkgsSource: {
        overlays = mkOverlays nixpkgsSource;
        config = {
          allowUnfreePredicate = pkg: builtins.elem (getName pkg) [
            "vscode"
            "copilot.vim"
            # sabnzbd (consider substituting)
            "unrar"
            "claude-code"
            "1password-cli"
          ];
          permittedInsecurePackages = [
            "intel-media-sdk-23.2.2"
          ];
          allowDeprecatedx86_64Darwin = "force";
        };
      };
      nixpkgsConfig = mkNixpkgsConfig nixpkgs;
      nixpkgsDarwinConfig = mkNixpkgsConfig nixpkgs-darwin;
      x86_64DarwinHomeModule = {
        # Legacy nix-shell/nix-build imports consult this file. Flake imports
        # continue setting the option explicitly above.
        xdg.configFile."nixpkgs/config.nix".text = ''
          {
            allowDeprecatedx86_64Darwin = "force";
          }
        '';
      };
    in
    flake-utils.lib.eachDefaultSystem
      (system:
        let
          nixpkgsSource = if system == "x86_64-darwin" then nixpkgs-darwin else nixpkgs;
          pkgs = import nixpkgsSource {
            inherit system;
            overlays = mkOverlays nixpkgsSource;
            config.allowDeprecatedx86_64Darwin = "force";
          };
          legacyCaPkgs = import nixpkgs-darwin {
            inherit system;
            config.allowDeprecatedx86_64Darwin = "force";
          };
          caTrustCheck = name: caPkgs:
            let trust = import ./lib/ca-trust.nix { pkgs = caPkgs; };
            in pkgs.runCommand name
              {
                nativeBuildInputs = [ pkgs.python3 pkgs.openssl ];
                CA_BUNDLE = trust.bundle;
                TRUST_RULES_CA_BUNDLE = "${trust.certificates}/etc/ssl/certs/ca-bundle.crt";
              } ''
              python3 ${./scripts/test-ca-trust.py}
              CA_BUNDLE="$TRUST_RULES_CA_BUNDLE" python3 ${./scripts/test-ca-trust.py}
              touch "$out"
            '';
        in
        {
          checks = {
            ca-trust = caTrustCheck "test-ca-trust" pkgs;
            ca-trust-legacy = caTrustCheck "test-ca-trust-legacy" legacyCaPkgs;
            java-ca-trust =
              let
                trust = import ./lib/ca-trust.nix { inherit pkgs; };
                extraCA = pkgs.path + "/pkgs/by-name/ca/cacert/test-cert-file.crt";
                extraCertificates = pkgs.cacert.override {
                  blacklist = trust.blacklist;
                  extraCertificateFiles = [ extraCA ];
                };
                extraTrust = import ./lib/ca-trust.nix {
                  inherit pkgs;
                  bundle = "${extraCertificates}/etc/ssl/certs/ca-bundle.crt";
                };
              in
              pkgs.runCommand "test-java-ca-trust"
                {
                  nativeBuildInputs = [ pkgs.python3 pkgs.jdk ];
                  CA_BUNDLE = trust.bundle;
                  EXTRA_CA = extraCA;
                  EXTRA_CA_BUNDLE = extraTrust.bundle;
                  JAVA_OPTIONS = trust.environment.JAVA_TOOL_OPTIONS;
                  EXTRA_JAVA_OPTIONS = extraTrust.environment.JAVA_TOOL_OPTIONS;
                  JAVA_TEST_SOURCE = ./scripts/TestJavaTrustStore.java;
                  JAVA_BUILD_SOURCE = ./scripts/BuildJavaTrustStore.java;
                } ''
                python3 ${./scripts/test-java-ca-trust.py}
                touch "$out"
              '';
            hardware-identities = pkgs.runCommand "test-hardware-identities" { nativeBuildInputs = [ pkgs.python3 pkgs.git ]; } ''
              cp ${./scripts/hardware-identities.py} hardware-identities.py
              cp ${./scripts/test-hardware-identities.py} test-hardware-identities.py
              cp ${./scripts/update-hardware-fixtures.py} update-hardware-fixtures.py
              cp ${./scripts/hardware-runtime.py} hardware-runtime.py
              cp ${./scripts/test-hardware-runtime.py} test-hardware-runtime.py
              python3 test-hardware-identities.py
              python3 test-hardware-runtime.py
              touch "$out"
            '';
            admin-commands = pkgs.runCommand "test-admin-commands" { nativeBuildInputs = [ pkgs.python3 ]; } ''
              SYS_DISPATCHER=${./scripts/sys.py} python3 ${./scripts/test-sys.py}
              touch "$out"
            '';
            codex-configure = pkgs.runCommand "test-codex-configure"
              {
                nativeBuildInputs = [ (pkgs.python3.withPackages (p: [ p.tomlkit ])) ];
              } ''
              CODEX_CONFIGURE_SCRIPT=${./scripts/codex-configure.py} python3 ${./scripts/test-codex-configure.py}
              touch "$out"
            '';
          } // pkgs.lib.optionalAttrs (system == "x86_64-linux") {
            btrfs-balance = assert builtins.deepSeq
              (import ./scripts/test-btrfs-balance.nix { inherit nixpkgs; })
              true; pkgs.runCommand "test-btrfs-balance" { nativeBuildInputs = [ pkgs.python3 ]; } ''
              BTRFS_BALANCE_SCRIPT=${./scripts/btrfs-balance.py} python3 ${./scripts/test-btrfs-balance.py}
              touch "$out"
            '';
            crow-resilience = pkgs.runCommand "test-crow-resilience" { nativeBuildInputs = [ pkgs.python3 ]; } ''
              CROW_NETWORK_RECOVER_SCRIPT=${./hosts/crow/network-recover.py} python3 ${./scripts/test-crow-network-recover.py}
              touch "$out"
            '';
            hardware-live-aliases = import ./modules/hardware-identities-test.nix { inherit pkgs; };
            codex-service = pkgs.runCommand "test-codex-service" { nativeBuildInputs = [ (pkgs.python3.withPackages (p: [ p.websockets ])) pkgs.bash ]; } ''
              CODEX_SERVICE_SCRIPT=${./nixos-modules/ai-container/codex-service.sh} CODEX_UPDATE_SCRIPT=${./nixos-modules/ai-container/codex-update.sh} python3 ${./scripts/test-codex-service.py}
              CODEX_STORAGE_SCRIPT=${./nixos-modules/ai-container/codex-storage.py} python3 ${./scripts/test-codex-storage.py}
              CODEX_REMOTE_CONTROL_SCRIPT=${./nixos-modules/ai-container/codex-remote-control.py} python3 ${./scripts/test-codex-remote-control.py}
              touch "$out"
            '';
            mifflin-reclaim-space = import ./hosts/mifflin/reclaim-space-test.nix { inherit pkgs; };
            codex-config-activation = import ./nixos-modules/codex-config-test.nix { inherit pkgs; };
            luks-volume-key-id = pkgs.runCommand "test-luks-volume-key-id"
              {
                nativeBuildInputs = [
                  pkgs.cryptsetup
                  self.packages.${system}.luks-volume-key-id
                  (pkgs.callPackage ./nixos-modules/secure-unlock/root-volume-key-id.nix {
                    device = "/dev/test-volume";
                  })
                ];
              } ''
              bash ${./scripts/test-luks-volume-key-id.sh}
              touch "$out"
            '';
            secure-unlock = assert builtins.deepSeq
              (import ./nixos-modules/secure-unlock/test.nix {
                inherit nixpkgs;
                module = self.nixosModules.secure-unlock;
              })
              true; pkgs.runCommand "secure-unlock-tests" { nativeBuildInputs = [ pkgs.python3 ]; } ''
              SECURE_UNLOCK_SCRIPT=${./nixos-modules/secure-unlock/tpm-setup.py} python3 ${./scripts/test-secure-unlock-setup.py}
              touch "$out"
            '';
            warbler-ai-harnesses = import ./hosts/warbler/ai-harnesses-test.nix { inherit pkgs; };
            warbler-ai-container = import ./hosts/warbler/ai-container-test.nix { inherit pkgs; };
            warbler-account-passwords = import ./hosts/warbler/account-passwords-test.nix { inherit pkgs; };
            warbler-vm = import ./hosts/warbler/vm-test.nix {
              inherit pkgs self disko impermanence lanzaboote sops-nix;
            };
          };
          packages = {
            codex-configure = import ./nixpkgs/codex-configure.nix { inherit pkgs; };
            atuin = pkgs.atuin;
            caddyFull = pkgs.caddyFull;
            dagger = pkgs.dagger;
            ethdo = pkgs.ethdo;
            ethereal = pkgs.ethereal;
            mbx = pkgs.mbx;
            nix-dynamic-machines = pkgs.nix-dynamic-machines;
            s2 = pkgs.s2;
            # Always point at the tracked expression (not the overlay result) so
            # scripts/update-tracked-packages.py can update it after nixpkgs
            # catches up to the current tag.
            opencode = pkgs.callPackage ./nixpkgs/opencode.nix { };
            nix-update = pkgs.nix-update;
            nixos-rebuild-remote = pkgs.writeShellApplication {
              name = "nixos-rebuild-remote";
              runtimeInputs = [ pkgs.nix pkgs.openssh pkgs.jq pkgs.git ];
              text = ''
                usage() {
                  echo 'Usage: nixos-rebuild-remote HOST [boot|switch|test|build|dry-build|dry-activate]'
                  echo 'Archives the current checkout to cody@HOST and rebuilds HOST there (default: boot; no reboot).'
                }
                if [[ "''${1:-}" == -h || "''${1:-}" == --help ]]; then
                  usage
                  exit 0
                fi
                if [[ $# -lt 1 || $# -gt 2 ]]; then
                  usage >&2
                  exit 2
                fi
                host="$1"
                if [[ ! "$host" =~ ^[a-zA-Z0-9][a-zA-Z0-9_-]*$ ]]; then
                  echo "Invalid configuration host name: $host" >&2
                  exit 2
                fi
                action="''${2:-boot}"
                case "$action" in
                  -h|--help) usage; exit 0 ;;
                  boot|switch|test|build|dry-build|dry-activate) ;;
                  *) echo "Unsupported rebuild action: $action" >&2; exit 2 ;;
                esac
                archive=$(nix flake archive --json --no-write-lock-file --to "ssh-ng://cody@$host" \
                  .)
                source=$(jq -er .path <<< "$archive")
                printf -v command 'sudo nixos-rebuild %q --flake %q --no-update-lock-file' \
                  "$action" "$source#$host"
                ssh -t "cody@$host" "$command"
              '';
            };
            warbler-nixos-rebuild-remote = pkgs.writeShellApplication {
              name = "warbler-nixos-rebuild-remote";
              text = ''
                exec "${self.packages.${system}.nixos-rebuild-remote}/bin/nixos-rebuild-remote" warbler "$@"
              '';
            };
            robin-nixos-rebuild-remote = pkgs.writeShellApplication {
              name = "robin-nixos-rebuild-remote";
              text = ''
                exec "${self.packages.${system}.nixos-rebuild-remote}/bin/nixos-rebuild-remote" robin "$@"
              '';
            };
          } // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isDarwin {
            claude-quota-bar = pkgs.claude-quota-bar;
          } // pkgs.lib.optionalAttrs (system == "x86_64-linux") {
            actions-linux-image = pkgs.callPackage ./nixpkgs/actions-linux-image.nix {
              guest = (nixpkgs.lib.nixosSystem {
                inherit system;
                modules = [ ./nixos-modules/actions-linux-image.nix ];
              }).config;
            };
          } // pkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
            dedupit = pkgs.dedupit;
            actions-vm-scaler = pkgs.callPackage ./nixpkgs/actions-vm-scaler.nix { };
            luks-volume-key-id = pkgs.callPackage ./scripts/luks-volume-key-id.nix { };
            # Refresh both platform-independent source bundles on Linux CI.
            caddy-source = (import nixpkgs {
              inherit system;
              overlays = mkOverlays nixpkgs;
            }).caddyFull.src;
            caddy-darwin-source = (import nixpkgs-darwin {
              inherit system;
              overlays = mkOverlays nixpkgs-darwin;
            }).caddyFull.src;
          } // pkgs.lib.optionalAttrs (system == "x86_64-linux") {
            actions-vm-image = pkgs.callPackage ./nixpkgs/actions-vm-image.nix { };
            actions-windows-image = pkgs.callPackage ./nixpkgs/actions-windows-image.nix { };
          };
          devShells.default = pkgs.mkShell ((import ./lib/ca-trust.nix { inherit pkgs; }).environment // {
            nativeBuildInputs = with pkgs; [
              python3
              git
              age
              gnupg
              ssh-to-pgp
              ssh-to-age
              sops
              nix-update
            ];

          });
          formatter = pkgs.nixpkgs-fmt;
        }
      ) // {
      lib.hardwareIdentities = hardwareSettings;
      lib.hardwareIdentityChecks = import ./scripts/check-hardware-configurations.nix { flake = self; };
    } //
    (
      let
        nixosSystem = args: withCommonModules nixpkgs.lib.nixosSystem (args // {
          modules = [ ./nixos-modules/ca-trust.nix ./nixos-modules/gpg-agent-forwarding.nix ./nixos-modules/btrfs-balance.nix ] ++ args.modules;
        });
      in
      {
        nixosModules.secure-unlock = {
          imports = [ lanzaboote.nixosModules.lanzaboote ./nixos-modules/secure-unlock ];
        };
        nixosModules.nix-dynamic-machines = import ./nixos-modules/nix-dynamic-machines.nix;
        nixosModules.actions-vm-image = import ./nixos-modules/actions-vm-image.nix;
        nixosModules.actions-vm-scaler = import ./nixos-modules/actions-vm-scaler.nix;
        darwinModules.nix-dynamic-machines = import ./nix-darwin/modules/nix-dynamic-machines.nix;
        nixosConfigurations = {
          crow = nixosSystem {
            system = "x86_64-linux";
            specialArgs = { inherit self; };
            modules = [
              disko.nixosModules.disko
              impermanence.nixosModules.impermanence
              lanzaboote.nixosModules.lanzaboote
              sops-nix.nixosModules.sops
              ./nixos/common.nix
              ./hosts/crow/configuration.nix
              home-manager.nixosModules.home-manager
              {
                nixpkgs = nixpkgsConfig;
                home-manager.useGlobalPkgs = true;
                home-manager.useUserPackages = true;
                home-manager.users.cody.imports = [ ./home-manager/home.nix ];
              }
            ];
          };
          warbler = nixosSystem {
            system = "x86_64-linux";
            specialArgs = { inherit self; };
            modules = [
              disko.nixosModules.disko
              impermanence.nixosModules.impermanence
              lanzaboote.nixosModules.lanzaboote
              sops-nix.nixosModules.sops
              ./nixos/common.nix
              zpl.nixosModules.zpl-proxy-api
              ./hosts/warbler/configuration.nix
              home-manager.nixosModules.home-manager
              {
                nixpkgs = nixpkgsConfig;
                home-manager.useGlobalPkgs = true;
                home-manager.useUserPackages = true;
                home-manager.users.cody.imports = [
                  ./home-manager/home.nix
                ];
                home-manager.users.cody.programs.git.signing = {
                  format = nixpkgs.lib.mkForce "ssh";
                  key = nixpkgs.lib.mkForce "~/.ssh/id_ed25519";
                };
              }
            ];
          };

          # u3 macbook vmware vm
          mifflin = nixosSystem {
            system = "x86_64-linux";
            specialArgs = { inherit home-manager self; };
            modules = [
              ./hosts/mifflin/configuration.nix
              clipway.nixosModules.default
              ./nixos/common.nix
              sops-nix.nixosModules.sops
              home-manager.nixosModules.home-manager
              {
                nixpkgs = nixpkgsConfig;
                home-manager.useGlobalPkgs = true;
                home-manager.useUserPackages = true;
                home-manager.users.cody.imports = [
                  ./home-manager/home.nix
                ];
              }
            ];
          };

          # storage vps
          finch = nixosSystem {
            system = "x86_64-linux";
            specialArgs = { inherit self; };
            modules = [
              sops-nix.nixosModules.sops
              ./hosts/finch/configuration.nix
              ./nixos/common.nix
              impermanence.nixosModules.impermanence
              home-manager.nixosModules.home-manager
              {
                nixpkgs = nixpkgsConfig;
                home-manager.useGlobalPkgs = true;
                home-manager.useUserPackages = true;
                home-manager.users.cody.imports = [
                  ./home-manager/home-supermin.nix
                ];
              }
            ];
          };

          robin = nixosSystem {
            system = "x86_64-linux";
            specialArgs = { inherit self; };
            modules = [
              sops-nix.nixosModules.sops
              disko.nixosModules.disko
              ./hosts/robin/configuration.nix
              ./nixos/common.nix
              impermanence.nixosModules.impermanence
              home-manager.nixosModules.home-manager
              {
                virtualisation.vmVariantWithDisko = {
                  users.users.nixosvmtest.isSystemUser = true;
                  users.users.nixosvmtest.initialPassword = "test";
                  users.groups.nixosvmtest = { };
                  users.users.nixosvmtest.group = "nixosvmtest";
                };
              }
              ({ pkgs, ... }: {
                nixpkgs = nixpkgsConfig;
                home-manager.useGlobalPkgs = true;
                home-manager.useUserPackages = true;
                home-manager.users.cody.imports = [
                  ./home-manager/home-supermin.nix
                ];
                home-manager.users.cody.home.packages = [
                  pkgs.gh
                ];
              })
            ];
          };

          # local storage
          arnold = nixosSystem {
            system = "x86_64-linux";
            specialArgs = { inherit home-manager self; };
            modules = [
              #ethereum-nix.nixosModules.default
              sops-nix.nixosModules.sops
              ./hosts/arnold/configuration.nix
              ./nixos/common.nix
              impermanence.nixosModules.impermanence
              home-manager.nixosModules.home-manager
              {
                nixpkgs = nixpkgsConfig;
                home-manager.useGlobalPkgs = true;
                home-manager.useUserPackages = true;
                home-manager.users.cody.imports = [
                  ./home-manager/home.nix
                ];
              }
            ];
          };

          # x220
          forbes = nixosSystem {
            system = "x86_64-linux";
            specialArgs = { inherit home-manager self; };
            modules = [
              ./nixos/common.nix
              ./hosts/forbes/configuration.nix
              {
                nixpkgs = nixpkgsConfig;
              }
            ];
          };

          # router
          ward = nixosSystem {
            system = "x86_64-linux";
            specialArgs = { inherit home-manager self; };
            modules = [
              #ethereum-nix.nixosModules.default
              sops-nix.nixosModules.sops
              lanzaboote.nixosModules.lanzaboote
              ./hosts/ward/configuration.nix
              ./nixos/common.nix
              impermanence.nixosModules.impermanence
              home-manager.nixosModules.home-manager
              {
                nixpkgs = nixpkgsConfig;
                home-manager.useGlobalPkgs = true;
                home-manager.useUserPackages = true;
                home-manager.users.cody.imports = [
                  ./home-manager/home.nix
                ];
              }
            ];
          };

          # framework wsl
          findley = nixosSystem {
            system = "x86_64-linux";
            specialArgs = { inherit home-manager nixos-wsl nixos-vscode-server self; };
            modules = [
              ./hosts/findley/configuration.nix
              ./nixos/common.nix
              home-manager.nixosModules.home-manager
              {
                nixpkgs = nixpkgsConfig;
                home-manager.useGlobalPkgs = true;
                home-manager.useUserPackages = true;
                home-manager.users.nixos.imports = [
                  ./home-manager/home.nix
                ];
              }
            ];
          };

          # old sony vaio	
          constance = nixosSystem {
            system = "x86_64-linux";
            specialArgs = { inherit home-manager; };
            modules = [
              ./hosts/constance/configuration.nix
            ];
          };

          # work vmware vm
          trunix = nixosSystem {
            system = "x86_64-linux";
            modules = [
              ./nixos/trunix/configuration.nix
            ];
          };

          # work utm vm
          maclay = nixosSystem {
            system = "aarch64-linux";
            specialArgs = { inherit home-manager self; };
            modules = [
              ./nixos/common.nix
              ./hosts/maclay/configuration.nix
              home-manager.nixosModules.home-manager
              ({ pkgs, ... }: {
                nixpkgs = nixpkgsConfig;
                home-manager.useGlobalPkgs = true;
                home-manager.useUserPackages = true;
                home-manager.users.cody.imports = [
                  ./home-manager/home.nix
                ];
                home-manager.users.cody.home.packages = [
                  pkgs.nerdctl
                ];
              })
            ];
          };

          # x-mbp vmware vm
          adams = nixosSystem {
            system = "x86_64-linux";

            modules = [
              ./nixos/adams/configuration.nix
            ];
          };

          calvin = nixosSystem {
            system = "x86_64-linux";

            modules = [
              ./nixos/calvin/configuration.nix
            ];
          };
        };

        # Build darwin flake using:
        # $ darwin-rebuild build --flake .#x-mbp
        darwinConfigurations."x-mbp" = (withCommonModules nix-darwin-26-05.lib.darwinSystem) {
          specialArgs = { inherit self; };
          modules = [
            ({ ... }: {
              system.primaryUser = "x";
              users.users.x = {
                name = "x";
                home = "/Users/x";
              };
              nixpkgs.hostPlatform = "x86_64-darwin";
              ids.gids.nixbld = 350;
              nixpkgs.config.allowDeprecatedx86_64Darwin = "force";
            })
            ./nix-darwin/configuration.nix
            home-manager-26-05.darwinModules.home-manager
            {
              nixpkgs = nixpkgsDarwinConfig;
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.users.x.imports = [
                ./nix-darwin/home.nix
                ./home-manager/home.nix
                x86_64DarwinHomeModule
              ];
            }
          ];
        };

        darwinConfigurations.kestrel = (withCommonModules nix-darwin.lib.darwinSystem) {
          specialArgs = { inherit self; };
          modules = [
            ./nix-darwin/configuration.nix
            ./hosts/kestrel/darwin.nix
            home-manager.darwinModules.home-manager
            {
              nixpkgs = nixpkgsConfig;
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.users.cody.imports = [
                ./nix-darwin/home.nix
                ./home-manager/home.nix
              ];
            }
          ];
        };

        darwinConfigurations.wren = (withCommonModules nix-darwin-26-05.lib.darwinSystem) {
          specialArgs = { inherit self; };
          modules = [
            ./nix-darwin/configuration.nix
            ./hosts/wren/darwin.nix
            home-manager-26-05.darwinModules.home-manager
            {
              nixpkgs = nixpkgsDarwinConfig;
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.users.cody.imports = [
                ./nix-darwin/home.nix
                ./home-manager/home.nix
                x86_64DarwinHomeModule
              ];
            }
          ];
        };

        darwinConfigurations."u3" = (withCommonModules nix-darwin-26-05.lib.darwinSystem) {
          specialArgs = { inherit self; };
          modules = [
            sops-nix.darwinModules.sops
            ({ pkgs, ... }: {
              users.users.cody = {
                name = "cody";
                home = "/Users/cody";
              };
              nixpkgs.hostPlatform = "x86_64-darwin";
              nixpkgs.config.allowDeprecatedx86_64Darwin = "force";
              nix.enable = true;
              nix.package = pkgs.lix;
              nix.settings.use-case-hack = false;
              system.primaryUser = "cody";
              #nix.extraOptions = ''
              #  #upgrade-nix-store-path-url = "https://install.determinate.systems/nix-upgrade/stable/universal";
              #'';

              # FIXME: included because we don't include `nixos/common.nix` here.
              #p.nix.buildMachines.ward.enable = true;
              #p.nix.buildMachines.ward.sshKey = "/etc/nix/keys/nix_ed25519";
            })
            ./nix-darwin/configuration.nix
            #./modules/build-machines.nix
            home-manager-26-05.darwinModules.home-manager
            {
              nixpkgs = nixpkgsDarwinConfig;
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.users.cody = {
                imports = [
                  ./nix-darwin/home.nix
                  ./home-manager/home.nix
                  x86_64DarwinHomeModule
                  ./home-manager/claude-glm.nix
                  ./hosts/u3/home.nix
                ];

              };
            }
            ./hosts/u3/darwin.nix
          ];
        };

        darwinConfigurations."RVW-LYY7YT7329M" = (withCommonModules nix-darwin.lib.darwinSystem) {
          specialArgs = { inherit self; };
          modules = [
            ({ ... }: {
              system.primaryUser = "codyschafer";
              users.users.codyschafer = {
                name = "codyschafer";
                home = "/Users/codyschafer";
              };
              nixpkgs = nixpkgsConfig // {
                hostPlatform = "aarch64-darwin";
              };
              nix.settings.use-case-hack = false;
              # rva's binary cache (rivian/co/rvtech-access, README "Nix binary
              # cache"): main's aarch64-darwin builds, signed by its CI. Only on
              # the RVTech VPN: off it the name does not resolve, and with
              # AnyConnect up its 10.216.x addresses time out unless
              # `rva vpn --env rvtech --fix` steers them into GlobalProtect.
              # connect-timeout keeps that from stalling every build for minutes.
              nix.settings.extra-substituters = [ "https://nix-cache.site.rivianvw.io" ];
              nix.settings.extra-trusted-public-keys = [
                "nix-cache.site.rivianvw.io-1:sk8V1zBpP1UBFUcb9C9NTUphvFqONS9WlGIC3IEZxMU="
              ];
              nix.settings.connect-timeout = 5;
              nix.extraOptions = ''
                bash-prompt-prefix = (nix:$name)\040
                #upgrade-nix-store-path-url = "https://install.determinate.systems/nix-upgrade/stable/universal";
              '';

              # Home Manager's .zshrc runs compinit after extending fpath with
              # the user profile. A second compinit here sees a different
              # file count, so each call invalidates the other's ~/.zcompdump
              # and startup rebuilds the completion dump twice (1.5-5s).
              programs.zsh.enableGlobalCompInit = false;
            })
            ./nix-darwin/configuration.nix
            ({ pkgs, ... }: {
              environment.systemPackages = with pkgs; [
                mkcert
                nss.tools
                helm-docs
                kubeswitch
                kubectx
                krew
                kubectl
                kubectl-df-pv
                (wrapHelm kubernetes-helm {
                  plugins = with kubernetes-helmPlugins; [
                    helm-diff
                    helm-schema
                    helm-docs
                  ];
                })
              ];

              services.dnsmasq = {
                enable = true;
                addresses = {
                  ".test" = "192.168.6.137";
                };
                bind = "127.0.0.111";
              };

              homebrew = {
                enable = true;
                casks = [
                  "rivian/rvt/rvt"
                ];
                taps = [
                  {
                    name = "rivian/rvt";
                    clone_target = "ssh://git@gitlab.rivianvw.io/co/vehicle-and-fleet-applications/sdk-and-libraries/homebrew-rvt";
                    force_auto_update = true;
                    trusted = true;
                  }
                ];
                enableZshIntegration = true;
              };
            })
            ({ ... }: {
              nix.buildMachines = [{
                sshUser = "nix-ssh";
                hostName = "maclay.local";
                systems = [ "aarch64-linux" "x86_64-linux" ];
                maxJobs = 4;
                speedFactor = 20;
                sshKey = "/etc/nix/keys/maclay_ed25519";
                publicHostKey = "c3NoLWVkMjU1MTkgQUFBQUMzTnphQzFsWkRJMU5URTVBQUFBSVA5NVdyeTBGOUFjbWp2cldZOWVJZnQ3TGdPWDF2NU9HdnN1cjBIb29oWWIgcm9vdEBuaXhvcwo=";
                supportedFeatures = [ "benchmark" "big-parallel" "kvm" ];
                protocol = "ssh-ng";
              }];
            })
            home-manager.darwinModules.home-manager
            ({ pkgs, ... }: {
              home-manager.useGlobalPkgs = true;
              home-manager.useUserPackages = true;
              home-manager.users.codyschafer = {
                imports = [
                  ./nix-darwin/home.nix
                  ./home-manager/home.nix
                ];
                home.file = {
                  ".ssh/config.d/1password".text = ''
                    Host *
                            IdentityAgent "~/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"
                  '';
                };
                home.packages = with pkgs; [
                  _1password-cli
                ];
                # The oMLX installer appends this to ~/.zshrc, replacing
                # Home Manager's link; keep its CLI shims on PATH here.
                home.sessionPath = [ "/Users/codyschafer/.omlx/bin" ];
                programs.claude-code.enable = true;
                programs.direnv.config = {
                  whitelist = { prefix = [ "/Volumes/dev/rivian/" ]; };
                };
              };
            })
          ];
        };

      } // (
        let
          system = "x86_64-linux";
          pkgs = (import nixpkgs {
            inherit system;
            overlays = mkOverlays nixpkgs;
            inherit (nixpkgsConfig) config;
          });
        in
        {

          # chromeos
          # system setup:
          # 1. `apt update && apt install git`
          # 2. do a nixos multi-user install
          # 3. add `experimental-features = nix-command flake` to /etc/nix/nix.conf
          # 4. modify /etc/ssh/ssh_config to kill the warning about gssapiauthentication
          # 5. ssh-keygen -t ed25519
          homeConfigurations."cody@penguin" = (withCommonModules home-manager.lib.homeManagerConfiguration) {
            inherit pkgs;

            modules = [
              ({ ... }: {
                home.username = "cody";
                home.homeDirectory = "/home/cody";
              })
              ./home-manager/home.nix
              ./home-manager/dedupit.nix
              ({ ... }: {
                # Container root is Btrfs and sharing works unprivileged, but
                # Crostini drops capabilities, so this uses directory mode with
                # the portable scanner instead of the NixOS whole-volume module.
                services.dedupit = {
                  enable = true;
                  databaseStorage = "nocow";
                };
              })
              ({ lib, ... }: {
                programs.git.signing = {
                  format = lib.mkForce "ssh";
                  key = lib.mkForce "~/.ssh/id_ed25519";
                  signByDefault = lib.mkForce true;
                };
                xdg.configFile."containers/registries.conf".text = ''
                  unqualified-search-registries = ["docker.io"]
                '';

                # try to get gpu working
                targets.genericLinux.enable = true;
              })
            ];
          };

          # arnold
          homeConfigurations."y@arnold" = (withCommonModules home-manager.lib.homeManagerConfiguration) {
            inherit pkgs;

            modules = [
              ({ ... }: {
                home.username = "y";
                home.homeDirectory = "/home/y";
              })
              ./home-manager/home.nix
            ];
          };

          # vm on x-mbp
          homeConfigurations."x@adams" = (withCommonModules home-manager.lib.homeManagerConfiguration) {
            inherit pkgs;

            modules = [
              ({ ... }: {
                home.username = "x";
                home.homeDirectory = "/home/x";
              })
              ./home-manager/home.nix
            ];
          };

          homeConfigurations."cody@constance" = (withCommonModules home-manager.lib.homeManagerConfiguration) {
            inherit pkgs;

            modules = [
              ({ ... }: {
                home.username = "cody";
                home.homeDirectory = "/home/cody";
              })
              ./home-manager/home.nix
            ];
          };

          homeConfigurations."cody@arch1" = (withCommonModules home-manager.lib.homeManagerConfiguration) {
            inherit pkgs;

            modules = [
              ({ ... }: {
                home.username = "cody";
                home.homeDirectory = "/home/cody";
              })
              ./home-manager/home.nix
              ./hosts/arch1/home.nix
            ];
          };
        }
      )
    );
}
