#!/bin/sh
# Re-reads config.toml without restarting the helper.
set -eu
. "$(dirname "$0")/common.sh"
if pid=$(running_pid); then
    kill -HUP "$pid" && echo "herdr-thumbwheel: config reloaded"
else
    echo "herdr-thumbwheel: not running; start it with the restart action"
    exit 1
fi
