#!/bin/zsh
# Builds what a GitHub Release ships: the Apple Silicon app zip that
# scripts/install.sh and Sparkle download, its checksum, and the signed appcast.
#
#   ./scripts/package-release.sh
#   gh release create v<version> dist/VibeRemote-macOS.zip dist/VibeRemote-macOS.zip.sha256 \
#     dist/appcast.xml --notes-file release-notes/v<version>.md
#
# Asset names have no version, so releases/latest/download/<name> always resolves:
# installers fetch the newest zip, and the app's feed URL is the newest appcast.
#
# The appcast is signed with the Sparkle key in the Keychain (account vibe-remote).
# VIBE_REMOTE_SPARKLE_KEY_FILE signs with an exported key file instead.
set -euo pipefail

ROOT="${0:A:h:h}"
APP="$ROOT/dist/Vibe Remote.app"
ZIP="$ROOT/dist/VibeRemote-macOS.zip"
APPCAST="$ROOT/dist/appcast.xml"
# The installer pins this certificate. Keep in sync with scripts/install.sh.
SIGNING_CERT='H"69f6ba440b00f06c70025aad33ea4f5a85df31b1"'
SPARKLE_KEY_ACCOUNT="vibe-remote"
VERSION="$(plutil -extract CFBundleShortVersionString raw -o - "$ROOT/Resources/Info.plist")"
NOTES="$ROOT/release-notes/v$VERSION.md"

cd "$ROOT"
[[ -z "$(git status --porcelain)" || -n "${VIBE_REMOTE_ALLOW_DIRTY:-}" ]] \
  || { print -u2 "commit or stash changes first: a release must match a commit"; exit 1 }
[[ -f "$NOTES" ]] || { print -u2 "missing release notes: $NOTES"; exit 1 }

./scripts/test.sh
# Releases are Apple Silicon only; Intel Macs build from source (install.sh does this).
[[ "$(uname -m)" == "arm64" ]] || { print -u2 "package releases on an Apple Silicon Mac"; exit 1 }
./scripts/build-app.sh
./scripts/verify-app.sh
[[ "$(lipo -archs "$APP/Contents/MacOS/XiaomiRemoteBridgeMac")" == "arm64" ]] \
  || { print -u2 "release binary must be arm64 only"; exit 1 }
codesign -d -r- "$APP" 2>&1 | grep -qF "certificate leaf = $SIGNING_CERT" \
  || { print -u2 "app is not signed with the pinned certificate (Vibe Remote Local Code Signing)"; exit 1 }

rm -f -- "$ZIP" "$ZIP.sha256" "$APPCAST"
ditto -c -k --sequesterRsrc --keepParent --norsrc --noextattr --noqtn --noacl "$APP" "$ZIP"
(cd "${ZIP:h}" && shasum -a 256 "${ZIP:t}" > "${ZIP:t}.sha256")

WORK="$(mktemp -d)"
trap 'rm -rf -- "$WORK"' EXIT
SPARKLE_TOOLS="$("$ROOT/scripts/prepare-sparkle-tools.sh" "$WORK/tools")"
mkdir "$WORK/feed"
ditto "$ZIP" "$WORK/feed/${ZIP:t}"
# Sparkle pairs release notes with the archive that has the same base name.
ditto "$NOTES" "$WORK/feed/${ZIP:t:r}.md"

EXPECTED_KEY="$(plutil -extract SUPublicEDKey raw -o - "$ROOT/Resources/Info.plist")"
if [[ -n "${VIBE_REMOTE_SPARKLE_KEY_FILE:-}" ]]; then
  KEY_ARGS=(--ed-key-file -)
  KEY_INPUT="$VIBE_REMOTE_SPARKLE_KEY_FILE"
else
  ACTUAL_KEY="$("$SPARKLE_TOOLS/generate_keys" --account "$SPARKLE_KEY_ACCOUNT" -p | tr -d '\r\n')"
  [[ "$ACTUAL_KEY" == "$EXPECTED_KEY" ]] \
    || { print -u2 "the Keychain's Sparkle key does not match SUPublicEDKey in Info.plist"; exit 1 }
  KEY_ARGS=(--account "$SPARKLE_KEY_ACCOUNT")
  KEY_INPUT=/dev/null
fi
"$SPARKLE_TOOLS/generate_appcast" "${KEY_ARGS[@]}" \
  --download-url-prefix "https://github.com/RunzhouLi/vibe-remote/releases/download/v$VERSION/" \
  --embed-release-notes \
  --maximum-versions 1 \
  --maximum-deltas 0 \
  "$WORK/feed" < "$KEY_INPUT"
ditto "$WORK/feed/appcast.xml" "$APPCAST"
"$ROOT/scripts/verify-update-archive.sh" "$ZIP" "$APPCAST"

print "$ZIP"
cat "$ZIP.sha256"
print "$APPCAST"
