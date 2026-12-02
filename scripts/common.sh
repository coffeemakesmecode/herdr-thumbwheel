# Shared helpers for the plugin scripts. Sourced, not executed.
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP="$ROOT/bin/HerdrThumbwheel.app"
BIN="$ROOT/bin/herdr-thumbwheel"
STATE_DIR="${HERDR_PLUGIN_STATE_DIR:-$HOME/.local/state/herdr-thumbwheel}"
CONFIG_DIR="${HERDR_PLUGIN_CONFIG_DIR:-$HOME/.config/herdr-thumbwheel}"
SOCKET="${HERDR_SOCKET_PATH:-$HOME/.config/herdr/herdr.sock}"
PIDFILE="$STATE_DIR/daemon.pid"
LOGFILE="$STATE_DIR/thumbwheel.log"

# The pid recorded by the helper, but only if that process is still a
# herdr-thumbwheel: pid numbers get reused after a crash.
running_pid() {
    [ -f "$PIDFILE" ] || return 1
    pid=$(head -1 "$PIDFILE" 2>/dev/null || true)
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    case "$(ps -p "$pid" -o command= 2>/dev/null)" in
        *herdr-thumbwheel\ run*) echo "$pid"; return 0 ;;
    esac
    return 1
}
