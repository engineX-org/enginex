#!/usr/bin/env python3
"""Writes assets/3d/checks/uv1_quads.glb for the glTF import check and its loader test (CC0): two 1 x 1 m quads
facing +z, 1.2 m apart, on a 16 x 16 texture whose left half is red and right half green. TEXCOORD_0 reads the red
half and TEXCOORD_1 the green one, so a quad that reads its texture through the second set is green.

  Left   the base colour texture names `texCoord: 1`; COLOR_0 is (128, 255, 255) as normalised unsigned bytes in a VEC3.
  Right  the texture names `texCoord: 0` and its KHR_texture_transform names `texCoord: 1`; no COLOR_0.

Python standard library only; the file is the same on every run.

usage: make_gltf_import.py OUT.glb
"""
import json
import os
import struct
import sys
import zlib

SIZE = 16


def png():
    rows = b"".join(b"\x00" + b"".join(b"\xe0\x20\x20\xff" if x < SIZE // 2 else b"\x20\xe0\x20\xff" for x in range(SIZE)) for _ in range(SIZE))

    def chunk(tag, data):
        return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", zlib.crc32(tag + data) & 0xFFFFFFFF)

    return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0)) + chunk(b"IDAT", zlib.compress(rows, 9)) + chunk(b"IEND", b"")


def main():
    blob = bytearray()
    views, accs = [], []

    def add(data, ctype, count, typ, target=None, mm=None, normalized=False):
        while len(blob) % 4:
            blob.append(0)
        v = {"buffer": 0, "byteOffset": len(blob), "byteLength": len(data)}
        if target:
            v["target"] = target
        views.append(v)
        blob.extend(data)
        a = {"bufferView": len(views) - 1, "componentType": ctype, "count": count, "type": typ}
        if mm:
            a["min"], a["max"] = mm
        if normalized:
            a["normalized"] = True
        accs.append(a)
        return len(accs) - 1

    flat = lambda rows: [x for r in rows for x in r]
    pos = [(-0.5, -0.5, 0.0), (0.5, -0.5, 0.0), (0.5, 0.5, 0.0), (-0.5, 0.5, 0.0)]
    nor = [(0.0, 0.0, 1.0)] * 4
    uv0 = [(0.05, 0.95), (0.45, 0.95), (0.45, 0.05), (0.05, 0.05)]
    uv1 = [(0.55, 0.95), (0.95, 0.95), (0.95, 0.05), (0.55, 0.05)]
    a_pos = add(struct.pack("<12f", *flat(pos)), 5126, 4, "VEC3", 34962, ([-0.5, -0.5, 0], [0.5, 0.5, 0]))
    a_nor = add(struct.pack("<12f", *flat(nor)), 5126, 4, "VEC3", 34962)
    a_uv0 = add(struct.pack("<8f", *flat(uv0)), 5126, 4, "VEC2", 34962)
    a_uv1 = add(struct.pack("<8f", *flat(uv1)), 5126, 4, "VEC2", 34962)
    a_col = add(bytes([128, 255, 255, 0] * 4), 5121, 4, "VEC3", 34962, normalized=True)
    views[-1]["byteStride"] = 4
    a_idx = add(struct.pack("<6H", 0, 1, 2, 0, 2, 3), 5123, 6, "SCALAR", 34963)
    image = png()
    while len(blob) % 4:
        blob.append(0)
    views.append({"buffer": 0, "byteOffset": len(blob), "byteLength": len(image)})
    blob.extend(image)
    attrs = {"POSITION": a_pos, "NORMAL": a_nor, "TEXCOORD_0": a_uv0, "TEXCOORD_1": a_uv1}
    doc = {
        "asset": {"version": "2.0", "generator": "tools/make_gltf_import.py"},
        "extensionsUsed": ["KHR_texture_transform"],
        "scene": 0,
        "scenes": [{"nodes": [0, 1]}],
        "nodes": [{"name": "Left", "mesh": 0, "translation": [-0.6, 0, 0]}, {"name": "Right", "mesh": 1, "translation": [0.6, 0, 0]}],
        "meshes": [
            {"name": "Left", "primitives": [{"attributes": dict(attrs, COLOR_0=a_col), "indices": a_idx, "material": 0}]},
            {"name": "Right", "primitives": [{"attributes": attrs, "indices": a_idx, "material": 1}]},
        ],
        "materials": [
            {"name": "SecondSet", "pbrMetallicRoughness": {"baseColorTexture": {"index": 0, "texCoord": 1}, "metallicFactor": 0.0, "roughnessFactor": 0.9}},
            {"name": "SecondSetByTransform", "pbrMetallicRoughness": {"baseColorTexture": {"index": 0, "texCoord": 0, "extensions": {"KHR_texture_transform": {"texCoord": 1}}}, "metallicFactor": 0.0, "roughnessFactor": 0.9}},
        ],
        "textures": [{"source": 0, "sampler": 0}],
        "samplers": [{"magFilter": 9728, "minFilter": 9728}],
        "images": [{"bufferView": len(views) - 1, "mimeType": "image/png"}],
        "accessors": accs,
        "bufferViews": views,
        "buffers": [{"byteLength": len(blob)}],
    }
    js = json.dumps(doc, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    while len(blob) % 4:
        blob.append(0)
    total = 12 + 8 + len(js) + 8 + len(blob)
    with open(sys.argv[1], "wb") as f:
        f.write(struct.pack("<4sII", b"glTF", 2, total))
        f.write(struct.pack("<II", len(js), 0x4E4F534A) + js)
        f.write(struct.pack("<II", len(blob), 0x004E4942) + bytes(blob))
    if os.environ.get("ENGINEX_VERBOSITY", "error") == "debug":
        print("%s: %d bytes" % (sys.argv[1], total))


if __name__ == "__main__":
    main()
