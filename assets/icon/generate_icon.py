#!/usr/bin/env python3
"""Regenerate Shaghal's Android launcher icons from the original icon.

The original 1024x1024 icon (UserJoo9/Shaghal, Apache-2.0) is kept as
assets/icon/icon.png locally and as icon.png.b64 in the repository,
because PNG binaries cannot ride the text snapshot push that publishes
this repo. CI decodes the base64 and runs this script to produce every
density: legacy square, round (circle-cropped) and adaptive foreground
(the original artwork already carries its own padding, so the full
icon sits inside the adaptive safe zone).
"""
import base64
import os

from PIL import Image, ImageDraw

ROOT = os.path.join(os.path.dirname(__file__), "..", "..")
RES = os.path.join(ROOT, "android", "app", "src", "main", "res")
ICON_DIR = os.path.join(ROOT, "assets", "icon")

DENSITIES = {
    "mdpi": (48, 108),
    "hdpi": (72, 162),
    "xhdpi": (96, 216),
    "xxhdpi": (144, 324),
    "xxxhdpi": (192, 432),
}


def load_icon() -> Image.Image:
    png = os.path.join(ICON_DIR, "icon.png")
    if not os.path.exists(png):
        with open(os.path.join(ICON_DIR, "icon.png.b64"), "rb") as f:
            data = base64.b64decode(f.read())
        with open(png, "wb") as f:
            f.write(data)
    return Image.open(png).convert("RGBA")


def circle_crop(img: Image.Image) -> Image.Image:
    size = img.size[0]
    mask = Image.new("L", (size, size), 0)
    ImageDraw.Draw(mask).ellipse([0, 0, size, size], fill=255)
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    out.paste(img, (0, 0), mask)
    return out


def main() -> None:
    icon = load_icon()
    for density, (legacy, foreground) in DENSITIES.items():
        folder = os.path.join(RES, f"mipmap-{density}")
        os.makedirs(folder, exist_ok=True)
        icon.resize((legacy, legacy), Image.LANCZOS).save(
            os.path.join(folder, "ic_launcher.png"))
        circle_crop(icon).resize((legacy, legacy), Image.LANCZOS).save(
            os.path.join(folder, "ic_launcher_round.png"))
        icon.resize((foreground, foreground), Image.LANCZOS).save(
            os.path.join(folder, "ic_launcher_foreground.png"))
    print("launcher icons regenerated for", ", ".join(DENSITIES))


if __name__ == "__main__":
    main()
