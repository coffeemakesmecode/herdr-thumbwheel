#!/bin/sh
# Downloads the signed, notarized helper for this exact plugin version from the
# project's GitHub release, and installs it only if every check passes:
#
#   - it is signed with the project's Developer ID (Team ID below), as app
#     dev.herdr-thumbwheel: nobody else can produce that signature
#   - Apple notarized it (Gatekeeper assessment)
#   - its version matches herdr-plugin.toml
#
# Exits non-zero on any failure, and build.sh then compiles from source.
# Because a signed build keeps the same identity across versions, macOS keeps
# its Accessibility permission through updates.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

REPO="coffeemakesmecode/herdr-thumbwheel"
TEAM_ID="LZVF73878N"
VERSION=$(sed -n 's/^version = "\(.*\)"/\1/p' herdr-plugin.toml)
URL="https://github.com/$REPO/releases/download/v$VERSION/HerdrThumbwheel.zip"
# Apple's Developer ID requirement (Developer ID CA + Developer ID Application
# leaf), pinned to this project's team and bundle identifier.
REQUIREMENT="identifier \"dev.herdr-thumbwheel\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists and certificate leaf[subject.OU] = \"$TEAM_ID\""

case "$TEAM_ID" in __*) echo "herdr-thumbwheel: no release signing set up yet" >&2; exit 1 ;; esac

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

if ! curl -fsSL --max-time 60 -o "$TMP/app.zip" "$URL"; then
    echo "herdr-thumbwheel: no signed release for $VERSION" >&2
    exit 1
fi
ditto -x -k "$TMP/app.zip" "$TMP/x"
APP_NEW="$TMP/x/HerdrThumbwheel.app"

if ! codesign --verify --strict --deep -R="$REQUIREMENT" "$APP_NEW" 2>"$TMP/err"; then
    echo "herdr-thumbwheel: downloaded helper is not signed by team $TEAM_ID; ignoring it" >&2
    cat "$TMP/err" >&2
    exit 1
fi
if ! spctl --assess --type execute "$APP_NEW" 2>"$TMP/err"; then
    echo "herdr-thumbwheel: downloaded helper is not notarized; ignoring it" >&2
    cat "$TMP/err" >&2
    exit 1
fi
GOT=$(plutil -extract CFBundleShortVersionString raw "$APP_NEW/Contents/Info.plist" 2>/dev/null || true)
if [ "$GOT" != "$VERSION" ]; then
    echo "herdr-thumbwheel: downloaded helper is version '$GOT', expected $VERSION; ignoring it" >&2
    exit 1
fi

mkdir -p bin
rm -rf bin/HerdrThumbwheel.app
mv "$APP_NEW" bin/HerdrThumbwheel.app
ln -sf HerdrThumbwheel.app/Contents/MacOS/herdr-thumbwheel bin/herdr-thumbwheel
echo "herdr-thumbwheel: installed signed release $VERSION"
