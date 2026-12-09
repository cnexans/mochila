#!/bin/bash
# CA10, Mac -> Android: a notebook made with the Swift CLI (strokes of every pen, Markdown text with math, an image,
# two papers) in a throwaway library, exported as .libreta to $1. CrossPlatformTest imports it on the emulator.
#   LIBRETA_CLI=path/to/libreta app/scripts/make-cli-fixture.sh out.libreta
set -euo pipefail
out="${1:?usage: make-cli-fixture.sh OUT.libreta}"
cli="${LIBRETA_CLI:?LIBRETA_CLI must point at the libreta CLI}"
home="$(mktemp -d -t libreta-cli-fixture)"
trap 'rm -rf "$home"' EXIT
export LIBRETA_HOME="$home"
nb="Desde la Mac"
"$cli" new notebook "$nb" --cover waves --template ruled-wide --paper-color white --size a4 >/dev/null
"$cli" new page "$nb" --template grid-5 --paper-color yellow --size a5 --orientation landscape >/dev/null
for t in ballpoint fountain pencil marker highlighter; do
  "$cli" new stroke "$nb" --page 1 --tool "$t" --random 2 --seed 7 >/dev/null
done
"$cli" new stroke "$nb" --page 2 --tool ballpoint --color "#2B59C3" --width 2 --random 3 --seed 11 >/dev/null
"$cli" new text "$nb" '# Apuntes
- **Energía**: $E=mc^2$

$$\int_0^1 x\,dx = \tfrac12$$' --page 1 --at 72,400 >/dev/null
python3 -B - "$home/foto.png" <<'PY'
import struct, sys, zlib
w, h = 64, 40
raw = b"".join(b"\0" + bytes(c for x in range(w) for c in (x * 4 % 256, y * 6 % 256, 160)) for y in range(h))
def chunk(t, d):
    return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(png)
PY
"$cli" new image "$nb" "$home/foto.png" --page 2 --at 100,100 --width 160 >/dev/null
mkdir -p "$(dirname "$out")"
"$cli" export "$nb" -o "$out" --format libreta >/dev/null
echo "$out"
