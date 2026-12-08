{ config, pkgs, lib, hardwareIdentities, ... }:

let
  authorizedKeys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILO6B2Cx3SVmD65J9sJsmxhjZq/AGprzpRMcrqbCuu6Y cody@u3.bed.einic.org"
  ];
in
{
  imports =
    [
      ./hardware-configuration.nix
    ];

  nix = {
    package = pkgs.nix;
    extraOptions = ''
      experimental-features = nix-command flakes
    '';
    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 30d";
    };
    # This system is flake-only; keep the legacy nixos-config entry without
    # naming the root channels profile that the flake never creates.
    nixPath =
      [
        "nixpkgs=flake:nixpkgs"
        "nixos-config=/persist/etc/nixos/configuration.nix"
      ];
  };

  # TODO: add tailscale to initrd & use tpm to encrypt/authenticate data
  #boot.initrd = {
  #  kernelModules = ["tpm_crb"];
  #};

  boot.initrd.systemd.services.rollback = {
    description = "Rollback root filesystem to a pristine state on boot";
    wantedBy = [ "initrd.target" ];
    after = [ "zfs-import-calvin.service" ];
    requires = [ "zfs-import-calvin.service" ];
    before = [ "sysroot.mount" ];
    path = [ pkgs.zfs ];
    unitConfig.DefaultDependencies = "no";
    serviceConfig.Type = "oneshot";
    script = ''
      zfs rollback -r calvin/local/root@blank
    '';
  };

  boot.initrd.luks.devices = {
    calvin-crypt = {
      device = "/dev/disk/by-hardware/${hardwareIdentities "calvin" [ "storage" "luks" "calvin-crypt" "uuid" ]}";
      allowDiscards = true;
      bypassWorkqueues = true;
    };
  };

  boot.initrd.network = {
    enable = true;
    ssh = {
      enable = true;
      inherit authorizedKeys;
      hostKeys = [
        "/persist/etc/secrets/initrd/ssh_host_ed25519_key"
      ];
    };
  };

  fileSystems."/var/lib/tailscale" = {
    device = "/persist/var/lib/tailscale";
    fsType = "none";
    options = [ "bind" ];
    noCheck = true;
  };

  hardware.cpu.intel.updateMicrocode = true;

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  time.timeZone = "America/New_York";

  networking = {
    hostName = "calvin";
    useDHCP = false;
    dhcpcd.enable = false;
    useNetworkd = true;
  };

  systemd.network = {
    enable = true;
    wait-online.anyInterface = true;
    networks = {
      "40-eno1" = {
        matchConfig.Name = "eno1";
        networkConfig = {
          DHCP = "ipv4";
          DNSSEC = "no";
        };
      };
    };
  };

  programs.zsh.enable = true;

  environment.systemPackages = with pkgs;
    [
      neovim
      tailscale
      atuin
    ];

  networking.hostId = "${hardwareIdentities "calvin" [ "storage" "zfs" "hostId" ]}";

  programs.sway = {
    enable = true;
    wrapperFeatures.gtk = true;
    extraPackages = with pkgs; [
      swaylock
      swayidle
      wl-clipboard
      mako
      alacritty
      wofi
    ];
  };

  # Configure keymap in X11
  # services.xserver.layout = "us";
  # services.xserver.xkbOptions = "eurosign:e";

  # Enable CUPS to print documents.
  # services.printing.enable = true;

  # Enable sound.
  # sound.enable = true;
  # hardware.pulseaudio.enable = true;

  # Enable touchpad support (enabled default in most desktopManager).
  # services.xserver.libinput.enable = true;

  services.tailscale.enable = true;

  services.zfs = {
    autoScrub.enable = true;
  };
  services.openssh = {
    enable = true;
    settings = {
      PermitRootLogin = "no";
      PasswordAuthentication = true;
    };
    hostKeys =
      [
        {
          path = "/persist/etc/ssh/ssh_host_ed25519_key";
          type = "ed25519";
        }
        {
          path = "/persist/etc/ssh/ssh_host_rsa_key";
          type = "rsa";
          bits = 4096;
        }
      ];
  };

  environment.shells = with pkgs; [ zsh ];

  users = {
    defaultUserShell = pkgs.zsh;
    mutableUsers = false;
    users = {
      root = {
        openssh.authorizedKeys.keys = authorizedKeys;
        hashedPasswordFile = "/persist/etc/password/root";
      };

      y = {
        isNormalUser = true;
        extraGroups = [ "wheel" ];
        uid = 1000;
        openssh.authorizedKeys.keys = authorizedKeys;
        hashedPasswordFile = "/persist/etc/password/y";
      };

      nix = {
        group = "users-remote";
        uid = 1100;
        useDefaultShell = true;
        isNormalUser = true;
      };
    };

    groups.users-remote = { };
  };

  programs.mtr.enable = true;
  programs.gnupg.agent = {
    enable = true;
    enableSSHSupport = true;
  };

  # This value determines the NixOS release from which the default
  # settings for stateful data, like file locations and database versions
  # on your system were taken. It‘s perfectly fine and recommended to leave
  # this value at the release version of the first install of this system.
  # Before changing this value read the documentation for this option
  # (e.g. man configuration.nix or on https://nixos.org/nixos/options.html).
  system.stateVersion = "21.05"; # Did you read the comment?
}
