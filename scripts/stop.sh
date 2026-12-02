#!/bin/sh
set -eu
. "$(dirname "$0")/common.sh"
if pid=$(running_pid); then
    kill "$pid" && echo "herdr-thumbwheel: stopped (pid $pid)"
else
    echo "herdr-thumbwheel: not running"
fi
