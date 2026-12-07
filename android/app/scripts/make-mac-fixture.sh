#!/bin/bash
# Writes the CA16 fixture: a board tree built with the macOS CLI (`lienzo`) in a throwaway library and
# exported as .lienzo (with PNG, TIFF and SVG images), for the Android instrumented test MacFixtureImportTest. Some boards,
# cards and connections are written by `agent:claude-code`, whose authorship must survive the round trip.
#
#   make-mac-fixture.sh [output.lienzo]     (default: src/androidTest/assets/fixtures/mac-export.lienzo)
#
# LIENZO_CLI overrides the CLI binary (default: <repo>/.build/debug/lienzo, built by `make android-fixture`).
# Never touches the user's library: LIENZO_HOME is a fresh temp dir, network and `open` are disabled.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../../.." && pwd)"
cli="${LIENZO_CLI:-$repo/.build/debug/lienzo}"
out="${1:-$here/../src/androidTest/assets/fixtures/mac-export.lienzo}"
[ -x "$cli" ] || { echo "lienzo CLI not found at $cli (run: swift build --product lienzo)" >&2; exit 1; }

home="$(mktemp -d -t lienzo-fixture)"
trap 'rm -rf "$home"' EXIT
export LIENZO_HOME="$home" LIENZO_NO_NETWORK=1 LIENZO_NO_OPEN=1

agent() { "$cli" --format json --actor agent:claude-code "$@"; }
user() { "$cli" --format json --actor user "$@"; }
id() { python3 -c 'import json,sys; d=json.load(sys.stdin); print((d.get("item") or d.get("board") or d.get("connection") or d)["id"])'; }

# A 96×64 RGB PNG (gradient) so the image card has real pixels and a non-square aspect ratio.
png="$home/foto.png"
python3 - "$png" <<'PY'
import struct, sys, zlib
w, h = 96, 64
rows = b"".join(b"\x00" + bytes(v for x in range(w) for v in (x * 255 // w, y * 255 // h, 180)) for y in range(h))
def chunk(t, d): return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
data = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b"")
open(sys.argv[1], "wb").write(data)
PY

# A TIFF as the Mac stores a picture pasted from Preview, Keynote or Pages (TIFF-only pasteboards are kept as they
# are): big endian, RGBA with associated (premultiplied) alpha, LZW with the horizontal predictor, several strips.
# Written here byte for byte (not with sips) so the fixture does not change with the macOS version.
tiff="$home/pegado.tiff"
python3 - "$tiff" <<'PY'
import struct, sys
w, h, rows_per_strip = 80, 50, 16
def pixel(x, y):
    a = 255 if x < 60 else 255 - (x - 60) * 12
    r, g, b = 40 + x * 2, 200 - y * 3, 120
    return bytes(c * a // 255 for c in (r, g, b)) + bytes([a])
def lzw(data):
    table = {bytes([i]): i for i in range(256)}
    out, buf, nbits, width, nxt = [], 0, 0, 9, 258
    def put(code):
        nonlocal buf, nbits
        buf = (buf << width) | code; nbits += width
        while nbits >= 8:
            nbits -= 8; out.append((buf >> nbits) & 0xFF)
    put(256)
    s = b""
    for byte in data:
        t = s + bytes([byte])
        if t in table:
            s = t; continue
        put(table[s])
        table[t] = nxt; nxt += 1
        # Codes widen when the table reaches 512, 1024, 2048 entries (the decoder, one entry behind, at 511…).
        if nxt in (512, 1024, 2048): width += 1
        if nxt == 4094:
            put(256); table = {bytes([i]): i for i in range(256)}; nxt, width = 258, 9
        s = bytes([byte])
    put(table[s])
    # Reading the last code takes the decoder to `nxt` entries: at 511, 1023 or 2047 it reads the end code wider.
    if nxt in (511, 1023, 2047): width += 1
    put(257)
    if nbits: out.append((buf << (8 - nbits)) & 0xFF)
    return bytes(out)
strips = []
for y0 in range(0, h, rows_per_strip):
    rows = b""
    for y in range(y0, min(h, y0 + rows_per_strip)):
        row = b"".join(pixel(x, y) for x in range(w))
        rows += bytes(row[:4]) + bytes((row[i] - row[i - 4]) & 0xFF for i in range(4, len(row)))
    strips.append(lzw(rows))
entries = [(256, 3, 1, w), (257, 3, 1, h), (258, 3, 4, None), (259, 3, 1, 5), (262, 3, 1, 2), (273, 4, len(strips), None),
           (277, 3, 1, 4), (278, 3, 1, rows_per_strip), (279, 4, len(strips), None), (284, 3, 1, 1), (317, 3, 1, 2), (338, 3, 1, 1)]
ifd_size = 2 + 12 * len(entries) + 4
extra_at = 8 + ifd_size
bits_at = extra_at
offsets_at = bits_at + 8
counts_at = offsets_at + 4 * len(strips)
data_at = counts_at + 4 * len(strips)
offsets, at = [], data_at
for strip in strips:
    offsets.append(at); at += len(strip)
ifd = struct.pack(">H", len(entries))
for tag, typ, count, value in entries:
    if tag == 258: ifd += struct.pack(">HHII", tag, typ, count, bits_at)
    elif tag == 273: ifd += struct.pack(">HHII", tag, typ, count, offsets_at)
    elif tag == 279: ifd += struct.pack(">HHII", tag, typ, count, counts_at)
    elif typ == 3: ifd += struct.pack(">HHIHH", tag, typ, count, value, 0)
    else: ifd += struct.pack(">HHII", tag, typ, count, value)
ifd += struct.pack(">I", 0)
out = b"MM\x00\x2a" + struct.pack(">I", 8) + ifd + struct.pack(">4H", 8, 8, 8, 8)
out += b"".join(struct.pack(">I", o) for o in offsets) + b"".join(struct.pack(">I", len(s)) for s in strips) + b"".join(strips)
open(sys.argv[1], "wb").write(out)
PY
# An SVG file (the Mac app accepts .svg): only a viewBox, so the cores record no pixel size (no `h`) and the card
# takes the drawing's 2:1 proportions.
svg="$home/diagrama.svg"
cat >"$svg" <<'SVG'
<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 60">
  <rect x="0" y="0" width="120" height="60" rx="6" fill="#F2E8C9"/>
  <circle cx="30" cy="30" r="18" fill="#6E4BD8"/>
  <path d="M60 45 L80 15 L100 45 Z" fill="#0A66D9"/>
</svg>
SVG

user board new "Desde la Mac" --intent "fixture" >/dev/null
root="/Desde la Mac"
goal=$(user add note "$root" $'# Objetivo\nBeta privada en marzo con **30 usuarios**.\n- [x] Landing\n- [ ] Invitaciones\nVer [[Roadmap]].' --at 0,0 --color yellow --intent "notas" | id)
risk=$(agent add note "$root" $'**Riesgo: offline**\nTodo vive en el teléfono.' --at 0,260 --color red --intent "riesgos detectados" | id)
link=$(user add link "$root" "https://example.com/articulo" --title "Artículo de referencia" --no-fetch --at 320,0 | id)
video=$(agent add link "$root" "https://www.youtube.com/watch?v=dQw4w9WgXcQ" --title "Demo del producto" --no-fetch --at 320,220 --intent "video" | id)
image=$(user add image "$root" "$png" --title "Captura" --at 680,0 | id)
user add image "$root" "$tiff" --title "Pegado de Vista Previa" --at 1040,0 >/dev/null
user add image "$root" "$svg" --title "Diagrama" --at 1040,260 >/dev/null
column=$(user add column "$root" "Pendientes" --at 680,260 | id)
user add note "$root" "Revisar precios" --in "$column" >/dev/null
agent add note "$root" "Preguntar a soporte" --in "$column" --color purple --intent "preguntas" >/dev/null
# The sub-board card is auto-placed in the first free slot (after the cards above).
user board new "Roadmap" --parent "$root" --intent "fixture" >/dev/null
milestone=$(user add note "$root/Roadmap" $'Hito 1\nPrimera demo' --at 0,0 | id)
user link "$root" --to "$root/Roadmap#$milestone" --at 0,460 >/dev/null
# A sub-board written by the agent: the board, its card and its contents are Claude's (authorship of boards
# must survive Mac -> Android -> Mac too, not only that of cards and connections).
agent board new "Ideas de Claude" --parent "$root" --intent "ideas" >/dev/null
agent add note "$root/Ideas de Claude" "Probar con 5 usuarios" --at 0,0 --color yellow --intent "ideas" >/dev/null
user connect "$goal" "$risk" --label "amenaza" >/dev/null
agent connect "$link" "$video" --label "ver también" --intent "conexiones" >/dev/null
user connect "$goal" "$image" >/dev/null

mkdir -p "$(dirname "$out")"
"$cli" export "$root" --with-children --format lienzo -o "$out"
echo "fixture: $out ($(wc -c <"$out" | tr -d ' ') bytes)"
