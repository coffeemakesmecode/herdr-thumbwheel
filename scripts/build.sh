#!/bin/sh
# Compiles the helper from source with the Swift compiler that ships with
# Xcode or the Command Line Tools (`xcode-select --install`), and wraps it in
# a minimal background app bundle. The bundle gives the helper its own entry
# in System Settings → Accessibility, so you never have to grant your whole
# terminal control of the computer.
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"

if ! command -v swiftc >/dev/null 2>&1; then
    echo "herdr-thumbwheel: swiftc not found. Install the Command Line Tools: xcode-select --install" >&2
    exit 1
fi

VERSION=$(sed -n 's/^version = "\(.*\)"/\1/p' herdr-plugin.toml)
APP=bin/HerdrThumbwheel.app
STAGE=bin/.HerdrThumbwheel.app.tmp
rm -rf "$STAGE"
mkdir -p "$STAGE/Contents/MacOS"

swiftc -O -swift-version 5 \
    -target "$(uname -m)-apple-macos13.0" \
    -o "$STAGE/Contents/MacOS/herdr-thumbwheel" \
    Sources/*.swift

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
codesign --force --sign "${THUMBWHEEL_SIGN_IDENTITY:--}" "$STAGE" >/dev/null

rm -rf "$APP"
mv "$STAGE" "$APP"
ln -sf HerdrThumbwheel.app/Contents/MacOS/herdr-thumbwheel bin/herdr-thumbwheel
echo "herdr-thumbwheel: built $ROOT/$APP ($VERSION)"
