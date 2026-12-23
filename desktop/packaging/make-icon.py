#!/usr/bin/env python3
"""Regenerate Oxide Desktop icons from the REAL Oxide brand assets.

Source of truth (copied from the Android codebase brand/ folder):
  packaging/brand/app_icon_ember_1024.png  ember tile + split-O mark
  packaging/brand/logo_mark.svg            split-O mark, transparent

Outputs (committed, so packaging never needs an SVG rasterizer):
  packaging/oxide-desktop.png           512, rounded tile (Linux/AppImage)
  packaging/oxide-desktop.svg           logo mark (hicolor scalable)
  packaging/windows/oxide-desktop.ico   16..256 multi-size (exe + Inno)
  ui/assets/oxide-icon.png              256 rounded tile (favicon/About)
  ui/assets/oxide-logo.svg              logo mark (in-UI)

Requires Pillow. Run from anywhere:  python3 packaging/make-icon.py
"""
import os
import shutil

from PIL import Image, ImageDraw

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
SRC = os.path.join(HERE, "brand", "app_icon_ember_1024.png")
MARK = os.path.join(HERE, "brand", "logo_mark.svg")


def rounded(img, radius_frac=0.22):
    """Apply rounded-corner alpha mask (Windows/Linux tile look)."""
    img = img.convert("RGBA")
    mask = Image.new("L", img.size, 0)
    r = round(img.size[0] * radius_frac)
    ImageDraw.Draw(mask).rounded_rectangle(
        [0, 0, img.size[0] - 1, img.size[1] - 1], radius=r, fill=255)
    img.putalpha(mask)
    return img


def main():
    base = rounded(Image.open(SRC).resize((1024, 1024), Image.LANCZOS))
    out512 = os.path.join(HERE, "oxide-desktop.png")
    base.resize((512, 512), Image.LANCZOS).save(out512)
    ico = os.path.join(HERE, "windows", "oxide-desktop.ico")
    base.save(ico, sizes=[(s, s) for s in (16, 24, 32, 48, 64, 128, 256)])
    ui_png = os.path.join(ROOT, "ui", "assets", "oxide-icon.png")
    os.makedirs(os.path.dirname(ui_png), exist_ok=True)
    base.resize((256, 256), Image.LANCZOS).save(ui_png)
    shutil.copyfile(MARK, os.path.join(HERE, "oxide-desktop.svg"))
    shutil.copyfile(MARK, os.path.join(ROOT, "ui", "assets", "oxide-logo.svg"))
    for p in (out512, ico, ui_png):
        print("wrote", p, os.path.getsize(p), "bytes")


if __name__ == "__main__":
    main()
