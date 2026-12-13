#!/usr/bin/env bash
# App icon sources from docs/icon.svg (the approved «Ícono C»), the way Libreta's are made:
#   shared/icon/icon-1024.png                 master, full bleed, no alpha (iPad / App Store)
#   shared/icon/mac-{16…1024}.png             macOS: the art in a squircle with ~100 px margins and a soft shadow
#   shared/icon/android/ic_launcher_art.png   512 px foreground art (inset 16 % by the adaptive icon)
#   shared/icon/android/ic_launcher.xml, ic_launcher_background.xml (terracota #B5532F)
# Needs rsvg-convert and ImageMagick (magick). Deterministic for the same tool versions.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/shared/icon"
SVG="$ROOT/docs/icon.svg"
command -v rsvg-convert >/dev/null && command -v magick >/dev/null || { echo "make-icons: hacen falta rsvg-convert y magick" >&2; exit 1; }
mkdir -p "$OUT/android"
tmp="$(mktemp -d -t lecturas-icons)"; trap 'rm -rf "$tmp"' EXIT
rsvg-convert -w 1024 -h 1024 "$SVG" -o "$tmp/art.png"
magick "$tmp/art.png" -background "#B5532F" -alpha remove -alpha off -strip "$OUT/icon-1024.png"
# macOS: 824 px squircle (radius 185) centered on 1024 with a shadow.
magick "$OUT/icon-1024.png" -resize 824x824 \( -size 824x824 xc:none -fill white -draw "roundrectangle 0,0 823,823 185,185" \) \
    -alpha off -compose CopyOpacity -composite "$tmp/squircle.png"
magick "$tmp/squircle.png" \( +clone -background black -shadow 35x12+0+10 \) +swap -background none -layers merge +repage "$tmp/shadowed.png"
magick -size 1024x1024 xc:none "$tmp/shadowed.png" -gravity center -geometry +0+6 -composite -strip "$OUT/mac-1024.png"
for s in 512 256 128 64 32 16; do magick "$OUT/mac-1024.png" -filter Lanczos -resize ${s}x${s} -strip "$OUT/mac-$s.png"; done
magick "$OUT/icon-1024.png" -filter Lanczos -resize 512x512 -strip "$OUT/android/ic_launcher_art.png"
cat > "$OUT/android/ic_launcher.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<!-- The open book with a highlight and a sticky note: the same artwork as the iPad and Mac icon
     (shared/icon/icon-1024.png), downscaled to drawable-nodpi/ic_launcher_art.png. The art fills the 72 dp the
     launcher mask shows (16 % inset of the 108 dp layer); the background repeats its terracota edge under the mask. -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background" />
    <foreground>
        <inset android:drawable="@drawable/ic_launcher_art" android:inset="16%" />
    </foreground>
</adaptive-icon>
XML
cat > "$OUT/android/ic_launcher_background.xml" <<'XML'
<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">#B5532F</color>
</resources>
XML
echo "make-icons: $OUT"
