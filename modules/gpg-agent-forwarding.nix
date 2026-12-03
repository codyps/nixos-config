{ config, lib, pkgs, ... }:
let
  cfg = config.p.gpgAgentForwarding;
in
{
  options.p.gpgAgentForwarding = {
    forward = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Forward this machine's restricted GPG agent socket over SSH.";
    };
    accept = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "Accept GPG agent sockets forwarded over SSH by other machines.";
    };
  };

  config = lib.mkIf cfg.forward {
    programs.ssh.extraConfig = import ../lib/gpg-agent-forwarding.nix { inherit lib pkgs; };
  };
}
