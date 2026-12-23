#!/usr/bin/env python3
"""Draws the moon used by the iPhone app, from scratch.

Writes a brightness map and a relief map of the near side. The app lights them
for the date's real phase. The seas and the large ray craters sit at their
real coordinates; the small craters are random with a fixed seed.

Usage: python3 Companion/Tools/MoonTexture.py  (needs numpy and Pillow)
"""
import pathlib
import numpy as np
from PIL import Image

N = 900
rng = np.random.default_rng(1969)
axis = (np.arange(N) + 0.5) / N * 2 - 1
x, y = np.meshgrid(axis, -axis)          # y up, north at the top
r2 = x * x + y * y
z = np.sqrt(np.clip(1 - r2, 0, 1))
inside = r2 <= 1.0


def noise(cells, octaves, gain=0.5):
    total, weight, amp = np.zeros((N, N)), 0.0, 1.0
    for o in range(octaves):
        n = cells * 2 ** o
        grid = Image.fromarray(rng.random((n + 3, n + 3)).astype(np.float32))
        total += amp * np.asarray(grid.resize((N, N), Image.BICUBIC))
        weight += amp
        amp *= gain
    return total / weight - 0.5


def at(lat, lon):
    a, b = np.radians(lat), np.radians(lon)
    return np.array([np.cos(a) * np.sin(b), np.sin(a), np.cos(a) * np.cos(b)])


def distance(c):
    return np.sqrt((x - c[0]) ** 2 + (y - c[1]) ** 2 + (z - c[2]) ** 2)


def smooth(t):
    t = np.clip(t, 0, 1)
    return t * t * (3 - 2 * t)


# Seas: latitude, longitude, radius, depth of tone. Neighbours run together.
seas = [
    (35, -20, .25, 1.0), (30, -8, .20, .95), (40, -12, .16, .9),                          # Imbrium
    (28, 18, .20, 1.0), (12, 27, .17, 1.05), (5, 36, .17, 1.05), (20, 27, .10, 1.0),        # Serenitatis, Tranquillitatis
    (17, 59, .12, 1.0), (-4, 51, .13, .85), (-13, 50, .09, .85), (-15, 35, .11, .9),       # Crisium, Fecunditatis, Nectaris
    (-24, -39, .12, 1.0), (-20, -14, .16, .85), (-14, -20, .13, .8), (-10, -26, .14, .8),  # Humorum, Nubium, Cognitum
    (22, -55, .20, .9), (8, -52, .20, .9), (-5, -47, .18, .85), (36, -52, .15, .85), (5, -36, .15, .8),  # Procellarum
    (3, -25, .09, .7), (13, 3, .08, .7), (2, 2, .07, .6), (14, -8, .08, .6),               # Insularum, Vaporum, Medii
    (57, -30, .08, .65), (59, -10, .08, .65), (57, 10, .08, .65), (55, 28, .08, .65),      # Frigoris
]
wx, wy, wz = (noise(6, 6, .6) * .34 for _ in range(3))
near, shade_sum = np.zeros((N, N)), np.zeros((N, N))
for lat, lon, size, depth in seas:
    c = at(lat, lon)
    d = np.sqrt((x + wx - c[0]) ** 2 + (y + wy - c[1]) ** 2 + (z + wz - c[2]) ** 2)
    w = np.exp(-(d - size) / .022)
    near += w
    shade_sum += w * depth
sea = smooth(.022 * np.log(near + 1e-12) / .11 + .5 + noise(34, 4, .6) * .7)
sea = np.clip(sea * np.minimum(1, shade_sum / (near + 1e-12)), 0, 1)

tone = .82 + noise(6, 7, .64) * .40 + noise(70, 3) * .12
tone = tone * (1 - sea) + (.47 + noise(8, 6, .64) * .36) * sea

height = noise(26, 5, .62) * .017 * (1 - sea * .75)
crater_tone = np.zeros((N, N))


def crater(c, size, depth, fresh):
    """Stamps one bowl with a raised rim; returns nothing."""
    px, py = (c[0] + 1) / 2 * N, (1 - c[1]) / 2 * N
    reach = int(size * 1.9 * N / 2) + 3
    x0, x1 = max(0, int(px) - reach), min(N, int(px) + reach)
    y0, y1 = max(0, int(py) - reach), min(N, int(py) + reach)
    if x0 >= x1 or y0 >= y1:
        return
    box = np.s_[y0:y1, x0:x1]
    d = np.sqrt((x[box] - c[0]) ** 2 + (y[box] - c[1]) ** 2 + (z[box] - c[2]) ** 2) / size
    bowl = np.where(d < 1, d ** 2 - 1, 0)
    rim = np.exp(-((d - 1) / .20) ** 2) * .55
    height[box] += depth * size * (bowl + rim)
    crater_tone[box] += fresh * np.exp(-(d / 1.25) ** 4)


for _ in range(5200):
    v = rng.normal(size=3)
    v /= np.linalg.norm(v)
    v[2] = abs(v[2])
    size = min(.052, .0042 * (1 - rng.random()) ** -.58)
    px, py = int((v[0] + 1) / 2 * (N - 1)), int((1 - v[1]) / 2 * (N - 1))
    if sea[py, px] > .4 and rng.random() < .86:
        continue
    crater(v, size, rng.uniform(.10, .24), rng.uniform(-.03, .09))

# Tycho, Copernicus, Kepler, Aristarchus, Langrenus, Proclus: bright, with rays.
for lat, lon, size, reach, glow in [(-43, -11, .042, 1.05, .42), (10, -20, .055, .34, .22), (8, -38, .024, .24, .20),
                                    (24, -47, .024, .17, .26), (-9, 61, .050, .16, .10), (16, 47, .018, .18, .20)]:
    c = at(lat, lon)
    d = distance(c)
    east = np.cross([0, 1, 0], c)
    east /= np.linalg.norm(east)
    north = np.cross(c, east)
    u = (x - c[0]) * east[0] + (y - c[1]) * east[1] + (z - c[2]) * east[2]
    w = (x - c[0]) * north[0] + (y - c[1]) * north[1] + (z - c[2]) * north[2]
    angle = np.arctan2(w, u) + noise(9, 4) * .16
    streak = np.zeros((N, N))
    for _ in range(15):
        a, width, length = rng.uniform(-np.pi, np.pi), rng.uniform(.018, .07), rng.uniform(.45, 1) * reach
        off = np.abs((angle - a + np.pi) % (2 * np.pi) - np.pi)
        streak = np.maximum(streak, np.exp(-(off / width) ** 2) * np.clip(1 - d / length, 0, 1) ** .8)
    halo = np.exp(-(d / (size * 2.3)) ** 2)
    tone += glow * (streak * .70 + halo * .9) * np.clip(.8 + noise(24, 5, .6) * 2.6, 0, 1.5)
    crater(c, size * .8, .26, .08)

tone = np.clip(tone + crater_tone, .12, 1.0)
gy, gx = np.gradient(height, 2 / N)
fade = np.clip(z * 1.7, 0, 1)             # foreshortened relief near the limb
nx, ny = np.clip(-gx * fade, -1, 1), np.clip(gy * fade, -1, 1)

folder = pathlib.Path(__file__).resolve().parent.parent / "iPhone" / "Assets.xcassets" / "Moon.dataset"
folder.mkdir(parents=True, exist_ok=True)
layers = [np.where(inside, tone, 0) * 255, (nx * .5 + .5) * 255, (ny * .5 + .5) * 255]
Image.fromarray(np.dstack([np.round(l).astype(np.uint8) for l in layers])).save(folder / "Moon.png", optimize=True)
(folder / "Contents.json").write_text('{\n  "data" : [ { "filename" : "Moon.png", "idiom" : "universal" } ],\n  "info" : { "author" : "xcode", "version" : 1 }\n}\n')
print("wrote", folder / "Moon.png")
