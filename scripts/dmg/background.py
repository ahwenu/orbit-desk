#!/usr/bin/env python3
"""Draw the OrbitDesk disk image window background.

Finder shows a still picture behind a disk image window, so the motion is drawn
as a strobe: copies of the app icon spin along an orbit from the app's own
position into the Applications folder, fading in as they travel.

usage: background.py <app icon png> <output dir>
Writes background.png (1x) and background@2x.png. Layout constants here must
match ICON_* in make-dmg.sh.
"""
import math
import random
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

W, H = 680, 440                 # window content size in points
APP = (170, 262)                # icon centers, shared with make-dmg.sh
APPS = (510, 262)
ICON = 112                      # Finder icon size
LABEL_Y = APP[1] + ICON // 2 + 6
FONT_JA = "/System/Library/Fonts/ヒラギノ角ゴシック W6.ttc"
FONT_JA_LIGHT = "/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc"
FONT_TITLE = "/System/Library/Fonts/Avenir Next.ttc"


def lerp(a, b, t):
    return a + (b - a) * t


def radial(size, center, radius, inner, outer):
    """A smooth radial gradient, drawn small and scaled up."""
    w, h = size
    small = Image.new("RGB", (w // 8, h // 8))
    px = small.load()
    cx, cy, r = center[0] / 8, center[1] / 8, radius / 8
    for y in range(small.height):
        for x in range(small.width):
            t = min(1, math.hypot(x - cx, (y - cy) * 1.25) / r)
            t = t * t * (3 - 2 * t)
            px[x, y] = tuple(int(lerp(i, o, t)) for i, o in zip(inner, outer))
    return small.resize(size, Image.BICUBIC)


def glow(size, s, points, color, radius):
    layer = Image.new("RGBA", size, (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    for (x, y, r, a) in points:
        d.ellipse([(x - r) * s, (y - r) * s, (x + r) * s, (y + r) * s], fill=color + (a,))
    return layer.filter(ImageFilter.GaussianBlur(radius * s))


def ellipse_points(center, rx, ry, tilt, start, end, steps):
    c, sn = math.cos(tilt), math.sin(tilt)
    pts = []
    for i in range(steps + 1):
        a = lerp(start, end, i / steps)
        x, y = rx * math.cos(a), ry * math.sin(a)
        pts.append((center[0] + x * c - y * sn, center[1] + x * sn + y * c, a))
    return pts


def draw(s, icon):
    size = (W * s, H * s)
    base = radial(size, (W * s * 0.5, H * s * 0.42), W * s * 0.72, (52, 44, 132), (9, 8, 34)).convert("RGBA")

    # Nebula haze in the icon's violet and blue.
    base.alpha_composite(glow(size, s, [(120, 110, 120, 70), (560, 330, 150, 60), (360, 230, 110, 40)],
                              (118, 92, 255), 48))
    base.alpha_composite(glow(size, s, [(600, 90, 90, 55), (90, 380, 100, 45)], (64, 140, 255), 40))

    # Stars: fixed seed so every build is identical.
    rng = random.Random(7)
    stars = Image.new("RGBA", size, (0, 0, 0, 0))
    d = ImageDraw.Draw(stars)
    for _ in range(170):
        x, y = rng.uniform(0, W), rng.uniform(0, H)
        r = rng.choice([0.45, 0.6, 0.6, 0.8, 1.1])
        a = int(rng.uniform(70, 230))
        d.ellipse([(x - r) * s, (y - r) * s, (x + r) * s, (y + r) * s], fill=(235, 232, 255, a))
    for (x, y) in [(612, 58), (78, 150), (468, 402), (640, 250)]:
        for k, a in [(7, 60), (3.5, 140)]:
            d.line([(x - k) * s, y * s, (x + k) * s, y * s], fill=(240, 236, 255, a), width=max(1, s // 2))
            d.line([x * s, (y - k) * s, x * s, (y + k) * s], fill=(240, 236, 255, a), width=max(1, s // 2))
    base.alpha_composite(stars)

    # The orbit ring, tilted like the icon's: silver, brighter on the near side.
    center = ((APP[0] + APPS[0]) / 2, APP[1] + 4)
    ring = Image.new("RGBA", size, (0, 0, 0, 0))
    rd = ImageDraw.Draw(ring)
    pts = ellipse_points(center, 232, 66, math.radians(-7), 0, 2 * math.pi, 360)
    for (x0, y0, a0), (x1, y1, _) in zip(pts, pts[1:]):
        near = (math.sin(a0) + 1) / 2          # 1 at the front of the ellipse
        alpha = int(lerp(70, 235, near))
        width = lerp(1.6, 4.2, near) * s
        rd.line([x0 * s, y0 * s, x1 * s, y1 * s], fill=(214, 214, 236, alpha), width=round(width))
    base.alpha_composite(ring.filter(ImageFilter.GaussianBlur(5 * s)))
    base.alpha_composite(ring)

    # Platforms under the two icons, sitting on the ring.
    pads = Image.new("RGBA", size, (0, 0, 0, 0))
    pd = ImageDraw.Draw(pads)
    for (x, y) in (APP, APPS):
        pd.ellipse([(x - 74) * s, (y + 34) * s, (x + 74) * s, (y + 62) * s], fill=(150, 130, 255, 90))
    base.alpha_composite(pads.filter(ImageFilter.GaussianBlur(10 * s)))

    # Flight path: the upper arc from the app to the Applications folder.
    arc_c = ((APP[0] + APPS[0]) / 2, APP[1] - 6)
    rx, ry = (APPS[0] - APP[0]) / 2, 148
    path = ellipse_points(arc_c, rx, ry, 0, math.pi, 2 * math.pi, 240)
    trail = Image.new("RGBA", size, (0, 0, 0, 0))
    td = ImageDraw.Draw(trail)
    for i, ((x0, y0, _), (x1, y1, _)) in enumerate(zip(path, path[1:])):
        t = i / (len(path) - 1)
        if t < 0.16 or t > 0.84:
            continue                            # keep clear of the real icons
        u = (t - 0.16) / 0.68
        td.line([x0 * s, y0 * s, x1 * s, y1 * s], fill=(190, 170, 255, int(lerp(20, 210, u))),
                width=round(lerp(1, 3.2, u) * s))
    base.alpha_composite(trail.filter(ImageFilter.GaussianBlur(4 * s)))
    base.alpha_composite(trail)

    # Arrowhead dropping into the Applications folder.
    tip_t = 0.86
    ax, ay, aa = path[int(tip_t * (len(path) - 1))]
    bx, by, _ = path[int(0.82 * (len(path) - 1))]
    ang = math.atan2(ay - by, ax - bx)
    head = Image.new("RGBA", size, (0, 0, 0, 0))
    hd = ImageDraw.Draw(head)
    k = 11
    tri = [(ax + math.cos(ang) * k * 0.6, ay + math.sin(ang) * k * 0.6),
           (ax + math.cos(ang + 2.5) * k, ay + math.sin(ang + 2.5) * k),
           (ax + math.cos(ang - 2.5) * k, ay + math.sin(ang - 2.5) * k)]
    hd.polygon([(x * s, y * s) for x, y in tri], fill=(226, 214, 255, 245))
    base.alpha_composite(head.filter(ImageFilter.GaussianBlur(3 * s)))
    base.alpha_composite(head)

    # Strobe copies of the icon, spinning as they ride the arc.
    for i, t in enumerate([0.24, 0.36, 0.48, 0.60, 0.72]):
        x, y, _ = path[int(t * (len(path) - 1))]
        u = i / 4
        side = lerp(30, 54, math.sin(u * math.pi) * 0.6 + u * 0.4)
        ghost = icon.resize((round(side * s), round(side * s)), Image.LANCZOS)
        # Room for the halo's blur, so it never stops at a square edge.
        pad = 16 * s
        padded = Image.new("RGBA", (ghost.width + 2 * pad, ghost.height + 2 * pad), (0, 0, 0, 0))
        padded.alpha_composite(ghost, (pad, pad))
        ghost = padded.rotate(lerp(-150, 0, u), resample=Image.BICUBIC, expand=True)
        alpha = ghost.getchannel("A").point(lambda v, a=lerp(0.22, 0.95, u): int(v * a))
        ghost.putalpha(alpha)
        # Motion blur on the early, faint copies.
        if u < 0.7:
            ghost = ghost.filter(ImageFilter.GaussianBlur(lerp(1.4, 0.2, u) * s))
        halo = Image.new("RGBA", ghost.size, (170, 150, 255, 0))
        halo.putalpha(alpha.filter(ImageFilter.GaussianBlur(6 * s)).point(lambda v: int(v * 0.55)))
        pos = (round(x * s - ghost.width / 2), round(y * s - ghost.height / 2))
        base.alpha_composite(halo, pos)
        base.alpha_composite(ghost, pos)

    # Label plates. Finder draws icon names in black (light mode) or white
    # (dark mode); this mid violet keeps either readable.
    plates = Image.new("RGBA", size, (0, 0, 0, 0))
    pl = ImageDraw.Draw(plates)
    for (x, _) in (APP, APPS):
        pl.rounded_rectangle([(x - 66) * s, (LABEL_Y - 2) * s, (x + 66) * s, (LABEL_Y + 20) * s],
                             radius=11 * s, fill=(146, 136, 222, 235))
    base.alpha_composite(plates)

    # Type.
    d = ImageDraw.Draw(base)
    title = ImageFont.truetype(FONT_TITLE, 30 * s, index=2)     # Avenir Next Demi Bold
    sub = ImageFont.truetype(FONT_JA, 13 * s)
    hint = ImageFont.truetype(FONT_JA_LIGHT, 12 * s)
    def centered(text, font, y, fill, spacing=0):
        w = d.textlength(text, font=font) + spacing * s * (len(text) - 1)
        x = (W * s - w) / 2
        if spacing:
            for ch in text:
                d.text((x, y * s), ch, font=font, fill=fill)
                x += d.textlength(ch, font=font) + spacing * s
        else:
            d.text((x, y * s), text, font=font, fill=fill)
    centered("OrbitDesk", title, 26, (244, 240, 255, 255), spacing=3)
    centered("軌道にのせて、アプリケーションへ。", sub, 68, (200, 190, 255, 255))
    centered("アイコンを右のフォルダへドラッグするとインストールできます", hint, 396, (182, 174, 232, 255))
    return base.convert("RGB")


def main():
    icon_path, out = Path(sys.argv[1]), Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    icon = Image.open(icon_path).convert("RGBA")
    for s, name in [(1, "background.png"), (2, "background@2x.png")]:
        img = draw(s, icon)
        img.save(out / name, dpi=(72 * s, 72 * s))
    print(out)


if __name__ == "__main__":
    main()
