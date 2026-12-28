# Only systemd should bind the default socket. SSH clients may prepend CLI
# config overrides to their server launch, including during an upgrade drain.
managed_start() {
  while (( $# )); do
    case "$1" in
      -c|--config|--enable|--disable) (( $# >= 2 )) || return 1; shift 2 ;;
      --config=*|--enable=*|--disable=*|-c?*) shift ;;
      *) break ;;
    esac
  done
  [[ ${1-} == app-server ]] || return 1
  shift
  case "${1-} ${2-}" in
    'daemon start'|'daemon bootstrap') return 0 ;;
  esac
  while (( $# )); do
    case "$1" in
      --listen) [[ ${2-} == unix:// ]] && return 0 ;;
      --listen=unix://) return 0 ;;
      --) break ;;
    esac
    shift
  done
  return 1
}

if managed_start "$@"; then
  exec "$systemctl" --user start codex-ai.service
fi

current="$CODEX_HOME/packages/standalone/current"
if [[ -x "$current/bin/codex" ]]; then
  exec "$current/bin/codex" "$@"
elif [[ -x "$current/codex" ]]; then
  exec "$current/codex" "$@"
fi
echo 'Codex is installing; check journalctl --user -u codex-ai.' >&2
exit 1
