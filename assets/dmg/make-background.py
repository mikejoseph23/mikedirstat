#!/usr/bin/env python3
"""Generate a macOS DMG install-window background from a small JSON config.

Layout (600x400 pt content area; the layout script sizes the Finder window so
all of it shows below the title bar):

    <Name>                         heading, the icon's deep colour, SF Pro 34 pt
    <subtitle>                     small muted subtitle
    [app]  ──────────▶  [Apps]     Finder paints both icons at the centres below
    Drag <Name> to Applications to install
    ○   ▭   ▤   ▦   ○   ...        very faint, evenly spaced glyph row (a backdrop)

The art is opaque and light, so Finder's black icon labels read in both light
and dark appearance. The arrow is one shape drawn into a mask and filled with
a gradient, so shaft and head never double up. 1x and 2x are both rendered
natively (never a downscale); the layout script fuses them into a HiDPI TIFF.

Config (JSON; colours are "#rrggbb" or [r, g, b]):

    {
      "name": "MikeDown",                       required
      "subtitle": "WYSIWYG markdown editor",    optional
      "caption": "...",                         default "Drag <name> to Applications to install"
      "colors": {"bg_top", "bg_bottom", "title", "subtitle", "caption",
                 "arrow_from", "arrow_to", "glyph"},
      "glyphs": {
        "style": "text" | "shape",
        "items": ["#", "**", ...] (text) or ["folder", "treemap", ...] (shape),
        "alphas": [40, 28],                     even/odd glyph alpha (0-255)
        "y": 360 (text: top of the text) | 368 (shape: centre),
        "margin": 44,                           first/last glyph centre from the edge
        "size": 18, "font": "mono" | "sans",    text only
        "unit": 10, "line": 1.4                 shape only: half-size and stroke, pt
      },
      "glyph_hook": "my_glyphs.py",             optional, relative to the config;
                                                defines draw_glyph(d, kind, cx, cy, u, lw)
                                                and returns True when it drew `kind`
      "layout": {"app": [150, 196], "apps": [450, 196], "icon_size": 128},
      "arrow_supersample": 4,                   1 = no supersampling (MikeDown's art)
      "arrow_gradient": "arrow"                 "window" spreads the gradient across the whole
                                                width, so the arrow shows only its middle
                                                (MikeDown's and VidVault's art)
    }

Built-in shape glyphs (white on a mask, centred, about 2u wide):
    play photo film grid frames           media (VidVault)
    folder treemap bars pie disk doc      files and storage

Usage:
    python3 make-background.py --config dmg-style.json --out assets/dmg
    python3 make-background.py --config dmg-style.json --out /tmp/x --preview   # also writes preview@2x.png
                                                                              # with placeholder icons

Requires Pillow and the macOS system fonts (SF Pro / SF Mono; falls back to
Helvetica / Menlo). Deterministic.
"""

import argparse
import importlib.util
import json
import math
import os
import sys

from PIL import Image, ImageDraw, ImageFont

W, H = 600, 400
SCALE = 2

DEFAULT_COLORS = {
    "bg_top": (250, 250, 255), "bg_bottom": (234, 236, 250),
    "title": (30, 34, 70), "subtitle": (100, 104, 140), "caption": (72, 78, 130),
    "arrow_from": (110, 110, 230), "arrow_to": (90, 150, 238), "glyph": (100, 104, 200),
}


# -- helpers --------------------------------------------------------------------

def _rgb(v):
    if isinstance(v, str):
        v = v.lstrip("#")
        return tuple(int(v[i:i + 2], 16) for i in (0, 2, 4))
    return tuple(int(c) for c in v)


def _font(size, weight=None, mono=False, opsz=None):
    paths = (["/System/Library/Fonts/SFNSMono.ttf", "/System/Library/Fonts/Menlo.ttc"] if mono else
             ["/System/Library/Fonts/SFNS.ttf", "/System/Library/Fonts/Helvetica.ttc",
              "/Library/Fonts/Arial.ttf"])
    for path in paths:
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


def _gradient(w, h, a, b, vertical):
    g = Image.new("RGB", (w, h))
    d = ImageDraw.Draw(g)
    n = h if vertical else w
    for i in range(n):
        t = i / max(1, n - 1)
        c = tuple(round(a[k] + (b[k] - a[k]) * t) for k in range(3))
        d.line([(0, i), (w, i)] if vertical else [(i, 0), (i, h)], fill=c)
    return g


def _centered(draw, text, font, y, w, fill):
    tw = draw.textlength(text, font=font)
    draw.text(((w - tw) / 2, y), text, font=font, fill=fill)


# -- built-in shape glyphs (draw in 255 on an "L" mask) -------------------------

def builtin_glyph(d, kind, cx, cy, u, lw):
    if kind == "play":       # a play triangle in a circle
        d.ellipse([cx - u, cy - u, cx + u, cy + u], outline=255, width=lw)
        r = u * 0.42
        d.polygon([(cx - r * 0.6, cy - r), (cx + r, cy), (cx - r * 0.6, cy + r)], fill=255)
    elif kind == "photo":    # frame, sun, hills
        x0, y0, x1, y1 = cx - u * 1.15, cy - u * 0.85, cx + u * 1.15, cy + u * 0.85
        d.rounded_rectangle([x0, y0, x1, y1], radius=u * 0.18, outline=255, width=lw)
        s = u * 0.2
        d.ellipse([x1 - u * 0.62 - s, y0 + u * 0.42 - s, x1 - u * 0.62 + s, y0 + u * 0.42 + s], fill=255)
        d.line([(x0 + lw, y1 - u * 0.3), (cx - u * 0.35, cy - u * 0.05), (cx + u * 0.15, cy + u * 0.4),
                (cx + u * 0.45, cy + u * 0.15), (x1 - lw, y1 - u * 0.25)], fill=255, width=lw, joint="curve")
    elif kind == "film":     # film strip with sprocket holes
        x0, y0, x1, y1 = cx - u * 0.85, cy - u * 1.1, cx + u * 0.85, cy + u * 1.1
        d.rounded_rectangle([x0, y0, x1, y1], radius=u * 0.14, outline=255, width=lw)
        d.rectangle([cx - u * 0.38, y0 + u * 0.3, cx + u * 0.38, y1 - u * 0.3], outline=255, width=lw)
        h = u * 0.13
        for k in range(4):
            hy = y0 + u * 0.38 + k * (y1 - y0 - u * 0.76) / 3
            for hx in (x0 + u * 0.24, x1 - u * 0.24):
                d.rectangle([hx - h, hy - h, hx + h, hy + h], fill=255)
    elif kind == "grid":     # 2x2 wall of tiles
        g, t = u * 0.16, u * 0.84
        for dx in (-1, 1):
            for dy in (-1, 1):
                tx, ty = cx + dx * (g + t / 2), cy + dy * (g + t / 2)
                d.rounded_rectangle([tx - t / 2, ty - t / 2, tx + t / 2, ty + t / 2],
                                    radius=u * 0.14, outline=255, width=lw)
    elif kind == "frames":   # two stacked frames
        d.rounded_rectangle([cx - u * 0.75, cy - u * 0.95, cx + u * 1.15, cy + u * 0.45],
                            radius=u * 0.16, outline=255, width=lw)
        d.rounded_rectangle([cx - u * 1.15, cy - u * 0.5, cx + u * 0.75, cy + u * 0.95],
                            radius=u * 0.16, outline=255, width=lw)
    elif kind == "folder":   # folder with a tab
        x0, y0, x1, y1 = cx - u * 1.15, cy - u * 0.62, cx + u * 1.15, cy + u * 0.85
        d.rounded_rectangle([x0, y0, x1, y1], radius=u * 0.16, outline=255, width=lw)
        d.line([(x0 + u * 0.1, y0 + lw / 2), (x0 + u * 0.25, y0 - u * 0.32), (x0 + u * 0.85, y0 - u * 0.32),
                (x0 + u * 1.05, y0 + lw / 2)], fill=255, width=lw, joint="curve")
        d.line([(x0 + lw, y0 + u * 0.38), (x1 - lw, y0 + u * 0.38)], fill=255, width=lw)
    elif kind == "treemap":  # nested rectangles, a treemap
        x0, y0, x1, y1 = cx - u * 1.1, cy - u * 0.9, cx + u * 1.1, cy + u * 0.9
        d.rounded_rectangle([x0, y0, x1, y1], radius=u * 0.14, outline=255, width=lw)
        xm = x0 + (x1 - x0) * 0.55
        ym = y0 + (y1 - y0) * 0.45
        d.line([(xm, y0), (xm, y1)], fill=255, width=lw)
        d.line([(xm, ym), (x1, ym)], fill=255, width=lw)
        d.line([(x0, y0 + (y1 - y0) * 0.68), (xm, y0 + (y1 - y0) * 0.68)], fill=255, width=lw)
        xq = xm + (x1 - xm) * 0.5
        d.line([(xq, ym), (xq, y1)], fill=255, width=lw)
    elif kind == "bars":     # bar chart, outlined
        bw = u * 0.5
        base = cy + u * 0.95
        for i, frac in enumerate((0.55, 1.0, 0.75, 0.4)):
            bx = cx - u * 1.15 + i * (bw + u * 0.1)
            d.rounded_rectangle([bx, base - u * 1.9 * frac, bx + bw, base], radius=u * 0.1, outline=255, width=lw)
    elif kind == "pie":      # pie chart with one wedge pulled out
        r = u * 0.95
        d.ellipse([cx - r, cy - r, cx + r, cy + r], outline=255, width=lw)
        d.line([(cx, cy), (cx, cy - r)], fill=255, width=lw)
        a = math.radians(-90 + 125)
        d.line([(cx, cy), (cx + r * math.cos(a), cy + r * math.sin(a))], fill=255, width=lw)
        o = u * 0.12
        d.pieslice([cx - r + o, cy - r - o, cx + r + o, cy + r - o], -90, -90 + 125, fill=255)
    elif kind == "disk":     # drive: a box with a slot and a light
        x0, y0, x1, y1 = cx - u * 1.15, cy - u * 0.6, cx + u * 1.15, cy + u * 0.6
        d.rounded_rectangle([x0, y0, x1, y1], radius=u * 0.26, outline=255, width=lw)
        d.line([(x0 + u * 0.4, cy), (cx + u * 0.15, cy)], fill=255, width=lw)
        s = u * 0.16
        d.ellipse([x1 - u * 0.5 - s, cy - s, x1 - u * 0.5 + s, cy + s], fill=255)
    elif kind == "doc":      # page with a folded corner and lines
        x0, y0, x1, y1 = cx - u * 0.8, cy - u * 1.05, cx + u * 0.8, cy + u * 1.05
        f = u * 0.5
        d.line([(x0, y0), (x1 - f, y0), (x1, y0 + f), (x1, y1), (x0, y1), (x0, y0)],
               fill=255, width=lw, joint="curve")
        d.line([(x1 - f, y0), (x1 - f, y0 + f), (x1, y0 + f)], fill=255, width=lw)
        for k in range(3):
            ly = cy - u * 0.05 + k * u * 0.38
            d.line([(x0 + u * 0.35, ly), (x1 - u * 0.35 - (u * 0.4 if k == 2 else 0), ly)], fill=255, width=lw)
    else:
        return False
    return True


# -- render ---------------------------------------------------------------------

def load_config(path):
    with open(path) as f:
        cfg = json.load(f)
    if "name" not in cfg:
        sys.exit("make-background: config needs a \"name\"")
    colors = dict(DEFAULT_COLORS)
    colors.update({k: _rgb(v) for k, v in cfg.get("colors", {}).items()})
    cfg["colors"] = colors
    cfg.setdefault("caption", f"Drag {cfg['name']} to Applications to install")
    hook = None
    if cfg.get("glyph_hook"):
        hp = os.path.join(os.path.dirname(os.path.abspath(path)), cfg["glyph_hook"])
        spec = importlib.util.spec_from_file_location("dmg_glyph_hook", hp)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        hook = mod.draw_glyph
    cfg["_hook"] = hook
    return cfg


def _draw_text_glyphs(img, g, c, scale):
    def s(v):
        return round(v * scale)
    items = g["items"]
    font = _font(s(g.get("size", 18)), mono=g.get("font", "mono") == "mono")
    layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
    ld = ImageDraw.Draw(layer)
    w = img.size[0]
    margin = s(g.get("margin", 44))
    step = (w - 2 * margin) / max(1, len(items) - 1)
    a_even, a_odd = g.get("alphas", [40, 28])
    for i, t in enumerate(items):
        tw = ld.textlength(t, font=font)
        ld.text((margin + i * step - tw / 2, s(g.get("y", 360))), t, font=font,
                fill=c["glyph"] + (a_even if i % 2 == 0 else a_odd,))
    return Image.alpha_composite(img, layer)


def _draw_shape_glyphs(img, g, c, scale, sup, hook):
    w, h = img.size
    k = scale * sup
    items = g["items"]
    gy, margin, u = g.get("y", 368), g.get("margin", 44), g.get("unit", 10)
    lw = max(1, round(g.get("line", 1.4) * k))
    a_even, a_odd = g.get("alphas", [34, 24])
    step = (W - 2 * margin) / max(1, len(items) - 1)
    mask_hi = Image.new("L", (W * k, H * k), 0)
    md = ImageDraw.Draw(mask_hi)
    for i, kind in enumerate(items):
        cx, cy = (margin + i * step) * k, gy * k
        if not ((hook and hook(md, kind, cx, cy, u * k, lw)) or builtin_glyph(md, kind, cx, cy, u * k, lw)):
            sys.exit(f"make-background: unknown glyph '{kind}' (add it in a glyph_hook)")
    mask = mask_hi.resize((w, h), Image.LANCZOS)
    # Per-glyph alpha: scale the mask within each glyph's column (half a step wide each side).
    alpha = Image.new("L", (w, h), 0)
    half = step / 2 * scale
    for i in range(len(items)):
        x = (margin + i * step) * scale
        box = (max(0, round(x - half)), 0, min(w, round(x + half)), h)
        a = a_even if i % 2 == 0 else a_odd
        alpha.paste(mask.crop(box).point(lambda v, a=a: v * a // 255), box)
    layer = Image.new("RGBA", (w, h), c["glyph"] + (0,))
    layer.putalpha(alpha)
    return Image.alpha_composite(img, layer)


def render(cfg, scale):
    c = cfg["colors"]
    lay = cfg.get("layout", {})
    app_c, apps_c = lay.get("app", [150, 196]), lay.get("apps", [450, 196])
    icon_half = lay.get("icon_size", 128) // 2
    sup = cfg.get("arrow_supersample", 4)
    w, h = W * scale, H * scale

    def s(v):
        return round(v * scale)

    img = _gradient(w, h, c["bg_top"], c["bg_bottom"], vertical=True).convert("RGBA")

    g = cfg.get("glyphs")
    if g and g.get("items"):
        if g.get("style", "text") == "text":
            img = _draw_text_glyphs(img, g, c, scale)
        else:
            img = _draw_shape_glyphs(img, g, c, scale, max(1, sup), cfg["_hook"])
    draw = ImageDraw.Draw(img, "RGBA")

    _centered(draw, cfg["name"], _font(s(34), weight=580, opsz=34), s(34), w, c["title"])
    if cfg.get("subtitle"):
        _centered(draw, cfg["subtitle"], _font(s(13), weight=500), s(82), w, c["subtitle"])

    # Arrow from the app slot to the Applications slot, as a single masked shape.
    k = scale * max(1, sup)
    cy = app_c[1] * k
    x0 = (app_c[0] + icon_half + 22) * k
    x1 = (apps_c[0] - icon_half - 22) * k
    shaft, head_len, head_half = 5 * k, 20 * k, 14 * k
    amask = Image.new("L", (W * k, H * k), 0)
    ad = ImageDraw.Draw(amask)
    ad.rounded_rectangle([x0, cy - shaft, x1 - head_len + 2 * k, cy + shaft], radius=shaft, fill=255)
    ad.polygon([(x1, cy), (x1 - head_len, cy - head_half), (x1 - head_len, cy + head_half)], fill=255)
    if k != scale:
        amask = amask.resize((w, h), Image.LANCZOS)
    if cfg.get("arrow_gradient", "arrow") == "window":   # MikeDown/VidVault: only the middle of it shows
        grad = _gradient(w, h, c["arrow_from"], c["arrow_to"], vertical=False)
    else:                                                # full from..to across the arrow itself
        ax0, ax1 = round(x0 * scale / k), round(x1 * scale / k)
        grad = Image.new("RGB", (w, h), c["arrow_to"])
        grad.paste(c["arrow_from"], (0, 0, ax0, h))
        grad.paste(_gradient(ax1 - ax0, h, c["arrow_from"], c["arrow_to"], vertical=False), (ax0, 0))
    img.paste(grad, (0, 0), amask)

    draw = ImageDraw.Draw(img, "RGBA")
    _centered(draw, cfg["caption"], _font(s(15), weight=440), s(316), w, c["caption"])
    return img.convert("RGB")


def preview(cfg, img2x):
    """The 2x art with grey placeholder icons and labels where Finder will put them."""
    im = img2x.copy()
    d = ImageDraw.Draw(im)
    lay = cfg.get("layout", {})
    half = lay.get("icon_size", 128)          # 2x
    f = _font(26)
    for (x, y), label in ((lay.get("app", [150, 196]), f"{cfg['name']}.app"),
                          (lay.get("apps", [450, 196]), "Applications")):
        X, Y = x * 2, y * 2
        d.rounded_rectangle([X - half + 16, Y - half + 16, X + half - 16, Y + half - 16], radius=40, fill=(150, 150, 160))
        tw = d.textlength(label, font=f)
        d.text((X - tw / 2, Y + half + 6), label, font=f, fill=(0, 0, 0))
    return im


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--config", required=True, help="JSON config (see above)")
    ap.add_argument("--out", required=True, help="output folder for background.png and background@2x.png")
    ap.add_argument("--preview", action="store_true", help="also write preview@2x.png with placeholder icons")
    args = ap.parse_args()
    cfg = load_config(args.config)
    os.makedirs(args.out, exist_ok=True)
    img2x = render(cfg, SCALE)
    outs = [("background.png", render(cfg, 1)), ("background@2x.png", img2x)]
    if args.preview:
        outs.append(("preview@2x.png", preview(cfg, img2x)))
    for name, im in outs:
        p = os.path.join(args.out, name)
        im.save(p, optimize=True)
        print(f"wrote {p} ({im.width}x{im.height})")


if __name__ == "__main__":
    main()
