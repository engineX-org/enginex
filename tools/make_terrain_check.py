#!/usr/bin/env python3
"""Writes assets/3d/checks/terrain/, the images of the terrain checks (checks/3d/geometry/terrain.zig and
terrainpasses.zig). CC0 1.0.

    heights.png  129 x 129, 16-bit grey, a sample a metre over 128 x 128 m, 0 to 24 m: a ridge along z through
                 x = 0, 21 m high and 40 m to each side, on a floor 1 m high, and on the far side bumps of 0.6 m up
                 and down at the samples of odd x and even z, which every coarser level of detail drops (they start
                 at z = -16 and are whole from z = -8)
    splat.png    129 x 129 RGBA: the blue channel (layer 2) where z < -24, the red one (layer 0) to z = 8, the green
                 one (layer 1) beyond, each change spread over 4 m
    grooves.png  129 x 129, 16-bit grey, 0 to 6 m, for a grid of 32 x 32 m (a sample every 0.25 m): a ridge along x
                 whose crest, 4 m high at z = 4, rises from z = -2 and falls to z = 6, and grooves 1 m deep (less where
                 the ridge is lower) down the samples of odd x, which every coarser level of detail fills
    red.png      4 x 4 RGBA, the red channel (layer 0) everywhere

    python3 tools/make_terrain_check.py
"""
import math, os, struct, zlib

OUT = "assets/3d/checks/terrain"
N = 129
TOP = 24.0


def chunk(tag, data):
    c = struct.pack(">I", len(data)) + tag + data
    return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)


def write_png(name, w, h, depth, colour, rows):
    raw = b"".join(b"\x00" + r for r in rows)
    data = b"\x89PNG\r\n\x1a\n"
    data += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, depth, colour, 0, 0, 0))
    data += chunk(b"IDAT", zlib.compress(raw, 9))
    data += chunk(b"IEND", b"")
    with open(os.path.join(OUT, name), "wb") as f:
        f.write(data)


def height(x, z):
    ridge = 20.0 * max(0.0, 1.0 - abs(x) / 40.0)
    ramp = min(max((z + 16.0) / 8.0, 0.0), 1.0)
    bump = 0.6 * math.sin(math.pi * x / 2.0) * math.cos(math.pi * z / 2.0) * ramp
    return 1.0 + ridge + bump


def groove_height(i, j):
    z = (j - 64) * 0.25
    ridge = 4.0 * (z + 2.0) / 6.0 if z <= 4.0 else 4.0 - 2.0 * (z - 4.0)
    ridge = max(ridge, 0.0)
    return ridge - (min(ridge, 1.0) if i % 2 == 1 else 0.0)


def step(z, at):
    return min(max((z - at) / 4.0 + 0.5, 0.0), 1.0)


def main():
    os.makedirs(OUT, exist_ok=True)
    rows = []
    for j in range(N):
        z = j - 64
        rows.append(b"".join(struct.pack(">H", round(height(i - 64, z) / TOP * 65535)) for i in range(N)))
    write_png("heights.png", N, N, 16, 0, rows)
    rows = []
    for j in range(N):
        z = j - 64
        blue = 1.0 - step(z, -24)
        green = step(z, 8)
        red = 1.0 - blue - green
        rows.append(bytes([round(red * 255), round(green * 255), round(blue * 255), 0] * N))
    write_png("splat.png", N, N, 8, 6, rows)
    rows = [b"".join(struct.pack(">H", round(groove_height(i, j) / 6.0 * 65535)) for i in range(N)) for j in range(N)]
    write_png("grooves.png", N, N, 16, 0, rows)
    write_png("red.png", 4, 4, 8, 6, [bytes([255, 0, 0, 0] * 4)] * 4)


if __name__ == "__main__":
    main()
