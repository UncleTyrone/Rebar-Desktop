"""Rebuilds assets/rebar-logo.rgba, the wordmark the overlay panels draw.

Run from this folder: python make-logo.py
Needs Pillow. Reads the launcher's own wordmark, crops it to its ink and
saves straight (not premultiplied) RGBA8 at a fixed height, 4x the height
the settings menu draws it at, so the canvas only ever scales it down.
"""
from pathlib import Path

from PIL import Image

HERE = Path(__file__).resolve().parent
SOURCE = HERE / ".." / ".." / ".." / "launcher" / "ui" / "intro" / "wordmark-rebar.png"
HEIGHT = 112

image = Image.open(SOURCE).convert("RGBA")
image = image.crop(image.getchannel("A").point(lambda a: 255 if a > 8 else 0).getbbox())
width = round(image.width * HEIGHT / image.height)
# Resize premultiplied so the transparent pixels' colour never bleeds in.
premultiplied = Image.merge("RGBA", [
    Image.composite(channel, Image.new("L", image.size, 0), image.getchannel("A"))
    for channel in image.split()[:3]
] + [image.getchannel("A")])
small = premultiplied.resize((width, HEIGHT), Image.LANCZOS)
out = bytearray()
for r, g, b, a in small.getdata():
    if a:
        r, g, b = (min(255, round(v * 255 / a)) for v in (r, g, b))
    out += bytes((r, g, b, a))
(HERE / "rebar-logo.rgba").write_bytes(bytes(out))
print(f"rebar-logo.rgba {width}x{HEIGHT} {len(out)} bytes")
