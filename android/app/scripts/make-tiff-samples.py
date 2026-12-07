#!/usr/bin/env python3
"""Writes the TIFF samples of TiffTest (android/app/src/test/resources/tiff/).

Each sample is a small odd-sized picture (37x23, so strips and 16x16 tiles do not divide it evenly) in one TIFF
variant the Android TIFF reader (app/src/main/kotlin/dev/lienzo/app/Tiff.kt) supports, next to the pixels it must
decode to (`<name>.rgba`: raw RGBA bytes, row-major, as Pillow decodes the TIFF). `unsupported-*.tiff` must be rejected cleanly.
`macos-*.tiff` come from AppKit, as the Mac app stores pasted images (NSImage TIFF: associated alpha).

Needs Pillow, libtiff's tiffcp and, for the AppKit samples, swift. Run from anywhere:
    python3 android/app/scripts/make-tiff-samples.py
"""
import os
import subprocess
import sys
import tempfile

from PIL import Image

here = os.path.dirname(os.path.abspath(__file__))
out = os.path.normpath(os.path.join(here, "../src/test/resources/tiff"))
os.makedirs(out, exist_ok=True)
for f in os.listdir(out):
    os.remove(os.path.join(out, f))

W, H = 37, 23


def rgba():
    im = Image.new("RGBA", (W, H))
    px = im.load()
    for y in range(H):
        for x in range(W):
            a = 255 if x < W - 8 else (x - (W - 8)) * 30  # opaque, then a ramp of alpha on the right
            px[x, y] = (x * 255 // (W - 1), y * 255 // (H - 1), (x * 7 + y * 11) % 256, a)
    return im


src = rgba()
tmp = tempfile.mkdtemp()


def expected(name, image=None):
    """The pixels a sample must decode to (Pillow's own reading of it, unless given), as raw RGBA bytes (row-major)."""
    with open(os.path.join(out, name + ".rgba"), "wb") as f:
        f.write((image or Image.open(os.path.join(out, name + ".tiff"))).convert("RGBA").tobytes())


def pil(name, im, reference=None, **kw):
    im.save(os.path.join(out, name + ".tiff"), **kw)
    expected(name, reference)


def tiffcp(name, base, *args):
    subprocess.run(["tiffcp", *args, os.path.join(tmp, base), os.path.join(out, name + ".tiff")], check=True)
    expected(name)


rgb = src.convert("RGB")
rgb.save(os.path.join(tmp, "rgb.tiff"), compression="raw")
src.save(os.path.join(tmp, "rgba.tiff"), compression="raw")

pil("rgb-none", rgb, compression="raw")
pil("rgba-unassociated-lzw", src, compression="tiff_lzw")
pil("rgb-packbits", rgb, compression="packbits")
pil("rgb-adobe-deflate", rgb, compression="tiff_adobe_deflate")
pil("gray8-lzw", src.convert("L"), compression="tiff_lzw")
# 16-bit gray v * 257 reads back as v (Pillow's own 16-bit to RGBA conversion clips instead of scaling).
pil("gray16", src.convert("L").convert("I").point(lambda v: v * 257).convert("I;16"), reference=src.convert("L"), compression="raw")
pil("bilevel", src.convert("L").point(lambda v: 255 if v > 120 else 0).convert("1"), compression="raw")
pil("palette8", rgb.quantize(colors=40), compression="raw")
pil("cmyk", rgb.convert("CMYK"), compression="raw")
tiffcp("rgb-big-endian", "rgb.tiff", "-B", "-c", "none")
tiffcp("rgb-lzw-predictor-tiled", "rgb.tiff", "-c", "lzw:2", "-t", "-w", "16", "-l", "16")
tiffcp("rgba-deflate-predictor-strips", "rgba.tiff", "-c", "zip:2", "-r", "5")
tiffcp("rgb-planar-packbits", "rgb.tiff", "-p", "separate", "-c", "packbits", "-r", "7")

# 16-bit RGB with a predictor, big endian.
subprocess.run(["magick", os.path.join(tmp, "rgb.tiff"), "-depth", "16", "-compress", "zip",
                "-define", "tiff:predictor=2", "-endian", "MSB", os.path.join(out, "rgb16-deflate-predictor.tiff")], check=True)
expected("rgb16-deflate-predictor")
subprocess.run(["magick", os.path.join(tmp, "rgb.tiff"), "-colorspace", "gray", "-depth", "8",
                "-define", "tiff:photometric=min-is-white", "-compress", "none", os.path.join(out, "gray-white-is-zero.tiff")], check=True)
expected("gray-white-is-zero")
subprocess.run(["magick", os.path.join(tmp, "rgb.tiff"), "-colors", "12", "-depth", "4", "-type", "Palette",
                "-compress", "none", os.path.join(out, "palette4.tiff")], check=True)
expected("palette4")

# Not supported: rejected with TiffFormatException, never a crash.
rgb.save(os.path.join(out, "unsupported-jpeg.tiff"), compression="jpeg")

# AppKit, as the Mac app stores a pasted image (associated alpha), uncompressed and LZW.
swift = r'''
import AppKit
let src = NSImage(contentsOfFile: CommandLine.arguments[1])!
let rep = NSBitmapImageRep(data: src.tiffRepresentation!)!
try! src.tiffRepresentation!.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
try! rep.tiffRepresentation(using: .lzw, factor: 0)!.write(to: URL(fileURLWithPath: CommandLine.arguments[3]))
// Drawn into a premultiplied bitmap, as AppKit renders a copied picture: associated alpha.
let drawn = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: rep.pixelsWide, pixelsHigh: rep.pixelsHigh, bitsPerSample: 8,
                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: drawn)
rep.draw(in: NSRect(x: 0, y: 0, width: rep.pixelsWide, height: rep.pixelsHigh))
NSGraphicsContext.restoreGraphicsState()
try! drawn.tiffRepresentation!.write(to: URL(fileURLWithPath: CommandLine.arguments[4]))
'''
script = os.path.join(tmp, "appkit.swift")
open(script, "w").write(swift)
png = os.path.join(tmp, "src.png")
src.save(png)
subprocess.run(["swift", script, png, os.path.join(out, "macos-nsimage.tiff"), os.path.join(out, "macos-lzw.tiff"),
                os.path.join(out, "macos-premultiplied.tiff")], check=True)
expected("macos-nsimage")
expected("macos-lzw")
expected("macos-premultiplied")

print("\n".join(sorted(os.listdir(out))), file=sys.stderr)
