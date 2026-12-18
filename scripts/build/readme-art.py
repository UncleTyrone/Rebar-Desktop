"""Rebar's README art (Rebar's own; README.md is not taken from larp, see sync/larp-sync.py DROP).

    python -I scripts/build/readme-art.py <repo> [<screenshots dir>]

Writes into <repo>/docs/images/readme/:
  banner-<slug>.png  section banner as APNG: full-RGB dusk art + SunsetLoop accent under it
  hero.png           dusk intro crop as APNG with the same accent (hero.jpg kept as the still)
  launcher-*.png     launcher pages with paths/hardware blurred

Needs Pillow and Windows' Segoe UI Black.
One image per header so GitHub cannot put a gap between the art and the accent line.
Still art stays full RGB (APNG); only the accent strip changes each frame.
"""
from __future__ import annotations

import math
import os
import sys

from PIL import Image, ImageDraw, ImageFilter, ImageFont

BANNERS = {
    "release": "Releases: One File",
    "launcher": "The Launcher",
    "docs": "Documentation Hub",
    "quick-start": "5-Step Quick Start",
    "diagnosis": "Fast Self-Diagnosis",
    "bugs": "Reporting Bugs",
    "added": "What's Added in Rebar",
    "sync": "The Sync Program",
    "building": "Building from Source",
    "credits": "Credits & License",
}

# The launcher's Theme.xaml and the wordmark.
NIGHT = (17, 13, 28)
SURFACE2 = (35, 26, 56)
LINE = (58, 43, 82)
PINK = (255, 79, 163)  # Theme PinkColor / New-UiAccentFlowBrush
ORANGE = (255, 184, 92)
VIOLET = (123, 63, 242)
TEAL = (92, 235, 255)  # Theme TealColor
SOFT = (244, 132, 204)  # New-UiAccentFlowBrush soft
MID = (184, 138, 240)  # New-UiAccentFlowBrush mid
OUTLINE = (42, 14, 66)
PALM = (52, 18, 84)
SUN_TOP = (255, 236, 190)
SUN_LOW = (255, 150, 110)

# Launcher SunsetLoop / New-UiAccentFlowBrush (offset 0 == offset 1).
FLOW_STOPS = [
    (0.0, PINK),
    (0.25, MID),
    (0.5, TEAL),
    (0.75, SOFT),
    (1.0, PINK),
]
# SunsetLoop BaseMs = 3600 in Start-UiThemeGradientFlowsOnRoot.
FLOW_MS = 3600
FLOW_FRAMES = 24  # 150 ms/frame -> 3600 ms loop
ACCENT_H = 8  # strip under the art inside the same PNG (no separate image / no markdown gap)

FONT = os.path.join(os.environ.get("WINDIR", r"C:\Windows"), "Fonts", "seguibl.ttf")

W, H = 1600, 150


def lerp(a, b, t):
    return tuple(int(round(a[i] + (b[i] - a[i]) * t)) for i in range(len(a)))


def ramp(stops, t):
    t = min(max(t, 0.0), 1.0)
    for i in range(len(stops) - 1):
        (p0, c0), (p1, c1) = stops[i], stops[i + 1]
        if t <= p1:
            return lerp(c0, c1, (t - p0) / (p1 - p0) if p1 > p0 else 0.0)
    return stops[-1][1]


def gradient(size, stops, vertical):
    w, h = size
    im = Image.new("RGB", size)
    px = im.load()
    n = h if vertical else w
    line = [ramp(stops, i / max(n - 1, 1)) for i in range(n)]
    for y in range(h):
        for x in range(w):
            px[x, y] = line[y] if vertical else line[x]
    return im


def accent_band(width, height, phase):
    """One period of New-UiAccentFlowBrush, scrolled. phase in [0, 1); period tiles cleanly."""
    period = gradient((width, height), FLOW_STOPS, vertical=False)
    strip = Image.new("RGB", (width * 2, height))
    strip.paste(period, (0, 0))
    strip.paste(period, (width, 0))
    ox = int(round((phase % 1.0) * width)) % width
    return strip.crop((ox, 0, ox + width, height))


def with_accent(base, phase, height=ACCENT_H):
    """Art with the SunsetLoop strip appended under it (same file, no markdown gap)."""
    base = base.convert("RGB")
    band = accent_band(base.width, height, phase)
    out = Image.new("RGB", (base.width, base.height + height))
    out.paste(base, (0, 0))
    out.paste(band, (0, base.height))
    return out


def flow_frames(base, frames=FLOW_FRAMES):
    return [with_accent(base, i / float(frames)) for i in range(frames)]


def save_apng(out_path, frames, frames_n=FLOW_FRAMES):
    """Full-RGB animated PNG (APNG). Still art stays crisp; accent scrolls under it."""
    duration = max(1, int(round(FLOW_MS / float(frames_n))))
    frames[0].save(
        out_path,
        save_all=True,
        append_images=frames[1:],
        duration=duration,
        loop=0,
        optimize=False,
        default_image=False,
    )


def palm(draw, x, base, height, scale, color):
    # A leaning trunk and seven fronds, as in the wordmark's palms.
    top = (x + 26 * scale, base - height)
    steps = 14
    for i in range(steps):
        t0, t1 = i / steps, (i + 1) / steps

        def at(t):
            return (x + 26 * scale * (t ** 1.6), base - height * t)

        w = (9 - 5 * t0) * scale
        (ax, ay), (bx, by) = at(t0), at(t1)
        draw.polygon([(ax - w, ay), (ax + w, ay), (bx + w * 0.9, by), (bx - w * 0.9, by)], fill=color)
    for ang, ln in ((-170, 70), (-140, 78), (-105, 60), (-70, 64), (-35, 80), (-8, 72), (25, 58)):
        a = math.radians(ang)
        pts_up, pts_dn = [], []
        for k in range(11):
            t = k / 10
            droop = 26 * scale * t * t
            px_ = top[0] + math.cos(a) * ln * scale * t
            py_ = top[1] + math.sin(a) * ln * scale * t + droop
            half = 9 * scale * math.sin(math.pi * min(t * 1.1, 1.0)) * (1 - 0.25 * t)
            nx, ny = -math.sin(a), math.cos(a)
            pts_up.append((px_ + nx * half, py_ + ny * half))
            pts_dn.append((px_ - nx * half, py_ - ny * half))
        draw.polygon(pts_up + pts_dn[::-1], fill=color)
    draw.ellipse([top[0] - 7 * scale, top[1] - 6 * scale, top[0] + 7 * scale, top[1] + 6 * scale], fill=color)


def banner(title):
    """Full dusk artwork at output size. Accent is appended later as APNG frames."""
    ss = 2  # drawn at twice the size, then reduced, for smooth edges
    w, h = W * ss, H * ss
    im = gradient((w, h), [(0.0, NIGHT), (0.55, SURFACE2), (1.0, NIGHT)], vertical=False).convert("RGBA")
    d = ImageDraw.Draw(im)

    # The setting sun on its horizon, left: glow, banded disc, reflection lines.
    cx, horizon, r = 120 * ss, 112 * ss, 62 * ss
    glow = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    ImageDraw.Draw(glow).ellipse([cx - r * 1.7, horizon - r * 1.7, cx + r * 1.7, horizon + r * 1.7], fill=PINK + (90,))
    glow = glow.filter(ImageFilter.GaussianBlur(26 * ss))
    im.alpha_composite(glow)
    sun = gradient((2 * r, r), [(0.0, SUN_TOP), (0.65, ORANGE), (1.0, SUN_LOW)], vertical=True).convert("RGBA")
    mask = Image.new("L", (2 * r, r), 0)
    md = ImageDraw.Draw(mask)
    md.ellipse([0, 0, 2 * r, 2 * r], fill=255)
    for i, y in enumerate(range(int(r * 0.45), r, int(11 * ss))):  # the retro cut lines, thicker toward the horizon
        md.rectangle([0, y, 2 * r, y + int((3.5 + 1.2 * i) * ss)], fill=0)
    im.paste(sun, (cx - r, horizon - r), mask)
    for i, (half, dy) in enumerate(((48, 9), (36, 17), (26, 25), (16, 32))):  # thin reflection lines
        col = lerp(ORANGE, NIGHT, 0.25 + 0.17 * i)
        d.line([(cx - half * ss, horizon + dy * ss), (cx + half * ss, horizon + dy * ss)], fill=col + (255,), width=2 * ss)

    # The palms stand on the bottom edge of the art (trunks run off it), their crowns where they were.
    ground = h + 4 * ss
    palm(d, 214 * ss, ground, ground - horizon + 62 * ss, 0.72 * ss, PALM + (255,))
    palm(d, w - 120 * ss, ground, ground - (horizon + 2 * ss) + 66 * ss, 0.8 * ss, PALM + (255,))
    palm(d, w - 176 * ss, ground, ground - (horizon + 2 * ss) + 46 * ss, 0.58 * ss, lerp(PALM, SURFACE2, 0.35) + (255,))

    # The title: wordmark fill (violet, pink, orange) with dark outline and soft glow.
    size = 74 * ss
    font = ImageFont.truetype(FONT, size)
    x0, y0 = 300 * ss, 0
    box = d.textbbox((0, 0), title, font=font, stroke_width=5 * ss)
    # Centre the capital letters on the art's middle (the same baseline on every banner;
    # descenders such as g and p hang below it).
    cap = d.textbbox((0, 0), "H", font=font)
    y0 = h // 2 - (cap[1] + cap[3]) // 2
    tmask = Image.new("L", (w, h), 0)
    ImageDraw.Draw(tmask).text((x0, y0), title, font=font, fill=255)
    omask = Image.new("L", (w, h), 0)
    ImageDraw.Draw(omask).text((x0, y0), title, font=font, fill=255, stroke_width=5 * ss, stroke_fill=255)
    halo = Image.new("RGBA", (w, h), PINK + (0,))
    halo.putalpha(omask.filter(ImageFilter.GaussianBlur(14 * ss)).point(lambda v: int(v * 0.55)))
    im.alpha_composite(halo)
    im.paste(Image.new("RGBA", (w, h), OUTLINE + (255,)), (0, 0), omask)
    tb = (y0 + box[1] + 5 * ss, y0 + box[3] - 5 * ss)
    fill = Image.new("RGB", (w, h))
    col = gradient((1, tb[1] - tb[0]), [(0.0, VIOLET), (0.48, PINK), (0.78, (255, 128, 120)), (1.0, ORANGE)], vertical=True)
    fill.paste(col.resize((w, tb[1] - tb[0])), (0, tb[0]))
    fill.paste(col.getpixel((0, 0)), (0, 0, w, tb[0]))
    fill.paste(col.getpixel((0, col.height - 1)), (0, tb[1], w, h))
    im.paste(fill.convert("RGBA"), (0, 0), tmask)

    d.line([(0, 0), (w, 0)], fill=LINE + (255,), width=ss)
    return im.resize((W, H), Image.LANCZOS).convert("RGB")


def blurred(im, boxes, radius=9):
    im = im.copy()
    for box in boxes:
        part = im.crop(box)
        small = part.resize((max(1, part.width // 10), max(1, part.height // 10)), Image.BILINEAR)
        part = small.resize(part.size, Image.BILINEAR).filter(ImageFilter.GaussianBlur(radius))
        im.paste(part, box)
    return im


def main():
    if len(sys.argv) not in (2, 3):
        print(__doc__)
        return 2
    repo = sys.argv[1]
    out = os.path.join(repo, "docs", "images", "readme")
    os.makedirs(out, exist_ok=True)

    print("banners (APNG: still art + accent under it)...")
    for slug, title in BANNERS.items():
        still = banner(title)
        path = os.path.join(out, "banner-%s.png" % slug)
        save_apng(path, flow_frames(still))
        print("  %s" % path)

    hero_still = os.path.join(out, "hero.jpg")
    if os.path.isfile(hero_still):
        print("hero.png (APNG over hero.jpg)...")
        save_apng(os.path.join(out, "hero.png"), flow_frames(Image.open(hero_still).convert("RGB")))

    # Drop GIF headers and the old separate strip — README points at the PNGs.
    for name in list(os.listdir(out)):
        path = os.path.join(out, name)
        drop = False
        if name == "accent-flow.gif" or name == "hero.gif":
            drop = True
        elif name.startswith("banner-") and name.endswith(".gif"):
            drop = True
        elif name in ("launcher-live.gif", "launcher.gif") or name.startswith("_inspect_"):
            drop = True
        if drop:
            try:
                os.remove(path)
                print("removed %s" % name)
            except OSError:
                pass

    if len(sys.argv) == 3 and not os.path.isfile(os.path.join(sys.argv[2], "Launcher_Intro.png")):
        print("no Launcher_*.png in %s: the screenshots in readme/ are left as they are" % sys.argv[2])
    elif len(sys.argv) == 3:
        src = sys.argv[2]
        intro = Image.open(os.path.join(src, "Launcher_Intro.png")).convert("RGB")
        crop = intro.crop((0, 70, intro.width, 760))
        crop.save(os.path.join(out, "hero.jpg"), quality=88, optimize=True, progressive=True)
        save_apng(os.path.join(out, "hero.png"), flow_frames(crop))
        play = Image.open(os.path.join(src, "Launcher_Play.png")).convert("RGB")
        play = blurred(play, [(500, 577, 792, 598), (424, 670, 619, 702), (424, 718, 619, 750), (326, 804, 800, 840)])
        play.save(os.path.join(out, "launcher-play.png"), optimize=True)
        gs = Image.open(os.path.join(src, "Launcher_GameSettings.png")).convert("RGB")
        gs.save(os.path.join(out, "launcher-game-settings.png"), optimize=True)

    for f in sorted(os.listdir(out)):
        print("%-32s %7d bytes" % (f, os.path.getsize(os.path.join(out, f))))
    return 0


if __name__ == "__main__":
    sys.exit(main())
