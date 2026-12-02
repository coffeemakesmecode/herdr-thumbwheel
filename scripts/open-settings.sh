#!/bin/sh
# Opens the settings popup. Bind it to a key in ~/.config/herdr/config.toml:
#   [[keys.command]]
#   key = "prefix+alt+t"
#   type = "plugin_action"
#   command = "herdr-thumbwheel.settings"
set -eu
HERDR="${HERDR_BIN_PATH:-herdr}"
exec "$HERDR" plugin pane open --plugin "${HERDR_PLUGIN_ID:-herdr-thumbwheel}" --entrypoint settings
