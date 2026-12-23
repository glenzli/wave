#!/bin/sh
# Rebuild Wave's native app icon from its vector artwork.
set -eu
assets=$(CDPATH= cd -- "$(dirname -- "$0")/../apps/desktop/assets" && pwd)
work=$(mktemp -d "${TMPDIR:-/tmp}/wave-icon.XXXXXX")
trap 'rm -rf "$work"' EXIT HUP INT TERM
iconset="$work/Wave.iconset"
mkdir "$iconset"
sips -s format png "$assets/app-icon-design.svg" --out "$assets/app-icon-source.png" >/dev/null
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$assets/app-icon-source.png" --out "$iconset/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    sips -z "$retina" "$retina" "$assets/app-icon-source.png" --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$assets/app-icon.icns"
sips -z 1024 1024 "$assets/app-icon-source.png" --out "$assets/app-icon.png" >/dev/null
