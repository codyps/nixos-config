{ lib, pkgs, ... }@args:
let
  # Integrated homes share the host's bundle, including local trust additions.
  # Standalone homes receive a filtered bundle from their own pinned package set.
  trust = import ../lib/ca-trust.nix {
    inherit pkgs;
    bundle = if args ? osConfig then args.osConfig.programs.caTrust.bundle else null;
    runtimeBundle = if args ? osConfig then args.osConfig.programs.caTrust.environment.SSL_CERT_FILE else null;
  };
  defaults = lib.mapAttrs (_: lib.mkDefault) trust.environment;
  nodeOptions = lib.escapeShellArg trust.environment.NODE_OPTIONS;
  # Native Claude Code (Bun) replaces its roots with an empty store when
  # NODE_OPTIONS carries --use-openssl-ca or --use-system-ca, failing every API
  # request with UNABLE_TO_GET_ISSUER_CERT_LOCALLY. It already trusts the bundle
  # through NODE_EXTRA_CA_CERTS, so start it without NODE_OPTIONS.
  claudeFunction = ''
    claude() { env -u NODE_OPTIONS claude "$@"; }
  '';
in
{
  home.sessionVariables = defaults;
  # .zshenv also covers the non-interactive shells Claude spawns. Those inherit
  # Claude's environment without NODE_OPTIONS; restore it for Node tools there.
  programs.zsh.envExtra = claudeFunction + ''
    if [[ -n ''${CLAUDECODE-} && -z ''${NODE_OPTIONS-} ]]; then
      export NODE_OPTIONS=${nodeOptions}
    fi
  '';
  programs.bash.initExtra = claudeFunction;
  # Home Manager writes these values verbatim to environment.d. Quote values
  # containing spaces, such as JAVA_TOOL_OPTIONS, for systemd's parser.
  systemd.user.sessionVariables = lib.mkIf pkgs.stdenv.hostPlatform.isLinux
    (lib.mapAttrs (_: value: lib.mkDefault (builtins.toJSON value))
      (builtins.removeAttrs trust.environment [ "NODE_OPTIONS" ]));
}
