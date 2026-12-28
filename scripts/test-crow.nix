# Evaluate with: nix eval --impure --json --file scripts/test-crow.nix
let
  flake = builtins.getFlake (toString ../.);
  lib = flake.inputs.nixpkgs.lib;
  crow = flake.nixosConfigurations.crow;
  c = crow.config;
  recovery = (crow.extendModules {
    modules = [
      ({ lib, ... }: {
        # Public synthetic pin for evaluation only, never a provisioning value.
        boot.secureUnlock.rootVolumeKeyId = lib.mkForce (lib.concatStrings (lib.replicate 64 "0"));
        boot.secureUnlock.remoteUnlock.enable = lib.mkForce true;
        boot.secureUnlock.tpmUnlock.enable = lib.mkForce true;
      })
    ];
  }).config;
  failures = config: map (a: a.message) (builtins.filter (a: !a.assertion) config.assertions);
  guest = c.containers.crow-ai.config;
  tailscaleWriters = [
    "opencode-tailscale-serve"
    "opencode-tailscale-https"
    "opencode-container-tailscale-https"
    "deepseek-harness-tailscale"
    "hindsight-tailnet"
  ];
in
# A partial switch may restart any subset of Serve/Funnel writers.
assert lib.all (name:
  let unit = c.systemd.services.${name}; in
  lib.hasSuffix "/bin/tailscale wait --timeout=30s" unit.serviceConfig.ExecStartPre
  && lib.all (other:
    name == other
    || builtins.elem "${other}.service" unit.after
    || builtins.elem "${name}.service" c.systemd.services.${other}.after
  ) tailscaleWriters
) tailscaleWriters;
assert c.boot.lanzaboote.configurationLimit == 3;
assert failures c == [ ];
assert failures recovery == [ ];
assert c.disko.devices.disk.system.content.partitions.crypt.content.content.type == "lvm_pv";
assert c.disko.devices.lvm_vg.crow.lvs.root.size == "2199023255552B";
assert c.fileSystems."/".device == "/dev/crow/root";
assert map (s: s.device) c.swapDevices == [ "/dev/crow/swap" ];
assert c.boot.initrd.services.lvm.enable;
assert c.boot.initrd.systemd.services.crow-reset-root.after == [ "dev-mapper-crow\\x2droot.device" ];
# Keep the guest bounded and preserve host access under reclaim pressure.
assert c.systemd.services."container@crow-ai".serviceConfig.MemoryHigh == "48G";
assert c.systemd.services."container@crow-ai".serviceConfig.MemoryMax == "52G";
assert c.systemd.services."container@crow-ai".serviceConfig.MemorySwapMax == "4G";
assert c.systemd.slices.system.sliceConfig.MemoryMin == "256M";
assert c.systemd.slices.system.sliceConfig.MemoryLow == "512M";
assert c.systemd.services.sshd.serviceConfig.MemoryMin == "64M";
assert c.systemd.services.tailscaled.serviceConfig.MemoryMin == "64M";
assert c.systemd.services.systemd-networkd.serviceConfig.MemoryMin == "32M";
assert c.systemd.services.crow-network-recover.serviceConfig.TimeoutStartSec == "55s";
assert c.systemd.services.crow-network-recover.serviceConfig.ProtectSystem == "strict";
assert builtins.elem "timers.target" c.systemd.timers.crow-network-recover.wantedBy;
assert c.systemd.timers.crow-network-recover.timerConfig.OnUnitInactiveSec == "1min";
# Pareto uses its OpenAI-compatible streaming endpoint; reasoning stays disabled.
assert c.virtualisation.oci-containers.containers.hindsight.environment.HINDSIGHT_API_LLM_PROVIDER == "openai";
assert c.virtualisation.oci-containers.containers.hindsight.environment.HINDSIGHT_API_LLM_BASE_URL == "https://api.paretoinference.com/v1";
assert c.virtualisation.oci-containers.containers.hindsight.environment.HINDSIGHT_API_LLM_MODEL == "deepseek/deepseek-v4.1-flash";
assert c.virtualisation.oci-containers.containers.hindsight.environment.HINDSIGHT_API_LLM_REASONING_EFFORT == "none";
assert c.virtualisation.oci-containers.containers.hindsight.environment.HINDSIGHT_API_LLM_MAX_CONCURRENT == "1";
assert !(c.virtualisation.oci-containers.containers.hindsight.environment ? HINDSIGHT_API_LLM_API_KEY);
assert c.services.dedupit.enable;
assert c.services.dedupit.device == "/dev/mapper/crow-root";
assert c.systemd.services.dedupit.requires == [ "dev-mapper-crow\\x2droot.device" ];
assert lib.hasInfix "dedupit service" c.systemd.services.dedupit.serviceConfig.ExecStart;
assert lib.hasInfix "--mount-directory /run/dedupit/filesystem" c.systemd.services.dedupit.serviceConfig.ExecStart;
assert !(c.systemd.timers ? dedupit);
assert c.programs.adminCommands.commands ? dedupit-stats;
assert !c.users.users ? cody-ai;
assert guest.networking.hostName == "crow-ai";
assert guest.users.users.cody-ai.linger;
assert guest.systemd.user.services.deepseek-harness.unitConfig.ConditionUser == "cody-ai";
assert lib.hasInfix "--host 10.80.0.2 --port 3080" guest.systemd.user.services.deepseek-harness.serviceConfig.ExecStart;
assert lib.hasInfix "--trusted-host crow.little-moth.ts.net" guest.systemd.user.services.deepseek-harness.serviceConfig.ExecStart;
assert lib.hasInfix "deepseek-harness-hotfix.py" guest.systemd.user.services.deepseek-harness.serviceConfig.ExecStart;
assert c.systemd.sockets.deepseek-harness-proxy.socketConfig.ListenStream == "127.0.0.1:3080";
assert lib.hasInfix "--https=443 http://127.0.0.1:3080" c.systemd.services.deepseek-harness-tailscale.serviceConfig.ExecStart;
assert lib.hasInfix "tailscale funnel --yes --bg" c.systemd.services.deepseek-harness-tailscale.serviceConfig.ExecStart;
assert lib.hasInfix "tailscale funnel --https=443 off" c.systemd.services.deepseek-harness-tailscale.serviceConfig.ExecStop;
assert guest.virtualisation.docker.rootless.enable;
assert guest.virtualisation.docker.rootless.setSocketVariable;
assert !guest.virtualisation.docker.enable;
assert c.containers.crow-ai.enableTun;
assert builtins.elem "fuse" c.boot.kernelModules;
assert builtins.elem { node = "/dev/fuse"; modifier = "rwm"; } c.containers.crow-ai.allowedDevices;
assert c.containers.crow-ai.bindMounts."/dev/fuse".hostPath == "/dev/fuse";
assert !c.containers.crow-ai.bindMounts."/dev/fuse".isReadOnly;
assert guest.programs.fuse.enable;
assert guest.security.wrappers.fusermount3.setuid;
# CUSE servers need /dev/cuse and their created character devices mirrored
# into the guest; the existing USB mirror/layout service carries both.
assert builtins.elem "cuse" c.boot.kernelModules;
assert builtins.elem { node = "/dev/cuse"; modifier = "rwm"; } c.containers.crow-ai.allowedDevices;
assert c.containers.crow-ai.bindMounts."/dev/cuse".hostPath == "/dev/cuse";
assert !c.containers.crow-ai.bindMounts."/dev/cuse".isReadOnly;
assert lib.hasInfix "KERNEL==\"cuse\"" c.services.udev.extraRules;
assert lib.hasInfix "SUBSYSTEM==\"cuse\"" c.services.udev.extraRules;
# USB/IP clients need the host's vhci_hcd and writable control attributes in
# the guest; attached devices flow back through the normal USB device mirror.
assert builtins.elem "vhci-hcd" c.boot.kernelModules;
assert !c.containers.crow-ai.bindMounts."/sys/devices/platform/vhci_hcd.0".isReadOnly;
assert lib.hasInfix "vhci_hcd.0" c.services.udev.extraRules;
assert lib.any (line: lib.hasInfix "modprobe vhci-hcd" (builtins.readFile line))
  c.systemd.services."container@crow-ai".serviceConfig.ExecStartPre;
assert lib.any (package: lib.hasPrefix "usbip-" (package.name or "")) guest.environment.systemPackages;
assert c.containers.crow-ai.privateUsers == 1048576;
# mlock budget: the container boundary and the guest's managers/PAM must agree.
assert c.systemd.services."container@crow-ai".serviceConfig.LimitMEMLOCK == "16G";
assert guest.systemd.settings.Manager.DefaultLimitMEMLOCK == "16G";
assert guest.systemd.user.settings.Manager.DefaultLimitMEMLOCK == "16G";
assert guest.security.pam.loginLimits == [
  { domain = "cody-ai"; item = "memlock"; type = "soft"; value = "16777216"; }
  { domain = "cody-ai"; item = "memlock"; type = "hard"; value = "16777216"; }
];
assert !guest.users.users.cody-ai.autoSubUidGidRange;
assert guest.users.users.cody-ai.subUidRanges == [{ startUid = 100000; count = 65536; }];
assert guest.users.users.cody-ai.subGidRanges == [{ startGid = 100000; count = 65536; }];
assert guest.nix.enable && guest.nix.daemon.enable;
# Guest builds keep Nix's sandbox: crow-ai-unmask-proc clears nspawn's /proc
# overmounts before nix-daemon starts, so the kernel accepts the sandbox's
# fresh per-build proc mounts. Degrade, not fail, if that ever breaks.
assert guest.nix.settings.sandbox;
assert guest.nix.settings.sandbox-fallback;
assert guest.systemd.services.crow-ai-unmask-proc.before == [ "nix-daemon.service" ];
assert builtins.elem "multi-user.target" guest.systemd.services.crow-ai-unmask-proc.wantedBy;
assert lib.hasInfix "crow-ai-unmask-proc" guest.systemd.services.crow-ai-unmask-proc.serviceConfig.ExecStart;
assert builtins.elem "sockets.target" guest.systemd.sockets.nix-daemon.wantedBy;
# A host switch updates a running guest in place: the reload seeds the new
# closure into the private store, registers it with the guest's Nix daemon,
# and activates the guest system without restarting the container. Boundary
# changes (binds, network wiring, UID map) still require an explicit restart,
# and the reload refuses them instead of half-applying.
assert c.systemd.services."container@crow-ai".reloadIfChanged;
assert lib.hasInfix "crow-ai-reload"
  (builtins.elemAt c.systemd.services."container@crow-ai".serviceConfig.ExecReload 0);
assert lib.hasInfix "switch-to-configuration switch"
  (builtins.readFile (builtins.elemAt c.systemd.services."container@crow-ai".serviceConfig.ExecReload 0));
assert lib.hasInfix "nix-daemon.service"
  (builtins.readFile (builtins.elemAt c.systemd.services."container@crow-ai".serviceConfig.ExecReload 0));
assert lib.hasInfix "--bind=/var/lib/crow-ai/nix:/run/crow-private-nix:idmap"
  (builtins.readFile (builtins.elemAt c.systemd.services."container@crow-ai".serviceConfig.ExecReload 0));
assert c.systemd.services."container@crow-ai".serviceConfig.TimeoutStopSec == "5min";
# The launcher binds the empty sysfs seed into the guest so nested user
# namespaces (rootless Docker/runc) can mount their own sysfs instances.
assert lib.hasInfix "--bind-ro=/run/crow-ai-sysfs-seed:/run/host/sysfs-seed"
  (builtins.readFile c.systemd.services."container@crow-ai".serviceConfig.ExecStart);
assert lib.any (line: lib.hasInfix "crow-ai-sysfs-seed" (builtins.readFile line))
  c.systemd.services."container@crow-ai".serviceConfig.ExecStartPre;
# USB events are replayed at container start so the guest's raw /dev/bus/usb
# view (libusb access) starts complete without replugging devices.
assert lib.any (line: lib.hasInfix "udevadm trigger --subsystem-match=usb --action=add --wait" (builtins.readFile line))
  c.systemd.services."container@crow-ai".serviceConfig.ExecStartPre;
assert guest.systemd.user.services.docker.serviceConfig.Delegate;
assert lib.hasInfix "DOCKER_HOST=unix:///run/user/1001/docker.sock" guest.environment.etc."environment.d/61-docker.conf".text;
assert guest.security.sudo.enable;
assert !guest.security.wrappers.mount.enable;
assert !guest.security.wrappers.umount.enable;
assert guest.programs.adminCommands.commands ? usb-mount-help;
assert c.systemd.sockets.crow-ai-usb-mount.socketConfig.SocketUser == "crow-ai-usb";
assert c.systemd.sockets.crow-ai-usb-mount.socketConfig.SocketMode == "0600";
assert c.containers.crow-ai.bindMounts."/run/crow-ai-usb-mount".isReadOnly;
assert !(c.containers.crow-ai.bindMounts ? "/dev/usb-host");
assert c.containers.crow-ai.bindMounts."/dev/bus/usb".hostPath == "/dev/crow-ai-usb/bus/usb";
assert c.containers.crow-ai.bindMounts."/run/crow-ai-usb-devices".isReadOnly;
assert builtins.elem "multi-user.target" guest.systemd.services.crow-ai-usb-dev-layout.wantedBy;
assert builtins.any
  (rule:
  builtins.elem "cody-ai" rule.users &&
  builtins.any
    (command:
      command.command == "ALL" && builtins.elem "NOPASSWD" command.options
    )
    rule.commands
  )
  guest.security.sudo.extraRules;
assert c.containers.crow-ai.macvlans == [ ];
assert c.networking.nat.enable;
assert c.networking.nat.externalInterface == "tailscale0";
assert c.networking.nat.internalInterfaces == [ "ve-crow-ai" ];
assert builtins.elem "--network-ipvlan=wlp6s0" c.containers.crow-ai.extraFlags;
assert builtins.elem "--network-ipvlan=enp3s0" c.containers.crow-ai.extraFlags;
assert guest.systemd.network.networks."10-ethernet".matchConfig.Name == "iv-enp3s0";
assert guest.systemd.network.networks."10-ethernet".dhcpV4Config.ClientIdentifier == "duid";
assert guest.systemd.network.networks."10-ethernet".dhcpV4Config.RouteMetric < guest.systemd.network.networks."10-lan".dhcpV4Config.RouteMetric;
assert builtins.elem 2223 c.networking.firewall.interfaces.enp3s0.allowedTCPPorts;
assert guest.systemd.network.networks."10-lan".dhcpV4Config.ClientIdentifier == "duid";
assert c.containers.crow-ai.localAddress == "10.80.0.2";
assert c.systemd.network.networks."10-ai".address == [ "10.80.0.1/24" ];
assert guest.systemd.network.networks."10-ai".address == [ "10.80.0.2/24" ];
assert guest.systemd.network.networks."10-ai".linkConfig.RequiredForOnline == false;
assert c.networking.wireless.iwd.enable && !c.networking.wireless.enable && !c.networking.networkmanager.enable;
assert c.networking.wireless.iwd.settings.General.EnableNetworkConfiguration == false;
assert c.services.hardwareIdentities.templates."etc/systemd/network/10-crow-wifi.link".initrd;
assert lib.hasInfix "Name=wlp6s0" c.services.hardwareIdentities.templates."etc/systemd/network/10-crow-wifi.link".text;
assert c.sops.secrets.wifi.restartUnits == [ "iwd.service" ];
assert c.sops.useSystemdActivation;
# The OpenCode server stays on the host; agent tools run in crow-ai.
assert c.services.opencode.enable;
assert c.services.opencode.server.enable;
assert c.systemd.services ? opencode-server;
assert !(c.services.opencode.settings ? plugins);
assert c.programs.adminCommands.commands ? opencode-sandbox-enable;
assert c.programs.adminCommands.commands ? opencode-sandbox-disable;
assert lib.hasInfix "tcp://127.0.0.1:49375" c.systemd.services.opencode-tailscale-serve.serviceConfig.ExecStart;
assert c.sops.secrets.opencode-password.restartUnits == [ "opencode-server.service" "crow-ai-opencode-secrets.service" ];
# A second OpenCode server runs entirely inside crow-ai; the host relays it.
assert guest.services.opencode.enable;
assert guest.services.opencode.server.enable;
assert guest.services.opencode.server.user == "cody-ai";
assert guest.services.opencode.server.hostname == "10.80.0.2";
assert guest.services.opencode.server.passwordFile == "/run/opencode-secrets/opencode-password";
assert lib.hasInfix "{file:/run/opencode-secrets/strata-api-key}" guest.environment.etc."opencode/opencode.json".text;
assert c.systemd.services ? crow-ai-opencode-secrets;
assert c.systemd.services.crow-ai-opencode-secrets.before == [ "container@crow-ai.service" ];
assert c.containers.crow-ai.bindMounts."/run/opencode-secrets".hostPath == "/var/lib/crow-ai/opencode-secrets";
assert c.containers.crow-ai.bindMounts."/run/opencode-secrets".isReadOnly;
# Mount the plugin checkout, not ~/.config/opencode/plugins: that path is a
# farm of absolute symlinks into the checkout, and the targets do not exist
# inside the guest, so OpenCode cannot load any plugin.
assert c.containers.crow-ai.bindMounts."/run/opencode-plugins".hostPath == "/home/cody/p/opencode-plugins";
assert c.containers.crow-ai.bindMounts."/run/opencode-plugins".isReadOnly;
assert lib.hasInfix "10.80.0.2:49375" c.systemd.services.opencode-container-tailscale-https.serviceConfig.ExecStart;
assert lib.hasInfix "--https=8444" c.systemd.services.opencode-container-tailscale-https.serviceConfig.ExecStart;
# sys opencode-pair mints links through the running servers' pairing API;
# `opencode pair` rejects --server and only pairs the background service.
assert c.programs.adminCommands.commands ? opencode-pair;
assert lib.hasInfix "origin=http://127.0.0.1:49375" (builtins.readFile (builtins.head c.programs.adminCommands.commands.opencode-pair));
assert lib.hasInfix "origin=http://10.80.0.2:49375" (builtins.readFile (builtins.head c.programs.adminCommands.commands.opencode-pair));
assert lib.hasInfix "public=https://crow.little-moth.ts.net:8444" (builtins.readFile (builtins.head c.programs.adminCommands.commands.opencode-pair));
assert guest.systemd.network.networks."10-ai".routes == [{ Gateway = "10.80.0.1"; Destination = "100.64.0.0/10"; }];
assert guest.services.resolved.settings.Resolve.DNS == "10.80.0.1";
assert guest.services.resolved.settings.Resolve.Domains == "~little-moth.ts.net";
assert c.services.resolved.settings.Resolve.DNSStubListenerExtra == "10.80.0.1:53";
assert c.networking.firewall.interfaces."ve-crow-ai".allowedTCPPorts == [ 53 ];
assert c.networking.firewall.interfaces."ve-crow-ai".allowedUDPPorts == [ 53 ];
assert guest.systemd.network.wait-online.anyInterface;
assert c.systemd.services.opencode-server.serviceConfig.StateDirectory == [ "opencode" ];
assert c.programs.adminCommands.commands ? opencode-sandbox-check;
assert c.boot.secureUnlock.remoteUnlock.enable;
assert c.boot.secureUnlock.tpmUnlock.enable;
assert c.programs.adminCommands.commands ? setup-secure-boot;
assert c.programs.adminCommands.commands ? setup-luks-tpm-unlock;
assert c.environment.etc."sbctl/sbctl.conf".text == ''
  keydir: /persist/var/lib/sbctl/keys
  guid: /persist/var/lib/sbctl/GUID
'';
assert !(c.boot.initrd.secrets ? "/etc/credstore.encrypted/wifi");
assert recovery.boot.initrd.systemd.services.secure-unlock-wifi.serviceConfig.LoadCredentialEncrypted == [ "wifi:/.extra/global_credentials/wifi.cred" ];
assert lib.hasInfix "/libexec/iwd" recovery.boot.initrd.systemd.services.secure-unlock-wifi.serviceConfig.ExecStart;
assert !(recovery.systemd.services ? secure-unlock-wifi);
assert recovery.boot.initrd.systemd.network.networks."20-wifi".networkConfig.DHCP == "ipv4";
# Restic backups target the TrueNAS REST server. The repository password and
# the REST-server basic-auth password exist only as TPM-sealed ciphertext on
# Crow; the endpoint URL and username are SOPS-encrypted.
assert c.services.restic.backups ? truenas;
assert c.services.restic.backups.truenas.paths == [ "/persist" "/home" ];
assert c.services.restic.backups.truenas.passwordFile == "/run/restic-backup-credentials/restic-password";
assert c.services.restic.backups.truenas.repositoryFile == "/run/restic-backup-credentials/repository";
assert c.services.restic.backups.truenas.initialize;
assert c.services.restic.backups.truenas.extraBackupArgs == [ "--tag plan:crow" "--tag created-by:crow" "--retry-lock 30m" ];
# Retention is a separate weekly host-scoped prune-only job so its exclusive
# lock never blocks the nightly backup windows of this or other hosts.
assert c.services.restic.backups.truenas.pruneOpts == [ ];
assert c.services.restic.backups ? truenas-prune;
assert !(c.services.restic.backups."truenas-prune".paths != null && c.services.restic.backups."truenas-prune".paths != [ ]);
assert lib.head c.services.restic.backups."truenas-prune".pruneOpts == "--retry-lock 60m";
assert builtins.elem "--host crow" c.services.restic.backups."truenas-prune".pruneOpts;
assert c.systemd.timers."restic-backups-truenas-prune".timerConfig.OnCalendar == "Sun *-*-* 04:30:00";
assert c.systemd.timers."restic-backups-truenas-prune".timerConfig.Persistent;
assert builtins.elem "restic-backup-credentials.service" c.systemd.services."restic-backups-truenas-prune".requires;
assert c.systemd.services."restic-backups-truenas-prune".unitConfig.ConditionPathExists == c.systemd.services.restic-backup-credentials.unitConfig.ConditionPathExists;
assert lib.any (p: p.name == "restic-truenas-prune") c.environment.systemPackages;
assert builtins.elem "/persist/credstore.encrypted" c.services.restic.backups.truenas.exclude;
assert builtins.elem "/persist/var/lib/postgresql" c.services.restic.backups.truenas.exclude;
assert c.systemd.timers."restic-backups-truenas".timerConfig.OnCalendar == "02:30";
assert c.systemd.timers."restic-backups-truenas".timerConfig.Persistent;
assert builtins.elem "restic-backup-credentials.service" c.systemd.services."restic-backups-truenas".after;
assert builtins.elem "postgresqlBackup.service" c.systemd.services."restic-backups-truenas".after;
assert builtins.elem "restic-backup-credentials.service" c.systemd.services."restic-backups-truenas".requires;
assert c.systemd.services.restic-backup-credentials.serviceConfig.LoadCredentialEncrypted == [
  "restic-password:/persist/credstore.encrypted/restic-password"
  "rest-server-password:/persist/credstore.encrypted/rest-server-password"
];
assert builtins.elem "restic-repository-endpoint:${c.sops.secrets.restic-repository-endpoint.path}"
  c.systemd.services.restic-backup-credentials.serviceConfig.LoadCredential;
assert builtins.elem "sops-nix.service" c.systemd.services.restic-backup-credentials.after;
assert builtins.elem "multi-user.target" c.systemd.services.restic-backup-credentials.wantedBy;
assert c.systemd.services.restic-backup-credentials.unitConfig.ConditionSecurity == "uefi-secureboot";
assert c.systemd.services.restic-backup-credentials.unitConfig.ConditionPathExists == [
  "/persist/credstore.encrypted/restic-password"
  "/persist/credstore.encrypted/rest-server-password"
];
assert c.systemd.services."restic-backups-truenas".unitConfig.ConditionPathExists == [
  "/persist/credstore.encrypted/restic-password"
  "/persist/credstore.encrypted/rest-server-password"
];
assert lib.hasInfix "crow-backup-keys" c.systemd.services.restic-backup-credentials.serviceConfig.ExecStart;
assert c.programs.adminCommands.commands ? setup-backup-keys;
assert c.programs.adminCommands.commands ? backup-now;
assert lib.hasSuffix "backup-secrets.yaml" (toString c.sops.secrets.restic-repository-endpoint.sopsFile);
assert lib.any (p: p.name == "restic-truenas") c.environment.systemPackages;
{
  encryptedLvm = true;
  separateSwap = true;
  noHostAiAccount = true;
  rootlessDocker = true;
  remappedRoot = true;
  privateNixDaemon = true;
  usbMountBroker = true;
  usbipClient = true;
  deepseekHarness = true;
  fuse = true;
  cuse = true;
  routedContainer = true;
  opencodeHostServer = true;
  opencodeSandbox = true;
  opencodeContainerServer = true;
  opencodePairCommand = true;
  sopsIwd = true;
  sealedIwdRecovery = true;
  stagedProvisioning = true;
  resticTruenasBackup = true;
  tpmSealedBackupKeys = true;
}
