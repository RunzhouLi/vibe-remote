#!/bin/zsh
# Builds the zip that scripts/install.sh downloads from the latest GitHub Release.
#
#   ./scripts/package-release.sh
#   gh release create v<version> dist/VibeRemote-macOS.zip dist/VibeRemote-macOS.zip.sha256 \
#     --notes-file release-notes/v<version>.md
#
# The asset name has no version so that releases/latest/download/<name> always resolves.
set -euo pipefail

ROOT="${0:A:h:h}"
APP="$ROOT/dist/Vibe Remote.app"
ZIP="$ROOT/dist/VibeRemote-macOS.zip"
# The installer pins this certificate. Keep in sync with scripts/install.sh.
SIGNING_CERT='H"69f6ba440b00f06c70025aad33ea4f5a85df31b1"'

cd "$ROOT"
[[ -z "$(git status --porcelain)" ]] || { print -u2 "commit or stash changes first: a release must match a commit"; exit 1 }

./scripts/test.sh
./scripts/build-app.sh --universal
./scripts/verify-app.sh --universal
codesign -d -r- "$APP" 2>&1 | grep -qF "certificate leaf = $SIGNING_CERT" \
  || { print -u2 "app is not signed with the pinned certificate (Vibe Remote Local Code Signing)"; exit 1 }

rm -f -- "$ZIP" "$ZIP.sha256"
ditto -c -k --norsrc --keepParent "$APP" "$ZIP"
(cd "${ZIP:h}" && shasum -a 256 "${ZIP:t}" > "${ZIP:t}.sha256")
print "$ZIP"
cat "$ZIP.sha256"
