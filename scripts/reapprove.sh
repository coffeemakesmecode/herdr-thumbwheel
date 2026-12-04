#!/bin/sh
# Resets the helper's macOS permission so a rebuilt helper can be approved
# again. The helper must not be running at that moment: removing the
# permission from a process with an active event tap freezes all keyboard and
# mouse input until that process exits.
set -eu
. "$(dirname "$0")/common.sh"

sh "$ROOT/scripts/stop.sh"
i=0
while running_pid >/dev/null && [ $i -lt 50 ]; do sleep 0.1; i=$((i+1)); done
if running_pid >/dev/null; then
    echo "herdr-thumbwheel: helper did not stop; not touching the permission" >&2
    exit 1
fi
tccutil reset Accessibility dev.herdr-thumbwheel
sh "$ROOT/scripts/run.sh"
echo "herdr-thumbwheel: approve HerdrThumbwheel in the popup (Privacy & Security → Device Control and Data Access)"
