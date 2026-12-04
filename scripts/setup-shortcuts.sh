#!/bin/sh
# Runs inside the herdr popup opened by the "setup-shortcuts" action.
set -eu
. "$(dirname "$0")/common.sh"
[ -d "$APP" ] || sh "$ROOT/scripts/build.sh"
exec "$BIN" setup-shortcuts --state-dir "$STATE_DIR" --config-dir "$CONFIG_DIR" "$@"
