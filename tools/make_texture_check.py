#!/usr/bin/env python3
"""Writes assets/3d/checks/textures/, the images of the textures check (checks/3d/lighting/textures.zig). CC0 1.0.

    ramp.png     2 x 1, a black and a white texel: a linear sampler blends them, a nearest one does not
    grey.png     1 x 1, the value 128: 0.216 read as sRGB, 0.502 read as linear
    checker.png  4 x 4, black and white texels: its last mip level is flat grey
    sky.hdr      8 x 4 Radiance, the radiance (1, 2, 4) everywhere: past what 8 bits hold, and a sky of one colour

    python3 tools/make_texture_check.py
"""
import os, struct, zlib

OUT = "assets/3d/checks/textures"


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
    write_png("ramp.png", 2, 1, [0, 0, 0, 255, 255, 255, 255, 255])
    write_png("grey.png", 1, 1, [128, 128, 128, 255])
    checker = []
    for y in range(4):
        for x in range(4):
            v = 255 if (x + y) % 2 else 0
            checker += [v, v, v, 255]
    write_png("checker.png", 4, 4, checker)
    # RGBE with the exponent 131 is a mantissa step of 1/32: 32, 64 and 128 are 1, 2 and 4.
    w, h = 8, 4
    with open(os.path.join(OUT, "sky.hdr"), "wb") as f:
        f.write(b"#?RADIANCE\nFORMAT=32-bit_rle_rgbe\n\n-Y %d +X %d\n" % (h, w))
        f.write(bytes([32, 64, 128, 131]) * (w * h))


main()
