"""Rebar's launcher gallery for the README (README.md is Rebar's own).

    python -I scripts/build/launcher-gallery.py <repo> <shots dir>

<shots dir> is what scripts/build/launcher-shots.ps1 wrote (full-size PNGs and manifest.tsv). This script

  * shrinks every picture to a 900 px wide JPEG in <repo>/docs/images/readme/launcher-<name>.jpg (the old
    launcher-*.png and launcher-*.jpg there are removed first), and
  * rewrites the gallery in <repo>/README.md between <!-- launcher-gallery:start --> and
    <!-- launcher-gallery:end -->: two pictures per row, each with its title and a one-line description.

Needs Pillow.
"""
from __future__ import annotations

import html
import os
import re
import sys

from PIL import Image

WIDTH = 900
QUALITY = 88
IMG_DIR = "docs/images/readme"
COLUMNS = 2


def read_manifest(shots):
    rows = []
    with open(os.path.join(shots, "manifest.tsv"), encoding="utf-8") as f:
        for line in f.read().splitlines():
            name, title, caption = (line.split("\t") + ["", ""])[:3]
            rows.append((name, title, caption))
    return rows


def file_of(name):
    return "launcher-%s.jpg" % name


def shrink(src, dst):
    im = Image.open(src).convert("RGB")
    if im.width > WIDTH:
        im = im.resize((WIDTH, round(im.height * WIDTH / im.width)), Image.LANCZOS)
    im.save(dst, "JPEG", quality=QUALITY, subsampling=0, optimize=True, progressive=True)


def build_gallery(rows):
    width = 100 // COLUMNS
    out = ["<table>"]
    for i in range(0, len(rows), COLUMNS):
        cells = []
        for name, title, caption in rows[i:i + COLUMNS]:
            path = "%s/%s" % (IMG_DIR, file_of(name))
            cells.append(
                '<td width="%d%%" valign="top"><a href="%s"><img src="%s" alt="%s" width="100%%"></a><br>'
                "<b>%s</b><br><sub>%s</sub></td>"
                % (width, path, path, html.escape(title, quote=True), html.escape(title, quote=False), html.escape(caption, quote=False))
            )
        while len(cells) < COLUMNS:
            cells.append('<td width="%d%%"></td>' % width)
        out.append("<tr>" + "".join(cells) + "</tr>")
    out.append("</table>")
    out.append("")
    out.append("<sub>Click a picture for the full size. Folder paths and hardware on the machine that took them are blurred.</sub>")
    return "\n".join(out) + "\n"


def replace_block(text, tag, body):
    start, end = "<!-- %s:start -->" % tag, "<!-- %s:end -->" % tag
    pattern = re.compile(re.escape(start) + r".*?" + re.escape(end), re.S)
    if not pattern.search(text):
        raise SystemExit("README.md has no %s ... %s block" % (start, end))
    return pattern.sub(lambda m: start + "\n" + body + end, text)


def main():
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    repo, shots = sys.argv[1], sys.argv[2]
    rows = read_manifest(shots)
    out_dir = os.path.join(repo, *IMG_DIR.split("/"))
    for f in os.listdir(out_dir):
        if re.match(r"launcher-.*\.(png|jpg)$", f):
            os.remove(os.path.join(out_dir, f))
    for name, _, _ in rows:
        shrink(os.path.join(shots, name + ".png"), os.path.join(out_dir, file_of(name)))
    readme = os.path.join(repo, "README.md")
    with open(readme, "rb") as f:
        raw = f.read().decode("utf-8")
    crlf = "\r\n" in raw
    text = raw.replace("\r\n", "\n")
    text = replace_block(text, "launcher-gallery", build_gallery(rows))
    if crlf:
        text = text.replace("\n", "\r\n")
    with open(readme, "wb") as f:
        f.write(text.encode("utf-8"))
    total = sum(os.path.getsize(os.path.join(out_dir, f)) for f in os.listdir(out_dir) if f.startswith("launcher-"))
    print("%d pictures, %.1f MB, README.md updated" % (len(rows), total / 1048576))
    return 0


if __name__ == "__main__":
    sys.exit(main())
