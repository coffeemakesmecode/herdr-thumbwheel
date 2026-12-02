#!/bin/sh
set -eu
. "$(dirname "$0")/common.sh"
[ -x "$BIN" ] || { echo "herdr-thumbwheel: not built yet (run scripts/build.sh)"; exit 1; }
"$BIN" check --state-dir "$STATE_DIR" --config-dir "$CONFIG_DIR" --socket "$SOCKET" || true
if pid=$(running_pid); then echo "helper process:   running (pid $pid)"; else echo "helper process:   NOT running"; fi
echo "log:              $LOGFILE"
if [ -f "$LOGFILE" ]; then tail -5 "$LOGFILE" | sed 's/^/  /'; fi
