{ config, lib, pkgs, hardwareIdentities, ... }:
let
  # Guest root's host-side identity. USB/IP's vhci_hcd attributes are root-only
  # on the host, so hand them to this ID for `sudo usbip attach` in the guest.
  uidBase = config.containers.crow-ai.privateUsers;
  vhciAttributes = pkgs.writeShellScript "crow-ai-vhci-attributes" ''
    set -eu
    for attribute in attach detach; do
      path=/sys/devices/platform/vhci_hcd.0/"$attribute"
      if [ -e "$path" ]; then
        ${pkgs.coreutils}/bin/chown ${toString uidBase}:${toString uidBase} -- "$path"
        ${pkgs.coreutils}/bin/chmod 0200 -- "$path"
      fi
    done
  '';
  # Host udev mirrors USB nodes and CUSE character devices into a directory
  # shared with the guest.
  deviceNode = pkgs.writeShellScript "crow-ai-device" ''
    set -eu
    case "$DEVNAME" in
      /dev/*) node="/dev/crow-ai-usb/''${DEVNAME#/dev/}" ;;
      *) exit 0 ;;
    esac
    if [ "$ACTION" = remove ]; then
      ${pkgs.coreutils}/bin/rm -f -- "$node"
      exit 0
    fi
    ${pkgs.coreutils}/bin/mkdir -p -- "$(${pkgs.coreutils}/bin/dirname "$node")"
    kind=c
    if [ "$SUBSYSTEM" = block ]; then kind=b; fi
    ${pkgs.coreutils}/bin/rm -f -- "$node"
    ${pkgs.coreutils}/bin/mknod -m 0600 -- "$node" "$kind" "$MAJOR" "$MINOR"
    # Translate the AI user's IDs into the host namespace.
    ${pkgs.coreutils}/bin/chown ${toString (config.containers.crow-ai.privateUsers + 1001)}:${toString (config.containers.crow-ai.privateUsers + 993)} -- "$node"
  '';
in
{
  imports = [ ./ai-container-runtime.nix ./usb-mounts.nix ];
  # These controls are host-wide, not namespaced. Allow per-process profiling
  # (including kernel time) and debugger attachment to same-UID dumpable tasks.
  # System-wide perf and tracing other users still require privileges.
  boot.kernel.sysctl = {
    "kernel.perf_event_paranoid" = 1;
    "kernel.yama.ptrace_scope" = 0;
  };
  # The guest cannot load the host kernel modules needed by nested Docker, FUSE,
  # CUSE, or USB/IP. Register USB disk majors before systemd resolves the device
  # allowlist. vhci-hcd backs USB/IP client attachments. The guest shares this
  # kernel, so the virtual host controller is created here; its devices appear
  # through the same udev mirror as locally connected hardware.
  boot.kernelModules = [ "overlay" "bridge" "veth" "br_netfilter" "xt_nat" "ip_tables" "iptable_nat" "fuse" "cuse" "usb_storage" "uas" "sd_mod" "vhci-hcd" ];

  # Primary AI environment; no AI account or sandbox is created on the host.
  # /var/lib is persisted on Crow's encrypted /persist filesystem.
  services.hardwareIdentities.templates."containers/warbler-ai/90-hardware.conf".text = ''
    [Link]
    MACAddress=${hardwareIdentities "warbler" [ "network" "containers" "warbler-ai" "interfaces" "mv-eno1" "macAddress" ]}
  '';
  # Do not name the container "ai": systemd-machined exposes every registered
  # machine name as an authoritative DNS domain, so a machine named "ai" makes
  # lookups such as z.ai and api.z.ai return NXDOMAIN. Keep the machine name
  # distinct from every real TLD.
  # Keep the directory stable so the running guest sees hotplug updates.
  systemd.tmpfiles.rules = [
    "d /dev/crow-ai-usb 0755 root root -"
    "d /dev/crow-ai-usb/bus/usb 0755 root root -"
  ];
  services.udev.extraRules = ''
    # The guest's remapped user cannot use the host's kvm group permissions.
    ACTION=="add|change", SUBSYSTEM=="misc", KERNEL=="kvm", RUN+="${pkgs.acl}/bin/setfacl -m u:${toString (config.containers.crow-ai.privateUsers + 1001)}:rw /dev/kvm"
    # CUSE servers may run as cody-ai or guest root; /dev/cuse is root-only on
    # the host.
    ACTION=="add|change", SUBSYSTEM=="misc", KERNEL=="cuse", RUN+="${pkgs.acl}/bin/setfacl -m u:${toString (config.containers.crow-ai.privateUsers + 1001)}:rw,u:${toString config.containers.crow-ai.privateUsers}:rw /dev/cuse"
    ACTION=="add|change", SUBSYSTEMS=="usb", ENV{MAJOR}!="", ENV{CROW_AI_USB}="1", RUN+="${deviceNode}"
    ACTION=="remove", ENV{CROW_AI_USB}=="1", RUN+="${deviceNode}"
    # CUSE creates a new character device per server. Mirror it like a USB
    # node so the guest layout service links it to the requested /dev name.
    ACTION=="add|change", SUBSYSTEM=="cuse", ENV{MAJOR}!="", RUN+="${deviceNode}"
    ACTION=="remove", SUBSYSTEM=="cuse", RUN+="${deviceNode}"
    # vhci_hcd is a platform device; its write-only attach/detach attributes
    # must belong to the guest's root for USB/IP client attachments.
    ACTION=="add|change", SUBSYSTEM=="platform", KERNEL=="vhci_hcd.0", RUN+="${vhciAttributes}"
  '';
  containers.crow-ai = {
    bindMounts."/run/hardware-identities" = {
      hostPath = "${config.services.hardwareIdentities.stateDirectory}/current/containers/warbler-ai";
      isReadOnly = true;
    };
    autoStart = true;
    restartIfChanged = false;
    ephemeral = false;
    # RootlessKit uses a TUN interface inside its user/network namespace.
    enableTun = true;
    # USB spans many device majors; only USB nodes are mirrored into the guest.
    # /dev/fuse needs "m": nspawn creates the node inside the container,
    # under this unit's device cgroup filter.
    allowedDevices = [
      { node = "/dev/kvm"; modifier = "rw"; }
      { node = "/dev/fuse"; modifier = "rwm"; }
      { node = "/dev/cuse"; modifier = "rwm"; }
      { node = "char-*"; modifier = "rw"; }
      { node = "block-*"; modifier = "rw"; }
    ];
    bindMounts."/run/crow-ai-usb-devices" = {
      hostPath = "/dev/crow-ai-usb";
      isReadOnly = true;
    };
    bindMounts."/dev/bus/usb" = {
      hostPath = "/dev/crow-ai-usb/bus/usb";
      isReadOnly = true;
    };
    # USB/IP's control attributes live in sysfs. nspawn normally exposes /sys
    # read-only; this subtree must stay writable for `sudo usbip attach` and
    # `sudo usbip detach`. Ownership is set by the udev rule above, and
    # attached devices are mirrored back through /dev/bus/usb.
    bindMounts."/sys/devices/platform/vhci_hcd.0" = {
      hostPath = "/sys/devices/platform/vhci_hcd.0";
      isReadOnly = false;
    };
    bindMounts."/dev/fuse" = {
      hostPath = "/dev/fuse";
      isReadOnly = false;
    };
    # CUSE servers open this host misc device; created CUSE devices arrive
    # through the mirror instead of a static path.
    bindMounts."/dev/cuse" = {
      hostPath = "/dev/cuse";
      isReadOnly = false;
    };
    bindMounts."/dev/kvm" = {
      hostPath = "/dev/kvm";
      isReadOnly = false;
    };
    # nspawn otherwise filters perf_event_open; explicitly permit debugging
    # syscalls too.
    extraFlags = [
      "--network-ipvlan=wlp6s0"
      "--network-ipvlan=enp3s0"
      "--system-call-filter=perf_event_open"
      "--system-call-filter=ptrace"
      "--system-call-filter=process_vm_readv"
      "--system-call-filter=process_vm_writev"
    ];
    # Replace nspawn's small tmpfs with private, disk-backed scratch space.
    bindMounts."/tmp" = {
      hostPath = "/var/lib/crow-ai/tmp";
      isReadOnly = false;
    };
    privateNetwork = true;
    localAddress = "10.80.0.2";
    hostAddress = "10.80.0.1";
    config = {
      imports = [ ../../nixos-modules/ai-container ];
      networking.hostName = "crow-ai";
      systemd.services.crow-ai-usb-dev-layout = {
        description = "Expose mirrored USB and CUSE devices at their normal guest /dev paths";
        wantedBy = [ "multi-user.target" ];
        serviceConfig = {
          ExecStartPre = "${pkgs.python3}/bin/python3 -E -s ${./usb-dev-layout.py} --once";
          ExecStart = "${pkgs.python3}/bin/python3 -E -s ${./usb-dev-layout.py}";
          RuntimeDirectory = "crow-ai-usb-layout";
          RuntimeDirectoryPreserve = "yes";
          UMask = "0077";
          NoNewPrivileges = true;
          Restart = "on-failure";
          RestartSec = 1;
        };
      };
      # Sudo administers the guest within its remapped user namespace.
      security.sudo = {
        enable = lib.mkForce true;
        extraRules = [{
          users = [ "cody-ai" ];
          commands = [{ command = "ALL"; options = [ "NOPASSWD" ]; }];
        }];
      };
      # Keep model weights and working sets resident instead of swapping.
      # nspawn gives the guest 8 MiB by default, so the container boundary
      # raises RLIMIT_MEMLOCK as well. PAM covers SSH/sudo logins, while the
      # managers cover user services and everything they start.
      systemd.settings.Manager.DefaultLimitMEMLOCK = "16G";
      systemd.user.settings.Manager.DefaultLimitMEMLOCK = "16G";
      security.pam.loginLimits = [
        { domain = "cody-ai"; item = "memlock"; type = "soft"; value = "16777216"; }
        { domain = "cody-ai"; item = "memlock"; type = "hard"; value = "16777216"; }
      ];
      systemd.user.services.deepseek-harness = {
        description = "DeepSeek Harness WebUI";
        wantedBy = [ "default.target" ];
        unitConfig.ConditionUser = "cody-ai";
        path = [ pkgs.nodejs pkgs.git pkgs.bash pkgs.coreutils ];
        environment = {
          HOME = "/home/cody-ai";
          DSH_HOME = "/home/cody-ai/.dsh";
          PATH = lib.mkForce "/home/cody-ai/.local/bin:/home/cody-ai/.npm-global/bin:/home/cody-ai/.cargo/bin:/etc/profiles/per-user/cody-ai/bin:/run/current-system/sw/bin";
        };
        serviceConfig = {
          WorkingDirectory = "/home/cody-ai";
          # The native loader rejects Nixpkgs' Node build. Use the upstream
          # Node binary through nix-ld; pin both npm packages across restarts.
          ExecStart = "${pkgs.nodejs}/bin/npx --yes --package=node@24.15.0 --package=@deepseek-ai/dsh@0.2.2-rc.1 --call '${pkgs.python3}/bin/python3 ${./deepseek-harness-hotfix.py} && exec dsh web --no-open --host 10.80.0.2 --port 3080 --public-url https://crow.little-moth.ts.net/ --trusted-host crow.little-moth.ts.net'";
          Restart = "on-failure";
          RestartSec = 10;
          UMask = "0077";
        };
      };
      programs.fuse.enable = true;
      virtualisation.docker.rootless = {
        enable = true;
        setSocketVariable = true;
      };
      # Also expose the socket to lingering user services, including Codex.
      environment.etc."environment.d/61-docker.conf".text = ''
        DOCKER_HOST=unix:///run/user/1001/docker.sock
      '';
      environment.etc."systemd/network/10-lan.network.d/90-hardware.conf".source = "/run/hardware-identities/90-hardware.conf";
      # L2 ipvlan shares the Wi-Fi station MAC and receives LAN broadcasts.
      systemd.network.networks."10-lan" = {
        matchConfig.Name = "iv-wlp6s0";
        networkConfig = { DHCP = "yes"; IPv6AcceptRA = true; };
        # Distinguish the guest's lease from the host despite their shared MAC.
        dhcpV4Config = {
          ClientIdentifier = "duid";
          SendHostname = true;
          # The ipvlan cannot receive unicast offers before it has an address.
          RequestBroadcast = true;
          RouteMetric = 600;
        };
        ipv6AcceptRAConfig.RouteMetric = 600;
        linkConfig.RequiredForOnline = "routable";
      };
      # Share the wired port without assigning a new hardware identity.
      systemd.network.networks."10-ethernet" = {
        matchConfig.Name = "iv-enp3s0";
        networkConfig = { DHCP = "yes"; IPv6AcceptRA = true; };
        dhcpV4Config = {
          ClientIdentifier = "duid";
          SendHostname = true;
          RequestBroadcast = true;
          RouteMetric = 100;
        };
        ipv6AcceptRAConfig.RouteMetric = 100;
        linkConfig.RequiredForOnline = false;
      };
      systemd.network.networks."10-ai" = {
        matchConfig.Name = "eth0";
        address = [ "10.80.0.2/24" ];
        networkConfig = { DHCP = "no"; IPv6AcceptRA = false; LinkLocalAddressing = "no"; };
        linkConfig.RequiredForOnline = false;
      };
      nixpkgs.pkgs = pkgs;
      # Built from the host kernel sources so the userspace side matches the
      # shared vhci_hcd/usbip kernel modules.
      environment.systemPackages = [ config.boot.kernelPackages.usbip ];
      # Allow all ports on the private link used by Tailscale's subnet route.
      networking.firewall.trustedInterfaces = [ "eth0" ];
    };
  };
  systemd.services."container@crow-ai" = {
    # Activate guest changes in place; container boundary changes need a restart.
    reloadIfChanged = true;
    unitConfig.RequiresMountsFor = [ "/var/lib/nixos-containers" ];
    # The guest cannot raise its hard limit above the container's; keep this
    # equal to the guest's DefaultLimitMEMLOCK.
    serviceConfig.LimitMEMLOCK = "16G";
    # Stop the old "ai" instance before the renamed unit starts so its state is
    # no longer in use when preStart moves it.
    conflicts = [ "container@ai.service" ];
    preStart = ''
      # USB/IP control attributes may predate the udev rule after a rebuild,
      # and a module reload resets their ownership. Ensure vhci_hcd exists and
      # is writable from the guest before nspawn binds the subtree.
      ${pkgs.kmod}/bin/modprobe vhci-hcd
      ${vhciAttributes}
      # CUSE's host-only /dev/cuse may not have received its ACL yet.
      ${pkgs.kmod}/bin/modprobe cuse
      # Preserve the old container state while renaming it away from the "ai"
      # machine name. Refuse to start a second copy if the old unit is live.
      if [ -d /var/lib/nixos-containers/ai ] && [ ! -e /var/lib/nixos-containers/crow-ai ]; then
        if ${pkgs.systemd}/bin/systemctl is-active --quiet container@ai.service; then
          echo "container@ai.service is still running; stop it before migrating state" >&2
          exit 1
        fi
        ${pkgs.coreutils}/bin/mv /var/lib/nixos-containers/ai /var/lib/nixos-containers/crow-ai
      fi
      # Keep container scratch private to the container boundary.
      ${pkgs.coreutils}/bin/install -d -m 0700 /var/lib/crow-ai
      ${pkgs.coreutils}/bin/install -d -m 1777 /var/lib/crow-ai/tmp
      # Inherited by new files: no data COW, checksums, or compression. Scope
      # this to disposable scratch; Btrfs mount tuning would affect the host.
      if [ "$(${pkgs.util-linux}/bin/findmnt -n -o FSTYPE -T /var/lib/crow-ai/tmp)" = btrfs ]; then
        ${pkgs.e2fsprogs}/bin/chattr +C /var/lib/crow-ai/tmp
      fi
      # Replay USB device events so the udev mirror starts complete. Rules
      # only run on events: devices enumerated before the mirror rule first
      # loaded (rule deployed mid-boot, or the mirror directory recreated)
      # would otherwise stay invisible to the guest's raw /dev/bus/usb view
      # and libusb-style access until replugged. The same events fire during
      # normal boot coldplug, so this is idempotent; --wait ensures udevd has
      # processed them before the container binds the mirror.
      ${pkgs.systemd}/bin/udevadm trigger --subsystem-match=usb --action=add --wait
      # Replay existing CUSE devices so the same mirror starts complete.
      ${pkgs.systemd}/bin/udevadm trigger --subsystem-match=cuse --action=add --wait
      # Apply KVM and CUSE access even when the devices predate new udev rules.
      ${pkgs.systemd}/bin/udevadm trigger --subsystem-match=misc --sysname-match=kvm --action=change --wait
      ${pkgs.systemd}/bin/udevadm trigger --subsystem-match=misc --sysname-match=cuse --action=change --wait
    '';
  };
  # Override systemd's 80-container-ve.network, which otherwise replaces
  # hostAddress with an automatically selected DHCP-server subnet.
  systemd.network.networks."10-ai" = {
    matchConfig.Name = "ve-crow-ai";
    address = [ "10.80.0.1/24" ];
    networkConfig = { DHCP = "no"; DHCPServer = false; IPv6AcceptRA = false; LinkLocalAddressing = "no"; };
    linkConfig.RequiredForOnline = false;
  };
  # Advertise only the container, not the host or the rest of the private /24.
  services.tailscale.extraSetFlags = [ "--advertise-routes=10.80.0.2/32" ];

  # Serve proxies localhost; bridge that listener to the guest's private link.
  systemd.sockets.deepseek-harness-proxy = {
    wantedBy = [ "sockets.target" ];
    socketConfig.ListenStream = "127.0.0.1:3080";
  };
  systemd.services.deepseek-harness-proxy = {
    requires = [ "container@crow-ai.service" ];
    after = [ "container@crow-ai.service" "deepseek-harness-proxy.socket" ];
    bindsTo = [ "deepseek-harness-proxy.socket" ];
    serviceConfig = {
      ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd 10.80.0.2:3080";
      DynamicUser = true;
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
    };
  };
  systemd.services.deepseek-harness-tailscale = {
    description = "DeepSeek Harness public HTTPS through Tailscale Funnel";
    wantedBy = [ "multi-user.target" ];
    wants = [ "tailscaled.service" "deepseek-harness-proxy.socket" ];
    after = [ "tailscaled.service" "deepseek-harness-proxy.socket" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      Restart = "on-failure";
      RestartSec = 10;
      ExecStart = "${pkgs.tailscale}/bin/tailscale funnel --yes --bg --https=443 http://127.0.0.1:3080";
      ExecStop = "${pkgs.tailscale}/bin/tailscale funnel --https=443 off";
    };
  };

  networking.firewall.interfaces.${config.services.tailscale.interfaceName}.allowedTCPPorts = [ 2223 ];
  networking.firewall.interfaces.wlp6s0.allowedTCPPorts = [ 2223 ];
  networking.firewall.interfaces.enp3s0.allowedTCPPorts = [ 2223 ];
  systemd.sockets.ai-container-ssh = {
    description = "AI container SSH over Crow LAN and Tailscale";
    # Listen independently of either interface; the firewall limits access.
    wantedBy = [ "sockets.target" ];
    socketConfig = {
      ListenStream = "2223";
      BindIPv6Only = "both";
    };
  };
  systemd.services.ai-container-ssh = {
    description = "Proxy LAN and Tailscale SSH connections to the AI container";
    requires = [ "container@crow-ai.service" ];
    # Drop the inherited listener when the socket stops.
    # Otherwise the old proxy prevents the replacement socket from starting.
    bindsTo = [ "ai-container-ssh.socket" ];
    after = [ "container@crow-ai.service" "ai-container-ssh.socket" ];
    serviceConfig = {
      ExecStart = "${pkgs.systemd}/lib/systemd/systemd-socket-proxyd 10.80.0.2:22";
      DynamicUser = true;
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      RestrictAddressFamilies = [ "AF_INET" "AF_INET6" ];
    };
  };
}
