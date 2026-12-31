#!/usr/bin/env python3
"""Writes assets/3d/checks/detail/, the images of the detail texture check (checks/3d/lighting/detail.zig). CC0 1.0.

    base.png           4 x 4, sRGB: a few muted colours with as much red as blue, the low-resolution base of a
                       large plane
    detail.png         64 x 64, linear: a checker of 8 x 8 cells, 40 above and below (150, 128, 106), warmer than
                       the neutral 0.5 grey, so the share of the detail shows as red over blue in a pixel
    detail_normal.png  64 x 64, linear, OpenGL convention: round bumps, four across

    python3 tools/make_detail_check.py
"""
import math, os, struct, zlib

OUT = "assets/3d/checks/detail"


def chunk(tag, data):
    c = struct.pack(">I", len(data)) + tag + data
    return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)


def write_png(name, w, h, rgba):
    raw = b"".join(b"\x00" + bytes(rgba[y * w * 4 : (y + 1) * w * 4]) for y in range(h))
    data = b"\x89PNG\r\n\x1a\n"
    data += chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
    data += chunk(b"IDAT", zlib.compress(raw, 9))
    data += chunk(b"IEND", b"")
    with open(os.path.join(OUT, name), "wb") as f:
        f.write(data)


def main():
    os.makedirs(OUT, exist_ok=True)
    palette = [(120, 128, 120), (136, 124, 136), (112, 120, 112), (128, 132, 128)]
    base = []
    for y in range(4):
        for x in range(4):
            base += list(palette[(x + 2 * y) % 4]) + [255]
    write_png("base.png", 4, 4, base)
    n = 64
    detail = []
    for y in range(n):
        for x in range(n):
            d = 40 if ((x // 8) + (y // 8)) % 2 else -40
            detail += [150 + d, 128 + d, 106 + d, 255]
    write_png("detail.png", n, n, detail)
    normal = []
    k = 2 * math.pi * 4 / n
    amp = 3.0
    for y in range(n):
        for x in range(n):
            dx = amp * k * math.cos(k * x) * math.sin(k * y)
            dy = amp * k * math.sin(k * x) * math.cos(k * y)
            l = math.sqrt(dx * dx + dy * dy + 1)
            v = (-dx / l, -dy / l, 1 / l)
            normal += [round((c * 0.5 + 0.5) * 255) for c in v] + [255]
    write_png("detail_normal.png", n, n, normal)


main()
