#!/bin/sh
# Opens one of the plugin's popups: sh scripts/open-pane.sh <entrypoint>
set -eu
HERDR="${HERDR_BIN_PATH:-herdr}"
exec "$HERDR" plugin pane open --plugin "${HERDR_PLUGIN_ID:-herdr-thumbwheel}" --entrypoint "$1"
