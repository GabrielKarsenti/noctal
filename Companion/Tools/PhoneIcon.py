#!/usr/bin/env python3
"""Draws the iPhone app icon: the moon passing in front of the sun.

The moon comes from the map that MoonTexture.py writes.
Usage: python3 Companion/Tools/PhoneIcon.py  (needs numpy and Pillow)
"""
import pathlib
import numpy as np
from PIL import Image

SIZE, SCALE = 1024, 2
N = SIZE * SCALE
assets = pathlib.Path(__file__).resolve().parent.parent / "iPhone" / "Assets.xcassets"
axis = (np.arange(N) + .5) / N
x, y = np.meshgrid(axis, axis)


def mix(a, b, t):
    return a + (b - a) * np.clip(t, 0, 1)[..., None]


def color(value):
    return np.array([value >> 16 & 255, value >> 8 & 255, value & 255], float)


def over(base, top, alpha):
    return base + (top - base) * np.clip(alpha, 0, 1)[..., None]


# Night above, the last blue of day toward the horizon.
image = mix(np.broadcast_to(color(0x070C1E), (N, N, 3)), color(0x1C4FA8), y ** 1.7)

sun, sun_radius = (.535, .485), .335
moon, moon_radius = (.425, .545), .300
from_sun = np.hypot(x - sun[0], y - sun[1])
glow = np.clip(1 - (from_sun - sun_radius) / .34, 0, 1) ** 2.6
image = over(image, color(0xFFC54A), glow * .62)
disc = mix(np.broadcast_to(color(0xFFF6CF), (N, N, 3)), color(0xFFC21F), ((from_sun / sun_radius) ** 2.4))
image = over(image, disc, (sun_radius - from_sun) * N + .5)

# The moon, lit from the sun's side.
n = int(moon_radius * 2 * N)
maps = np.asarray(Image.open(assets / "Moon.dataset" / "Moon.png").resize((n, n), Image.LANCZOS)).astype(float) / 255
across = (np.arange(n) + .5) / n * 2 - 1
mx, my = np.meshgrid(across, -across)
square = mx ** 2 + my ** 2
mz = np.sqrt(np.clip(1 - square, 0, 1))
light = np.array([.80, .42, .16])
light /= np.linalg.norm(light)
nx, ny = mx + maps[..., 1] * 2 - 1, my + maps[..., 2] * 2 - 1
lit = np.clip((nx * light[0] + ny * light[1] + mz * light[2]) / np.sqrt(nx ** 2 + ny ** 2 + mz ** 2), 0, 1)
face = color(0x101B3C) * (.55 + .75 * maps[..., :1]) + color(0x9FB6F2) * (maps[..., :1] * lit[..., None] ** 1.25) * .95
left, top = int(moon[0] * N - n / 2), int(moon[1] * N - n / 2)
box = np.s_[top:top + n, left:left + n]
image[box] = over(image[box], face, (1 - np.sqrt(square)) * n / 2 + .5)

picture = Image.fromarray(np.clip(image, 0, 255).round().astype(np.uint8)).resize((SIZE, SIZE), Image.LANCZOS)
picture.save(assets / "AppIcon.appiconset" / "Icon.png", optimize=True)
print("wrote", assets / "AppIcon.appiconset" / "Icon.png")
