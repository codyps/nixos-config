{ self, lib, pkgs, ... }:

let
  processor = pkgs.stdenv.hostPlatform.uname.processor;
  nonnative_processor = if processor == "x86_64" then "aarch64" else "x86_64";
  nonnative_linux = "${nonnative_processor}-linux";
in
{
  imports = [ ./modules/ca-trust.nix ../modules/wren-builder-client.nix ./modules/gpg-agent-forwarding.nix ];

  # List packages installed in system profile. To search by name, run:
  # $ nix-env -qaP | grep wget
  environment.systemPackages = with pkgs; [
    atuin
    curl
    fd
    git
    #ncdu
    neovim
    nix-direnv
    nodejs
    ripgrep
    rsync
    tmux
    fzf
    gnupg
    ccache
  ];

  # Auto upgrade nix package and the daemon service.
  # nix.package = pkgs.nix;

  #nix.enable = true;
  # This is a flake-only setup, so do not add the legacy channels directory to
  # NIX_PATH (it does not exist here and makes every Nix command warn).
  nix.channel.enable = false;
  nix.settings = {
    experimental-features = "nix-command flakes";
    max-jobs = "auto";
    extra-nix-path = "nixpkgs=flake:nixpkgs";
    trusted-users = [ "root" "@admin" ];
    netrc-file = "/etc/nix/netrc";
    # chokes on u3
    #download-buffer-size = 524288000;
  };

  nix.settings.substituters = [ "https://nix-community.cachix.org" ];
  nix.settings.trusted-public-keys = [ "nix-community.cachix.org-1:mB9FSh9qf2dCimDSUo8Zy7bkq5CX+/rkCWyvRCYg3Fs=" "builder-name:V3galmyKya9h+w11jUnPeq7bZ7h+G8mxl2F6rR0avPQ=" ];
  nix.extraOptions = ''
    builders-use-substitutes = true
    builders = @/etc/nix/machines
  '';

  # FIXME: customize so this does the right thing for x86_64 and aarch64
  nix.linux-builder = {
    #enable = true;
    config.documentation.enable = false;
    # FIXME: qemu-x86_64 SIGSEV, so removed extra system
    # > qemu-x86_64: QEMU internal SIGSEGV {code=MAPERR, addr=0x20}
    #systems =
    #  if processor == "aarch64" then
    #    [ "${processor}-linux" ]
    #  else
    #    [ "${processor}-linux" "${nonnative_linux}" ]
    #;
    speedFactor = 10;
    maxJobs = 4;
    #config = ({ ... }:
    #  {
    #    boot.binfmt.emulatedSystems = [ nonnative_linux ];
    #    virtualisation.cores = if processor == "aarch64" then 16 else 8;
    #  }
    #);
  };

  # Create /etc/zshrc that loads the nix-darwin environment.
  programs.zsh.enable = true; # default shell on catalina

  # nix-darwin currently passes a removed --toc-depth flag to newer
  # nixos-render-docs when building the HTML manual.
  documentation.enable = false;
  system.tools.darwin-uninstaller.enable = false;

  # Used for backwards compatibility, please read the changelog before changing.
  # $ darwin-rebuild changelog
  system.stateVersion = 4;

  # Set Git commit hash for darwin-version.
  system.configurationRevision = self.rev or self.dirtyRev or null;

  nixpkgs.config.allowDeprecatedx86_64Darwin = "force";

  # Lazy trees make `../.` a virtual store path that is never realised, leaving
  # a dangling link that breaks /etc activation. Force a real store copy.
  # Override nix-darwin's generated text source but allow downstream flakes
  # to set their own source at normal module priority.
  environment.etc."nix/source-flake".source = lib.mkOverride 90 (builtins.path { path = ../.; name = "nixos-config-source"; });
}
