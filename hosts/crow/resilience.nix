{ config, pkgs, ... }:
{
  # Reclaim from the guest before it reaches its existing hard RAM/swap caps.
  # These properties can also be applied live without restarting nspawn.
  systemd.services."container@crow-ai".serviceConfig = {
    MemoryHigh = "48G";
    MemoryMax = "52G";
    MemorySwapMax = "4G";
  };

  # Reserve parent budget as well as child budget: protection is hierarchical.
  systemd.slices.system.sliceConfig = {
    MemoryMin = "256M";
    MemoryLow = "512M";
  };
  systemd.services.tailscaled.serviceConfig = {
    MemoryMin = "64M";
    MemoryLow = "96M";
  };
  systemd.services.sshd.serviceConfig = {
    MemoryMin = "64M";
    MemoryLow = "96M";
  };
  systemd.services.systemd-networkd.serviceConfig = {
    MemoryMin = "32M";
    MemoryLow = "32M";
  };
  systemd.services.systemd-resolved.serviceConfig.MemoryLow = "32M";
  systemd.services.iwd.serviceConfig.MemoryLow = "32M";
  systemd.services.systemd-journald.serviceConfig.MemoryLow = "64M";

  systemd.services.crow-network-recover = {
    description = "Retry failed Crow host LAN interfaces";
    after = [ "systemd-networkd.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${pkgs.python3}/bin/python3 -E -s ${./network-recover.py} ${config.systemd.package}/bin/networkctl";
      # One state query (10s) and at most two interface requests (20s each).
      TimeoutStartSec = "55s";
      MemoryLow = "32M";
      MemoryMax = "128M";
      NoNewPrivileges = true;
      PrivateTmp = true;
      ProtectSystem = "strict";
      ProtectHome = true;
      RestrictAddressFamilies = [ "AF_UNIX" "AF_NETLINK" ];
    };
  };
  systemd.timers.crow-network-recover = {
    description = "Check Crow host LAN interface failures";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnBootSec = "2min";
      OnUnitInactiveSec = "1min";
      AccuracySec = "5s";
    };
  };
}
