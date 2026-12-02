#!/bin/sh
# Runs inside the herdr popup opened by the "settings" action.
set -eu
. "$(dirname "$0")/common.sh"
[ -d "$APP" ] || sh "$ROOT/scripts/build.sh"
exec "$BIN" settings --state-dir "$STATE_DIR" --config-dir "$CONFIG_DIR"
