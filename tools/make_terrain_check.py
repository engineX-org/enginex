#!/usr/bin/env python3
"""Writes assets/3d/checks/terrain/, the images of the terrain check (checks/3d/geometry/terrain.zig). CC0 1.0.

    heights.png  129 x 129, 16-bit grey, a sample a metre over 128 x 128 m, 0 to 24 m: a ridge along z through
                 x = 0, 21 m high and 40 m to each side, on a floor 1 m high, and on the far side bumps of 0.6 m up
                 and down at the samples of odd x and even z, which every coarser level of detail drops (they start
                 at z = -16 and are whole from z = -8)
    splat.png    129 x 129 RGBA: the blue channel (layer 2) where z < -24, the red one (layer 0) to z = 8, the green
                 one (layer 1) beyond, each change spread over 4 m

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


if __name__ == "__main__":
    main()
