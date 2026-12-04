#!/bin/sh
# Compiles the helper from source with the Swift compiler that ships with
# Xcode or the Command Line Tools (`xcode-select --install`), and wraps it in
# a minimal background app bundle. The bundle gives the helper its own entry
# in System Settings → Accessibility, so you never have to grant your whole
# terminal control of the computer.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

# Prefer the signed, notarized release for this version: no compiler needed,
# and macOS keeps the helper's permission across updates. Falls back to
# building from source when there is no release yet or any check fails.
# THUMBWHEEL_BUILD_FROM_SOURCE=1 always builds from source; so does setting
# THUMBWHEEL_SIGN_IDENTITY (a developer signing their own build).
if [ "${THUMBWHEEL_BUILD_FROM_SOURCE:-0}" != 1 ] && [ -z "${THUMBWHEEL_SIGN_IDENTITY:-}" ]; then
    if sh "$ROOT/scripts/fetch-release.sh"; then
        exit 0
    fi
    echo "herdr-thumbwheel: building from source instead" >&2
fi

if ! command -v swiftc >/dev/null 2>&1; then
    echo "herdr-thumbwheel: swiftc not found. Install the Command Line Tools: xcode-select --install" >&2
    exit 1
fi

VERSION=$(sed -n 's/^version = "\(.*\)"/\1/p' herdr-plugin.toml)
APP=bin/HerdrThumbwheel.app
STAGE=bin/.HerdrThumbwheel.app.tmp
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS"

# THUMBWHEEL_UNIVERSAL=1 builds for Apple silicon and Intel in one binary
# (used for releases); otherwise just this Mac's architecture.
if [ "${THUMBWHEEL_UNIVERSAL:-0}" = 1 ]; then
    ARCHS="arm64 x86_64"
else
    ARCHS=$(uname -m)
fi
SLICES=""
for arch in $ARCHS; do
    swiftc -O -swift-version 5 \
        -target "$arch-apple-macos13.0" \
        -o "$STAGE/herdr-thumbwheel-$arch" \
        Sources/*.swift
    SLICES="$SLICES $STAGE/herdr-thumbwheel-$arch"
done
# shellcheck disable=SC2086
lipo -create $SLICES -output "$STAGE/Contents/MacOS/herdr-thumbwheel"
# shellcheck disable=SC2086
rm -f $SLICES

cat > "$STAGE/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key><string>dev.herdr-thumbwheel</string>
    <key>CFBundleName</key><string>Herdr Thumbwheel</string>
    <key>CFBundleDisplayName</key><string>Herdr Thumbwheel</string>
    <key>CFBundleExecutable</key><string>herdr-thumbwheel</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$VERSION</string>
    <key>CFBundleVersion</key><string>$VERSION</string>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc signature by default (required on Apple silicon). macOS ties the
# Accessibility grant to an ad-hoc build's exact hash, so after a rebuild you
# must re-enable the switch. Developers who rebuild often can sign with their
# own certificate instead, which keeps the grant across builds:
#   THUMBWHEEL_SIGN_IDENTITY="Apple Development: …" sh scripts/build.sh
# A Developer ID build is for distribution: notarization requires the
# hardened runtime and a secure timestamp.
IDENTITY="${THUMBWHEEL_SIGN_IDENTITY:--}"
if [ "$IDENTITY" != "-" ] && security find-identity -v -p codesigning | grep "$IDENTITY" | grep -q "Developer ID Application"; then
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$STAGE" >/dev/null
else
    codesign --force --sign "$IDENTITY" "$STAGE" >/dev/null
fi

rm -rf "$APP"
mv "$STAGE" "$APP"
ln -sf HerdrThumbwheel.app/Contents/MacOS/herdr-thumbwheel bin/herdr-thumbwheel
echo "herdr-thumbwheel: built $ROOT/$APP ($VERSION)"
