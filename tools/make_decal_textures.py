#!/usr/bin/env python3
"""Writes examples/hero3d/assets/decals/: a target (rings and 24 fine spokes) as the four textures of a decal, for the
--decal-check and the --decals demo. 256 x 256, CC0 1.0.

    target.png       albedo, sRGB, red and white spokes in two rings, transparent outside the outer ring and in the gaps
    target_n.png     normal map, the green channel pointing down the picture; a bump per ring
    target_orm.png   occlusion 1, roughness 0.25 on the paint and 1 elsewhere, metalness 0
    target_glow.png  emission: the inner ring, cyan
    tilt_n.png       a flat tilt of the normal towards +x, for a check that reads one side of the lit decal against the other
    metal_orm.png    occlusion 1, roughness 0.5, metalness 1 everywhere
    fine.png         512 x 512, a black and white checker of one texel: its mean is flat grey, so a decal with it
                     that is filtered well does not flicker as the camera moves

    python3 tools/make_decal_textures.py
"""
import math, os, struct, zlib

SIZE = 256
FINE = 512
OUT = "examples/hero3d/assets/decals"


def chunk(tag, data):
    c = struct.pack(">I", len(data)) + tag + data
    return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)


def write_png(name, rows):
    size = len(rows)
    raw = b"".join(b"\x00" + bytes(r) for r in rows)
    png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", size, size, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(raw, 9)) + chunk(b"IEND", b"")
    with open(os.path.join(OUT, name), "wb") as f:
        f.write(png)


def polar(i, j):
    x = (i + 0.5) / SIZE - 0.5
    y = (j + 0.5) / SIZE - 0.5
    return math.hypot(x, y), math.atan2(y, x)


def ring(r, lo, hi, soft=0.006):
    """1 between lo and hi, with a soft edge."""
    a = min(max((r - lo) / soft + 0.5, 0), 1)
    b = min(max((hi - r) / soft + 0.5, 0), 1)
    return a * b


def spokes(t, n=24):
    return 1.0 if math.sin(t * n) > 0 else 0.0


def albedo(i, j):
    r, t = polar(i, j)
    outer = ring(r, 0.30, 0.46)
    inner = ring(r, 0.12, 0.26)
    a = max(outer, inner)
    s = spokes(t)
    col = (230, 40, 30) if s > 0.5 else (240, 235, 220)
    return col + (int(round(a * 255)),)


def height(i, j):
    r, _ = polar(i, j)
    return 0.6 * ring(r, 0.30, 0.46, 0.02) + 0.6 * ring(r, 0.12, 0.26, 0.02)


def normal(i, j):
    h = lambda a, b: height(a, b)
    dx = (h(i + 1, j) - h(i - 1, j)) * SIZE * 0.5
    dy = (h(i, j + 1) - h(i, j - 1)) * SIZE * 0.5
    k = 0.02
    # The decal convention: x to the right, y down the picture (the green channel is 1 - 2 y when read).
    n = (-dx * k, -dy * k, 1.0)
    l = math.sqrt(sum(v * v for v in n))
    nx, ny, nz = (v / l for v in n)
    return (int(round((nx * 0.5 + 0.5) * 255)), int(round((0.5 - ny * 0.5) * 255)), int(round((nz * 0.5 + 0.5) * 255)), 255)


def orm(i, j):
    a = albedo(i, j)[3] / 255.0
    return (255, int(round((1.0 - 0.75 * a) * 255)), 0, 255)


def glow(i, j):
    r, _ = polar(i, j)
    g = ring(r, 0.12, 0.26)
    return (int(round(20 * g)), int(round(200 * g)), int(round(255 * g)), 255)


def tilt(i, j):
    # Tilted 30 degrees towards +x: x = sin 30 = 0.5, y = 0.
    return (int(round((0.5 * 0.5 + 0.5) * 255)), 128, int(round((0.866 * 0.5 + 0.5) * 255)), 255)


def metal(i, j):
    return (255, 128, 255, 255)


os.makedirs(OUT, exist_ok=True)
for name, f in [("target.png", albedo), ("target_n.png", normal), ("target_orm.png", orm), ("target_glow.png", glow), ("tilt_n.png", tilt), ("metal_orm.png", metal)]:
    write_png(name, [[c for i in range(SIZE) for c in f(i, j)] for j in range(SIZE)])
write_png("fine.png", [[c for i in range(FINE) for c in ((255, 255, 255, 255) if (i + j) % 2 == 0 else (0, 0, 0, 255))] for j in range(FINE)])
