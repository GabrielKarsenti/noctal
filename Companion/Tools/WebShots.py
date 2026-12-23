#!/usr/bin/env python3
"""Makes the website sizes and the hero picture from Companion/Screenshots/png.

Usage: python3 Companion/Tools/WebShots.py  (needs Pillow)
"""
import pathlib
from PIL import Image, ImageDraw

folder = pathlib.Path(__file__).resolve().parent.parent / "Screenshots"
(folder / "web").mkdir(exist_ok=True)
for source in sorted((folder / "png").glob("*.png")):
    picture = Image.open(source).convert("RGB")
    picture.save(folder / "web" / f"{source.stem}.webp", quality=88, method=6)
    small = picture.resize((640, round(640 * picture.height / picture.width)), Image.LANCZOS)
    small.save(folder / "web" / f"{source.stem}-640.webp", quality=86, method=6)


def phone(name, height):
    """One screen inside a plain black phone edge, drawn large and reduced."""
    screen = Image.open(folder / "png" / f"{name}.png").convert("RGB")
    edge, corner = 34, 176
    w, h = screen.width + edge * 2, screen.height + edge * 2
    body = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    ImageDraw.Draw(body).rounded_rectangle((0, 0, w - 1, h - 1), corner + edge, fill=(12, 13, 16, 255), outline=(86, 90, 100, 255), width=5)
    mask = Image.new("L", screen.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, screen.width - 1, screen.height - 1), corner, fill=255)
    body.paste(screen, (edge, edge), mask)
    ImageDraw.Draw(body).rounded_rectangle((w / 2 - 188, edge + 42, w / 2 + 188, edge + 152), 55, fill=(0, 0, 0, 255))
    return body.resize((round(w * height / h), height), Image.LANCZOS)


day, night = phone("active", 2000), phone("night", 2000)
hero = Image.new("RGBA", (day.width * 2 + 140, 2140), (0, 0, 0, 0))
hero.alpha_composite(day, (0, 0))
hero.alpha_composite(night, (day.width + 140, 140))
hero.save(folder / "hero.png", optimize=True)
hero.save(folder / "hero.webp", quality=90, method=6)
