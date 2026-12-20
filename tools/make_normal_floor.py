#!/usr/bin/env python3
"""Writes examples/hero3d/assets/props/normal_floor.glb: a flat 80 x 80 m floor of shiny metal with a
fine, hammered normal map that tiles every metre. Made for the --roughness-check. CC0 1.0.

    python3 tools/make_normal_floor.py
"""
import json, math, random, struct, sys, zlib

SIZE = 256
OUT = "examples/hero3d/assets/props/normal_floor.glb"
EXTENT = 40.0
SLOPE = float(sys.argv[1]) if len(sys.argv) > 1 else 0.4
ROUGH = float(sys.argv[2]) if len(sys.argv) > 2 else 0.05
CYCLES = int(sys.argv[3]) if len(sys.argv) > 3 else 16

# Ripples, 16 and 11 + 11 cycles to the tile, as egg carton: the slope of each is a cosine, at most 1.
waves = [(CYCLES, 0), (0, CYCLES), (CYCLES * 11 // 16, CYCLES * 11 // 16)]


def height_slope(x, y):
    dx = dy = 0.0
    for kx, ky in waves:
        c = math.cos(2 * math.pi * (kx * x + ky * y))
        dx += c * kx / CYCLES
        dy += c * ky / CYCLES
    return dx, dy


rows = []
for j in range(SIZE):
    row = bytearray([0])
    for i in range(SIZE):
        dx, dy = height_slope((i + 0.5) / SIZE, (j + 0.5) / SIZE)
        n = (-dx * SLOPE, dy * SLOPE, 1.0)
        l = math.sqrt(sum(v * v for v in n))
        row += bytes(int(round((v / l * 0.5 + 0.5) * 255)) for v in n)
    rows.append(bytes(row))


def chunk(tag, data):
    c = struct.pack(">I", len(data)) + tag + data
    return c + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)


png = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 2, 0, 0, 0)) \
    + chunk(b"IDAT", zlib.compress(b"".join(rows), 9)) + chunk(b"IEND", b"")

e = EXTENT
pos = [(-e, 0, -e), (e, 0, -e), (e, 0, e), (-e, 0, e)]
uv = [(-e, -e), (e, -e), (e, e), (-e, e)]
vbuf = b"".join(struct.pack("<3f", *p) for p in pos)
nbuf = b"".join(struct.pack("<3f", 0, 1, 0) for _ in pos)
tbuf = b"".join(struct.pack("<2f", *t) for t in uv)
ibuf = struct.pack("<6H", 0, 3, 2, 0, 2, 1)
blob = b""
views = []
for data in (vbuf, nbuf, tbuf, ibuf, png):
    while len(blob) % 4:
        blob += b"\0"
    views.append({"buffer": 0, "byteOffset": len(blob), "byteLength": len(data)})
    blob += data
while len(blob) % 4:
    blob += b"\0"

gltf = {
    "asset": {"version": "2.0", "generator": "tools/make_normal_floor.py"},
    "scene": 0,
    "scenes": [{"nodes": [0]}],
    "nodes": [{"mesh": 0, "name": "normal_floor"}],
    "meshes": [{"primitives": [{"attributes": {"POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2}, "indices": 3, "material": 0}]}],
    "materials": [{"name": "hammered metal", "pbrMetallicRoughness": {"baseColorFactor": [0.8, 0.8, 0.8, 1], "metallicFactor": 1.0, "roughnessFactor": ROUGH}, "normalTexture": {"index": 0, "scale": 1.0}}],
    "textures": [{"source": 0, "sampler": 0}],
    "samplers": [{"magFilter": 9729, "minFilter": 9987, "wrapS": 10497, "wrapT": 10497}],
    "images": [{"bufferView": 4, "mimeType": "image/png"}],
    "buffers": [{"byteLength": len(blob)}],
    "bufferViews": [dict(v, target=t) if t else v for v, t in zip(views, (34962, 34962, 34962, 34963, None))],
    "accessors": [
        {"bufferView": 0, "componentType": 5126, "count": 4, "type": "VEC3", "min": [-e, 0, -e], "max": [e, 0, e]},
        {"bufferView": 1, "componentType": 5126, "count": 4, "type": "VEC3"},
        {"bufferView": 2, "componentType": 5126, "count": 4, "type": "VEC2"},
        {"bufferView": 3, "componentType": 5123, "count": 6, "type": "SCALAR"},
    ],
}
js = json.dumps(gltf, separators=(",", ":")).encode()
while len(js) % 4:
    js += b" "
out = struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(blob))
out += struct.pack("<II", len(js), 0x4E4F534A) + js + struct.pack("<II", len(blob), 0x004E4942) + blob
open(OUT, "wb").write(out)
print(OUT, len(out), "bytes")
