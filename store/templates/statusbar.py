# statusbar.py <in> <out> : Android emulator captures only. Repaints the right side of the status bar (Wi-Fi /
# cellular icons, which on the emulator carry "!" no-connectivity marks) with clean full Wi-Fi and battery glyphs,
# keeping the app's own pixels untouched below the bar. The clock (10:50, SystemUI demo mode) is left as captured.
import sys
from PIL import Image, ImageDraw
im = Image.open(sys.argv[1]).convert('RGB'); W, H = im.size
portrait = H > W
bar = round(H * (0.054 if portrait else 0.06))
bg = im.getpixel((W // 2, bar // 2))
lum = sum(bg) / 3; fg = (96, 96, 98) if lum > 128 else (222, 222, 224)
d = ImageDraw.Draw(im)
x0 = int(W * (0.70 if H > W else 0.80))
d.rectangle([x0, 0, W, bar], fill=bg)
s = W / 1344 * 0.95 if portrait else W / 2560 * 0.95   # glyph scale (phone 1344 px wide, tablet 2560)
cy = bar * (0.5 if portrait else 0.6); right = W - (W * (0.055 if H > W else 0.03))
# battery
bw, bh = 26 * s, 44 * s
bx = right - bw; by = cy - bh / 2
d.rounded_rectangle([bx, by + 4 * s, bx + bw, by + bh], radius=4 * s, fill=fg)
d.rectangle([bx + bw * .3, by, bx + bw * .7, by + 5 * s], fill=fg)
# Wi-Fi (full): a filled quarter-fan pointing down
wx = bx - 26 * s - 40 * s; wy = cy + 16 * s; r = 38 * s
d.pieslice([wx - r, wy - r, wx + r, wy + r], 225, 315, fill=fg)
im.save(sys.argv[2])
