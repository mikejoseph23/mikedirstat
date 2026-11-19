#!/usr/bin/env python3
"""Generate the MikeDirStat DMG install-window background art.

Same layout as the MikeDown and LymeScribe installers (600x400 pt content area;
make-dmg.sh sizes the window so all of it shows below the title bar):

    MikeDirStat                    product heading, the icon's graphite
    Disk usage, at a glance        small muted subtitle
    [app]  ──────────▶  [Apps]    Finder paints both icons at the centers below
    Drag MikeDirStat to Applications to install
    ▆▆▆▆▆▆▆▆▆▆▆▆▆▆▆▆▆▆▆▆▆▆▆▆▆    faint treemap strip, a backdrop

Palette comes from the app icon (blue, coral, green, amber, violet, teal tiles
on graphite) over a near-white cool wash, so Finder's black icon labels stay
high contrast in both appearances (the art is opaque).

Renders 1x and 2x natively. make-dmg.sh fuses the pair into a HiDPI TIFF
(tiffutil -cathidpicheck) so Finder reads the art as 600x400 points.

Usage:
    python3 assets/dmg/make-background.py          # writes background.png + background@2x.png here
    python3 assets/dmg/make-background.py --out DIR

Requires Pillow and macOS system fonts (SF Pro; falls back to Helvetica).
Deterministic.
"""

import argparse
import os
from PIL import Image, ImageChops, ImageDraw, ImageFont

BG_TOP     = (250, 251, 253)
BG_BOTTOM  = (232, 236, 243)
TITLE      = (28, 33, 41)      # icon graphite
SUBTITLE   = (96, 106, 122)
CAPTION    = (58, 70, 92)
ARROW_FROM = (64, 120, 250)    # icon blue
ARROW_TO   = (51, 191, 217)    # icon teal

# Icon tile colors, in the order the treemap strip uses them.
BLUE, CORAL, GREEN = (64, 120, 250), (250, 107, 84), (61, 199, 140)
AMBER, VIOLET, TEAL = (252, 194, 61), (158, 115, 245), (51, 191, 217)

W, H = 600, 400
APP_ICON_CENTER  = (150, 196)   # must match APP_POS in make-dmg.sh
APPS_ICON_CENTER = (450, 196)   # must match APPS_POS in make-dmg.sh
ICON_HALF = 64                  # 128 pt icons

TITLE_TEXT    = "MikeDirStat"
SUBTITLE_TEXT = "Disk usage, at a glance"
CAPTION_TEXT  = "Drag MikeDirStat to Applications to install"

# Treemap strip: columns of (relative width, [(relative height, color), ...]).
STRIP = [
    (5.0, [(3, BLUE), (2, TEAL)]),
    (2.2, [(1, CORAL)]),
    (3.0, [(2, GREEN), (1, AMBER), (1, VIOLET)]),
    (4.2, [(1, VIOLET), (2, BLUE)]),
    (1.6, [(2, AMBER), (1, CORAL)]),
    (3.4, [(1, TEAL)]),
    (2.6, [(1, CORAL), (1, GREEN)]),
    (4.6, [(2, BLUE), (1, AMBER), (1, TEAL)]),
    (1.8, [(1, GREEN)]),
    (3.2, [(3, CORAL), (2, VIOLET)]),
]
STRIP_TOP, STRIP_BOTTOM = 352, 400
STRIP_ALPHA = 46


def _font(size, weight=None, opsz=None):
    for path in ("/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Helvetica.ttc",
                 "/Library/Fonts/Arial.ttf"):
        if not os.path.exists(path):
            continue
        try:
            f = ImageFont.truetype(path, size)
        except OSError:
            continue
        if weight:
            try:
                want = {b"Weight": weight, b"Optical Size": opsz}
                f.set_variation_by_axes([
                    max(a["minimum"], min(a["maximum"], want.get(a.get("name")) or a["default"]))
                    for a in f.get_variation_axes()])
            except (OSError, AttributeError, KeyError):
                pass
        return f
    return ImageFont.load_default()


def _gradient(w, h, a, b, vertical=True):
    g = Image.new("RGB", (w, h))
    d = ImageDraw.Draw(g)
    n = h if vertical else w
    for i in range(n):
        t = i / max(1, n - 1)
        c = tuple(round(a[k] + (b[k] - a[k]) * t) for k in range(3))
        d.line([(0, i), (w, i)] if vertical else [(i, 0), (i, h)], fill=c)
    return g


def _centered(draw, text, font, y, w, fill):
    draw.text(((w - draw.textlength(text, font=font)) / 2, y), text, font=font, fill=fill)


def _strip(w, h, s):
    """A faint treemap along the bottom edge, each tile shaded like a cushion (lighter top-left)."""
    layer = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    total = sum(cw for cw, _ in STRIP)
    gap = max(1, s(1.5))
    top, bottom = s(STRIP_TOP), s(STRIP_BOTTOM)
    x = 0.0
    for cw, cells in STRIP:
        x1 = x + cw / total * w
        hsum = sum(ch for ch, _ in cells)
        y = float(top)
        for ch, color in cells:
            y1 = y + ch / hsum * (bottom - top)
            box = (round(x) + gap, round(y) + gap, round(x1) - gap, round(y1) - gap)
            bw, bh = box[2] - box[0], box[3] - box[1]
            if bw > 0 and bh > 0:
                light = tuple(min(255, c + 40) for c in color)
                tile = _gradient(bw, bh, light, color).convert("RGBA")
                tile.putalpha(STRIP_ALPHA)
                layer.alpha_composite(tile, (box[0], box[1]))
            y = y1
        x = x1
    # Fade the strip in from the top so it reads as a backdrop, not a border.
    fade = Image.new("L", (w, h), 255)
    fd = ImageDraw.Draw(fade)
    span = bottom - top
    for i in range(span):
        fd.line([(0, top + i), (w, top + i)], fill=round(255 * min(1.0, 0.35 + i / span)))
    layer.putalpha(ImageChops.multiply(layer.getchannel("A"), fade))
    return layer


def render(scale):
    w, h = W * scale, H * scale

    def s(v):
        return round(v * scale)

    img = _gradient(w, h, BG_TOP, BG_BOTTOM).convert("RGBA")
    img.alpha_composite(_strip(w, h, s))
    img = img.convert("RGB")
    draw = ImageDraw.Draw(img, "RGBA")

    _centered(draw, TITLE_TEXT, _font(s(34), weight=620, opsz=34), s(34), w, TITLE)
    _centered(draw, SUBTITLE_TEXT, _font(s(13), weight=500), s(82), w, SUBTITLE)

    # Arrow from the app slot to the Applications slot: one shape, gradient filled.
    cy = s(APP_ICON_CENTER[1])
    x0 = s(APP_ICON_CENTER[0] + ICON_HALF + 22)
    x1 = s(APPS_ICON_CENTER[0] - ICON_HALF - 22)
    shaft, head_len, head_half = s(5), s(20), s(14)
    mask = Image.new("L", (w, h), 0)
    md = ImageDraw.Draw(mask)
    md.rounded_rectangle([x0, cy - shaft, x1 - head_len + s(2), cy + shaft], radius=shaft, fill=255)
    md.polygon([(x1, cy), (x1 - head_len, cy - head_half), (x1 - head_len, cy + head_half)], fill=255)
    img.paste(_gradient(w, h, ARROW_FROM, ARROW_TO, vertical=False), (0, 0), mask)

    draw = ImageDraw.Draw(img, "RGBA")
    _centered(draw, CAPTION_TEXT, _font(s(15), weight=440), s(310), w, CAPTION)
    return img


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--out", default=os.path.dirname(os.path.abspath(__file__)))
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)
    for name, scale in (("background.png", 1), ("background@2x.png", 2)):
        p = os.path.join(args.out, name)
        render(scale).save(p, optimize=True)
        print(f"wrote {p}")


if __name__ == "__main__":
    main()
