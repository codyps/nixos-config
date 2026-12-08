{ lib, ... }:

{
  programs.zsh.envExtra = lib.mkAfter ''
    # Agents often use Bash expansion rules in non-interactive commands.
    if [[ ! -o interactive && ( -n "''${CLAUDECODE-}" || -n "''${CODEX_THREAD_ID-}" ) ]]; then
      setopt sh_word_split no_nomatch no_equals
    fi
  '';
}
