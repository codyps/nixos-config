{ config, lib, pkgs, ... }:
let
  user = "cody-ai";
  home = "/home/${user}";
  inherit (import ../../nixos/ssh-auth.nix) authorizedKeys;
  localPaths = map (path: "${home}/${path}") [
    ".local/share/mbx/bin"
    ".local/bin"
    ".local/share/python-default/bin"
    ".cargo/bin"
    ".npm-global/bin"
    ".bun/bin"
    ".local/share/pnpm"
    ".vite-plus/bin"
    ".local/share/vite-plus/bin"
    "go/bin"
    ".deno/bin"
    ".dotnet/tools"
    ".nix-profile/bin"
    ".local/state/nix/profile/bin"
  ];
  toolPath = lib.concatStringsSep ":" (localPaths ++ [
    "/etc/profiles/per-user/${user}/bin"
    "/run/current-system/sw/bin"
    "/usr/local/bin"
    "/usr/bin"
    "/bin"
  ]);
  codingEnvironment = config.programs.caTrust.environment // {
    # nspawn assembles /sys from bind mounts. perf's mount autodetection picks
    # /sys/block as the root otherwise, hiding all hardware/software events.
    SYSFS_PATH = "/sys";
    NPM_CONFIG_PREFIX = "${home}/.npm-global";
    BUN_INSTALL = "${home}/.bun";
    PNPM_HOME = "${home}/.local/share/pnpm";
    CODEX_HOME = "${home}/.codex";
    HERMES_HOME = "${home}/.hermes";
  };
  codex = pkgs.writeShellScriptBin "codex" (''
    export CODEX_HOME=${home}/.codex
    systemctl=${pkgs.systemd}/bin/systemctl
  '' + builtins.readFile ./codex-cli.sh);
  supervisor = pkgs.writeShellScript "ai-container-codex" (''
    export PATH=${lib.escapeShellArg toolPath}
    mkdir -p ${home}/workspaces
  '' + builtins.readFile ./codex-service.sh);
  codexStorage = "${pkgs.python3}/bin/python3 ${./codex-storage.py} ${home}/.codex";
  updateCodex = pkgs.writeShellScript "ai-container-codex-update" (''
    export PATH=${lib.escapeShellArg toolPath}
  '' + builtins.readFile ./codex-update.sh);
  installHermes = pkgs.writeShellApplication {
    name = "install-hermes";
    runtimeInputs = [ pkgs.curl pkgs.bash ];
    text = ''
      installer=$(mktemp)
      trap 'rm -f "$installer"' EXIT
      curl --fail --silent --show-error --location --proto '=https' --tlsv1.2 \
        https://hermes-agent.nousresearch.com/install.sh -o "$installer"
      bash "$installer" "$@"
    '';
  };
in
{
  programs.adminCommands.commands.install-hermes = [ "${installHermes}/bin/install-hermes" ];
  programs.adminCommands.commands.codex-storage-status = [ "${pkgs.python3}/bin/python3" "${./codex-storage.py}" "${home}/.codex" ];
  programs.adminCommands.commands.update-codex = [ "${pkgs.systemd}/bin/systemctl" "--user" "start" "codex-ai-update.service" ];
  programs.adminCommands.commands.restart-codex = [ "${pkgs.systemd}/bin/systemctl" "--user" "reload" "codex-ai.service" ];
  imports = [ ../../modules/admin-commands.nix ../../modules/terminfo.nix ./ai-user-config.nix ./ai-git.nix ./ai-rust.nix ../git-gh-credentials.nix ../remote-ai.nix ];
  system.stateVersion = "26.05";
  time.timeZone = "America/New_York";
  documentation.enable = false;
  networking.useHostResolvConf = false;
  networking.useDHCP = false;
  systemd.network.enable = true;
  services.resolved.enable = true;
  services.avahi = {
    enable = true;
    settings.publish = {
      disable-publishing = false;
      publish-addresses = true;
    };
    openFirewall = true;
  };
  networking.firewall.enable = true;
  services.openssh = {
    enable = true;
    startWhenNeeded = false;
    settings = {
      PasswordAuthentication = false;
      KbdInteractiveAuthentication = false;
      PermitRootLogin = "no";
      AllowUsers = [ user ];
    };
  };

  users.groups.${user}.gid = 993;
  users.users.${user} = {
    isNormalUser = true;
    uid = 1001;
    group = user;
    inherit home;
    homeMode = "0700";
    hashedPassword = "!";
    shell = pkgs.bashInteractive;
    linger = true;
    openssh.authorizedKeys.keys = authorizedKeys;
  };
  security.sudo.enable = false;
  services.dbus.enable = true;
  programs.nix-ld.enable = true;
  nix.settings.experimental-features = [ "nix-command" "flakes" ];
  # This is a flake-only container, so do not create channel state or add the
  # absent root channels profile to NIX_PATH; Nix warns about it on every
  # lookup (for example under `nix run`). Login shells get NIX_PATH from
  # nix.nixPath, which overrides nix.conf; non-login commands and the daemon
  # use the same entry from nix.conf.
  nix.channel.enable = false;
  nix.nixPath = [ "nixpkgs=${config.nixpkgs.flake.source}" ];
  # Containers do not inherit nixosSystem's nixpkgs registry/NIX_PATH pin.
  # Make both nix-shell -p and nixpkgs# references use our existing sources.
  nixpkgs.flake.source = builtins.path { path = pkgs.path; name = "source"; };
  # Legacy shells should resolve locally without fetching the flake registry.
  nix.settings.nix-path = [ "nixpkgs=${config.nixpkgs.flake.source}" ];

  programs.atuin = {
    enable = true;
    enableBashIntegration = true;
    flags = [ "--disable-up-arrow" ];
    daemon.enable = true;
    settings = lib.recursiveUpdate
      (builtins.fromTOML (builtins.readFile ../../config/.config/atuin/config.toml))
      {
        daemon = {
          systemd_socket = true;
          socket_path = "$XDG_RUNTIME_DIR/atuin/atuin.sock";
        };
      };
  };
  programs.direnv = {
    enable = true;
    enableBashIntegration = true;
    nix-direnv.enable = true;
  };

  environment.systemPackages = (with pkgs; [
    bashInteractive
    coreutils
    curl
    wget
    git
    gh
    gcc
    gnumake
    cmake
    (pkgs.callPackage ./ai-bubblewrap.nix { })
    # Expose bazelisk through wrappers only. The package also installs a Go
    # `sha256sum` release helper in its bin directory; linked directly it wins
    # the profile collision against coreutils (which is priority 10) and
    # replaces GNU sha256sum with one that cannot read stdin or take options.
    # Remote installers such as T3 Code's `sha256sum < archive` then fail with
    # a checksum mismatch.
    (writeShellScriptBin "bazelisk" ''exec ${bazelisk}/bin/bazelisk "$@"'')
    (writeShellScriptBin "bazel" ''exec ${bazelisk}/bin/bazelisk "$@"'')
    pkg-config
    rustup
    mbx
    nodejs
    bun
    uv
    pnpm
    python3
    (lib.lowPrio python311)
    ripgrep
    jq
    ffmpeg-headless
    xz
    unzip
    zip
    file
    which
    procps
    # CPU, heap, syscall, and process/I/O profiling for AI development tasks.
    perf
    valgrind
    heaptrack
    gdb
    strace
    sysstat
    htop
    ncdu
    smem
    time
    hyperfine
    flamegraph
    findutils
    gnugrep
    gnused
    gawk
    gnutar
    gzip
    openssh
    tmux
    neovim
  ]) ++ [ codex installHermes ];
  environment.sessionVariables = codingEnvironment;
  environment.extraInit = ''
    export PATH=${lib.escapeShellArg toolPath}:"$PATH"
  '';
  # User services (including Hermes-generated units) must work without a login.
  environment.etc."environment.d/60-ai.conf".text =
    lib.concatStringsSep "\n" (lib.mapAttrsToList (name: value: "${name}=${builtins.toJSON (toString value)}")
      (codingEnvironment // {
        PATH = toolPath;
        inherit (config.environment.variables) ATUIN_CONFIG_DIR DIRENV_CONFIG;
      }));
  systemd.tmpfiles.rules = [
    "d ${home}/workspaces 0700 ${user} ${user} -"
    "d ${home}/.codex 0700 ${user} ${user} -"
    # Hermes-generated units may omit the Nix profile from their PATH.
    "L+ /usr/local/bin - - - - /run/current-system/sw/bin"
    "L+ /bin/bash - - - - ${pkgs.bashInteractive}/bin/bash"
    "L+ /bin/kill - - - - ${pkgs.coreutils}/bin/kill"
  ] ++ map (command: "L+ /usr/bin/${command} - - - - /run/current-system/sw/bin/${command}") [
    "bash"
    "python"
    "python3"
    "node"
    "git"
    "curl"
    "systemctl"
    "loginctl"
  ];
  systemd.user.services.ai-python = {
    description = "Writable default Python environment";
    wantedBy = [ "default.target" ];
    before = [ "codex-ai.service" ];
    unitConfig.ConditionUser = user;
    serviceConfig = { Type = "oneshot"; RemainAfterExit = true; };
    script = ''
      if [ ! -x ${home}/.local/share/python-default/bin/python ]; then
        # --clear also repairs a venv whose interpreter symlink dangles
        # after the system python's store path changed; without it, venv
        # fails on the broken existing environment. Packages pip-installed
        # into it are lost together with the interpreter they were built
        # for, which is the only recovery in that state anyway.
        ${pkgs.python3}/bin/python3 -m venv --clear ${home}/.local/share/python-default
      fi
    '';
  };
  systemd.user.services.codex-ai = {
    description = "Self-managed Codex in the AI container";
    # A switch must not terminate the daemon's active turns. Lifecycle updates
    # are handled by Codex; supervisor changes take effect at the next start.
    restartIfChanged = false;
    wantedBy = [ "default.target" ];
    after = [ "ai-python.service" ];
    unitConfig.ConditionUser = user;
    environment = codingEnvironment;
    serviceConfig = {
      # Avoid repeatedly initializing SQLite on a full filesystem. Waiting here
      # leaves the actual app-server process directly supervised by systemd.
      ExecStartPre = "${codexStorage} --min-free-gib 2 --wait";
      TimeoutStartSec = "infinity";
      ExecStart = "${supervisor} foreground";
      # SIGHUP is Codex's graceful-only drain: repeated requests never force
      # termination. New turns are rejected while existing turns finish.
      # Successful starts do not reset systemd's restart counter. Give each
      # intentional drain the short initial delay, even after prior updates.
      ExecReload = [
        "${pkgs.systemd}/bin/systemctl --user reset-failed %n"
        "${pkgs.coreutils}/bin/kill -HUP $MAINPID"
      ];
      WorkingDirectory = home;
      Restart = "always";
      # Keep the first retry fast for upgrades, then back off on repeated failures.
      RestartSec = 2;
      RestartSteps = 6;
      RestartMaxDelaySec = "5min";
      KillMode = "mixed";
      KillSignal = "SIGHUP";
      TimeoutStopSec = "infinity";
      UMask = "0077";
      TasksMax = "infinity";
    };
  };
  systemd.user.services.codex-ai-update = {
    description = "Update Codex packages and request a graceful drain";
    unitConfig.ConditionUser = user;
    environment = codingEnvironment;
    serviceConfig = {
      Type = "oneshot";
      # Exit 1 skips this update; the hourly timer retries after space returns.
      ExecCondition = "${codexStorage} --min-free-gib 10";
      ExecStart = updateCodex;
      UMask = "0077";
      TimeoutStartSec = "30min";
    };
  };
  # Codex invalidates remote control when its authenticated session changes.
  # --remote-control only covers startup; reconcile via RPC without touching
  # the server lifecycle or introducing a native detached daemon/updater.
  systemd.user.services.codex-ai-remote-control = {
    description = "Restore Codex remote control on the running server";
    after = [ "codex-ai.service" ];
    unitConfig.ConditionUser = user;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3.withPackages (p: [ p.websockets ])}/bin/python3 ${./codex-remote-control.py} ${home}/.codex/app-server-control/app-server-control.sock";
      TimeoutStartSec = "45s";
      UMask = "0077";
    };
  };
  systemd.user.timers.codex-ai-remote-control = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnStartupSec = "30s";
      OnUnitActiveSec = "1min";
      AccuracySec = "5s";
    };
  };
  # This is an early warning, not a quota or automatic deletion policy.
  systemd.user.services.codex-ai-storage = {
    description = "Check Codex filesystem headroom";
    unitConfig.ConditionUser = user;
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${codexStorage} --min-free-gib 40";
      UMask = "0077";
    };
  };
  systemd.user.timers.codex-ai-storage = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnStartupSec = "30s";
      OnUnitActiveSec = "1min";
      AccuracySec = "5s";
    };
  };
  systemd.user.timers.codex-ai-update = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnStartupSec = "5min";
      OnUnitActiveSec = "1h";
      RandomizedDelaySec = "2min";
    };
  };
  # The container is the common boundary. Do not hide its own user manager or
  # create separate mount/PID namespaces for agent tasks and SSH sessions.
  systemd.user.settings.Manager.DefaultTasksMax = "infinity";
}
