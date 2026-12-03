#!/bin/zsh
# Checks what a release ships for Sparkle before it is uploaded: the zip holds
# exactly the app just built, and the appcast points at this version's asset with
# valid EdDSA signatures for both itself and the zip.
#
#   ./scripts/verify-update-archive.sh dist/VibeRemote-macOS.zip dist/appcast.xml
#
# Signatures are checked against the Keychain key (account vibe-remote), or
# VIBE_REMOTE_SPARKLE_KEY_FILE when set.
set -euo pipefail

ROOT="${0:A:h:h}"
ARCHIVE="$1"
APPCAST="$2"
VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$ROOT/Resources/Info.plist")"
BUILD="$(plutil -extract CFBundleVersion raw -o - "$ROOT/Resources/Info.plist")"
EXPECTED_URL="https://github.com/RunzhouLi/vibe-remote/releases/download/v$VERSION/VibeRemote-macOS.zip"
EXPECTED_PUBLIC_KEY="$(plutil -extract SUPublicEDKey raw -o - "$ROOT/Resources/Info.plist")"
KEY_ACCOUNT="vibe-remote"

test -f "$ARCHIVE"
test -f "$APPCAST"
test "${ARCHIVE:t}" = "VibeRemote-macOS.zip"

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT

ditto -x -k "$ARCHIVE" "$WORK/extracted"
APP="$WORK/extracted/Vibe Remote.app"
test -d "$APP"
test "$(find "$WORK/extracted" -mindepth 1 -maxdepth 1 | wc -l | tr -d ' ')" = "1"
"$ROOT/scripts/verify-app.sh" "$APP" >/dev/null
test "$(lipo -archs "$APP/Contents/MacOS/XiaomiRemoteBridgeMac")" = "arm64"
test "$(plutil -extract CFBundleShortVersionString raw -o - "$APP/Contents/Info.plist")" = "$VERSION"
test "$(plutil -extract CFBundleVersion raw -o - "$APP/Contents/Info.plist")" = "$BUILD"
cdhash() { codesign -dv --verbose=4 "$1" 2>&1 | sed -n 's/^CDHash=//p' | head -n 1 }
test -n "$(cdhash "$APP")"
test "$(cdhash "$APP")" = "$(cdhash "$ROOT/dist/Vibe Remote.app")"

item() { xmllint --xpath "string(/*[local-name()='rss']/*[local-name()='channel']/*[local-name()='item']/$1)" "$APPCAST" }
count() { xmllint --xpath "count(/*[local-name()='rss']/*[local-name()='channel']/*[local-name()='item']$1)" "$APPCAST" }
test "$(count '')" = "1"
test "$(count "/*[local-name()='enclosure']")" = "1"
test "$(item "*[local-name()='enclosure']/@url")" = "$EXPECTED_URL"
test "$(item "*[local-name()='enclosure']/@length")" = "$(stat -f %z "$ARCHIVE")"
test "$(item "*[local-name()='version']")" = "$BUILD"
test "$(item "*[local-name()='shortVersionString']")" = "$VERSION"
test "$(item "*[local-name()='minimumSystemVersion']")" = "14.0"
# Intel Macs, which build from source, must skip this Apple Silicon update.
test "$(item "*[local-name()='hardwareRequirements']")" = "arm64"
SIGNATURE="$(item "*[local-name()='enclosure']/@*[local-name()='edSignature']")"
test -n "$SIGNATURE"

SPARKLE_TOOLS="$("$ROOT/scripts/prepare-sparkle-tools.sh" "$WORK/tools")"
if [[ -n "${VIBE_REMOTE_SPARKLE_KEY_FILE:-}" ]]; then
  sign_update() { "$SPARKLE_TOOLS/sign_update" --ed-key-file - "$@" < "$VIBE_REMOTE_SPARKLE_KEY_FILE" }
else
  test "$("$SPARKLE_TOOLS/generate_keys" --account "$KEY_ACCOUNT" -p | tr -d '\r\n')" = "$EXPECTED_PUBLIC_KEY"
  sign_update() { "$SPARKLE_TOOLS/sign_update" --account "$KEY_ACCOUNT" "$@" }
fi
sign_update --verify "$APPCAST"
sign_update --verify "$ARCHIVE" "$SIGNATURE"

print "UPDATE ARCHIVE VERIFY PASS: $VERSION ($BUILD)"
