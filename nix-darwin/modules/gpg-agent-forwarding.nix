{ config, lib, ... }:
{
  imports = [ ../../modules/gpg-agent-forwarding.nix ];

  config = lib.mkIf config.p.gpgAgentForwarding.accept {
    services.openssh.extraConfig = ''
      StreamLocalBindUnlink yes
    '';
  };
}
