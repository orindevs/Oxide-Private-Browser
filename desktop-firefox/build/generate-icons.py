#!/usr/bin/env python3
"""Generate Oxide branding icons from the real Oxide logo geometry.

Source of truth: ../home/oxide-logo.svg (identical to Android
assets/icons/ic_oxide_logo.svg) -- two ember arcs, 200x200 viewBox:
  upper  M33.2 88  A60 60 0 0 1 150.8 88   stroke #FF6B2B, width 24
  lower  M49.2 112 A60 60 0 0 0 166.8 112  stroke #E04F16, width 24
Each arc is drawn as the exact stroked outline (outer/inner circle
arcs, butt caps) at 8x and downsampled, so no SVG renderer is needed
and the raster matches the vector instead of approximating it.
(Pre-2026-12-27 version used Pillow ImageDraw.arc with guessed angles
and produced a narrower, shifted mark; do not revert to that.)

Outputs into branding/oxide/ (overlay applied to the ESR tree):
  default16/22/24/32/48/64/128/256/512.png, mozicon128.png,
  about-logo.png, content/about-logo.png (transparent app mark)
  firefox.ico / newwindow.ico   app mark (newwindow: + badge)
  private_browsing.ico          mark on charcoal tile (distinct)
  document.ico / document_pdf.ico  page + mark (pdf: ember band)
  VisualElements_70/150.png     Start tile, charcoal background
  privatebrowsing_70/150.png    private tile, charcoal background
  content/about-logo.svg        verbatim logo SVG
  content/about-wordmark.svg / firefox-wordmark.svg
                                real Android lockup (branding-src/
                                logo_lockup_on_dark.svg, outlined text;
                                firefox- name kept, chrome references it)

Variant icons (private/document/pdf/newwindow badge) are derived from
the same mark; Qasim visual approval owed before first public build.
"""
import math
import shutil
from pathlib import Path

from PIL import Image, ImageDraw

HERE = Path(__file__).resolve().parent
OUT = HERE / "branding" / "oxide"
SS = 8
UPPER = (0xFF, 0x6B, 0x2B, 255)
LOWER = (0xE0, 0x4F, 0x16, 255)
CHARCOAL = (0x12, 0x12, 0x16, 255)
PAGE = (0xF5, 0xF1, 0xEA, 255)
PAGE_EDGE = (0x8A, 0x85, 0x7D, 255)

# Exact arc geometry. Upper: chord y=88 x33.2..150.8 r60, centre below
# chord (sweep over top). Lower: chord y=112 x49.2..166.8, centre above.
# Half-angle asin(11.9398/60)=11.46deg; cos*60=58.8 (half-chord). Checks.
_OFF = math.sqrt(60**2 - 58.8**2)
ARCS = (
    (92.0, 88.0 + _OFF, 180.0 + 11.46, 360.0 - 11.46, UPPER),
    (108.0, 112.0 - _OFF, 11.46, 180.0 - 11.46, LOWER),
)


def _arc_polygon(cx, cy, a0, a1, scale, ox, oy):
    steps = 96
    outer, inner = [], []
    for i in range(steps + 1):
        a = math.radians(a0 + (a1 - a0) * i / steps)
        ca, sa = math.cos(a), math.sin(a)
        outer.append((ox + (cx + 72 * ca) * scale, oy + (cy + 72 * sa) * scale))
        inner.append((ox + (cx + 48 * ca) * scale, oy + (cy + 48 * sa) * scale))
    return outer + inner[::-1]


def draw_logo(size, background=None, pad_ratio=0.0, rounded=False):
    s = size * SS
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    if background:
        if rounded:
            d.rounded_rectangle([0, 0, s - 1, s - 1],
                                radius=int(s * 0.18), fill=background)
        else:
            d.rectangle([0, 0, s, s], fill=background)
    pad = s * pad_ratio
    scale = (s - 2 * pad) / 200.0
    for cx, cy, a0, a1, colour in ARCS:
        d.polygon(_arc_polygon(cx, cy, a0, a1, scale, pad, pad), fill=colour)
    return img.resize((size, size), Image.LANCZOS)


def draw_private(size):
    return draw_logo(size, background=CHARCOAL, pad_ratio=0.10, rounded=True)


def draw_document(size, pdf=False):
    s = size * SS
    img = Image.new("RGBA", (s, s), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    x0, y0, x1, y1 = s * 0.20, s * 0.06, s * 0.80, s * 0.94
    fold = s * 0.18
    d.polygon([(x0, y0), (x1 - fold, y0), (x1, y0 + fold), (x1, y1), (x0, y1)],
              fill=PAGE, outline=PAGE_EDGE, width=max(1, s // 64))
    d.polygon([(x1 - fold, y0), (x1 - fold, y0 + fold), (x1, y0 + fold)],
              fill=PAGE_EDGE)
    # Mark centred on page: logo box 44% of canvas, shifted up for pdf.
    box = s * 0.44
    ox = (s - box) / 2
    oy = (s - box) / 2 - (s * 0.07 if pdf else 0)
    for cx, cy, a0, a1, colour in ARCS:
        d.polygon(_arc_polygon(cx, cy, a0, a1, box / 200.0, ox, oy),
                  fill=colour)
    if pdf:
        ImageDraw.Draw(img).rectangle([x0, s * 0.74, x1, y1], fill=LOWER)
    return img.resize((size, size), Image.LANCZOS)


def draw_newwindow(size):
    s = size * SS
    big = draw_logo(size, pad_ratio=0.06).resize((s, s), Image.LANCZOS)
    d = ImageDraw.Draw(big)
    cx, cy, r = s * 0.78, s * 0.78, s * 0.20
    d.ellipse([cx - r, cy - r, cx + r, cy + r], fill=CHARCOAL,
              outline=PAGE, width=max(1, s // 48))
    w, arm = max(1, int(s * 0.045)), r * 0.55
    d.line([cx - arm, cy, cx + arm, cy], fill=UPPER, width=w)
    d.line([cx, cy - arm, cx, cy + arm], fill=UPPER, width=w)
    return big.resize((size, size), Image.LANCZOS)


def main():
    (OUT / "content").mkdir(parents=True, exist_ok=True)
    for size in (16, 22, 24, 32, 48, 64, 128, 256, 512):
        draw_logo(size).save(OUT / f"default{size}.png")
    draw_logo(128).save(OUT / "mozicon128.png")
    draw_logo(256).save(OUT / "about-logo.png")
    draw_logo(256).save(OUT / "content" / "about-logo.png")
    draw_logo(70, background=CHARCOAL, pad_ratio=0.12).save(
        OUT / "VisualElements_70.png")
    draw_logo(150, background=CHARCOAL, pad_ratio=0.12).save(
        OUT / "VisualElements_150.png")
    draw_private(70).save(OUT / "privatebrowsing_70.png")
    draw_private(150).save(OUT / "privatebrowsing_150.png")
    ico_sizes = [(16, 16), (24, 24), (32, 32), (48, 48), (64, 64),
                 (128, 128), (256, 256)]
    variants = {
        "firefox.ico": draw_logo,
        "newwindow.ico": draw_newwindow,
        "private_browsing.ico": draw_private,
        "document.ico": lambda n: draw_document(n, pdf=False),
        "document_pdf.ico": lambda n: draw_document(n, pdf=True),
    }
    for name, fn in variants.items():
        frames = [fn(n) for n, _ in ico_sizes]
        frames[-1].save(OUT / name, format="ICO", sizes=ico_sizes,
                        append_images=frames[:-1])
    logo_svg = HERE.parent / "home" / "oxide-logo.svg"
    if logo_svg.exists():
        shutil.copyfile(logo_svg, OUT / "content" / "about-logo.svg")
    lockup = HERE / "branding-src" / "logo_lockup_on_dark.svg"
    if lockup.exists():
        shutil.copyfile(lockup, OUT / "content" / "about-wordmark.svg")
        shutil.copyfile(lockup, OUT / "content" / "firefox-wordmark.svg")
    print("icons written to", OUT)


if __name__ == "__main__":
    main()
