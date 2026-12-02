#!/bin/zsh
# Renders Resources/AppIcon.svg into Resources/VibeRemote.icns.
set -euo pipefail
ROOT="${0:A:h:h}"
SET="$(mktemp -d)/VibeRemote.iconset"
mkdir -p "$SET"
for size in 16 32 128 256 512; do
  rsvg-convert -w $size -h $size "$ROOT/Resources/AppIcon.svg" -o "$SET/icon_${size}x${size}.png"
  rsvg-convert -w $((size * 2)) -h $((size * 2)) "$ROOT/Resources/AppIcon.svg" -o "$SET/icon_${size}x${size}@2x.png"
done
iconutil -c icns "$SET" -o "$ROOT/Resources/VibeRemote.icns"
echo "$ROOT/Resources/VibeRemote.icns"
