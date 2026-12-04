#!/bin/sh
# Starts (or restarts) the helper in the background and returns immediately,
# which is what herdr expects from a startup hook.
set -eu
. "$(dirname "$0")/common.sh"

[ -d "$APP" ] || sh "$ROOT/scripts/build.sh"
mkdir -p "$STATE_DIR" "$CONFIG_DIR"

if pid=$(running_pid); then
    kill "$pid" 2>/dev/null || true
    # Give the old helper a moment to release its lock.
    i=0; while kill -0 "$pid" 2>/dev/null && [ $i -lt 30 ]; do sleep 0.1; i=$((i+1)); done
fi

# Keep the log from growing forever.
if [ -f "$LOGFILE" ] && [ "$(wc -c < "$LOGFILE")" -gt 1000000 ]; then
    mv "$LOGFILE" "$LOGFILE.1"
fi

# Launched through LaunchServices so macOS treats it as its own app for
# Accessibility, rather than as part of whichever terminal started herdr.
# -g: stay in the background, -n: a fresh instance (the helper itself refuses
# to run twice).
open -g -n "$APP" --args run \
    --state-dir "$STATE_DIR" --config-dir "$CONFIG_DIR" \
    --socket "$SOCKET" --log "$LOGFILE" \
    --herdr-bin "${HERDR_BIN_PATH:-$(command -v herdr || true)}"
echo "herdr-thumbwheel: started; log: $LOGFILE"
