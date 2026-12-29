#!/usr/bin/env python3
"""Writes assets/3d/checks/water_grid.gltf: a 1 x 1 m plane facing +y, 48 x 48 squares, for the water check.

A shader that moves the vertices of a mesh needs vertices to move: the builtin ground has four. Python standard
library only; the file is the same on every run.

usage: make_water_grid.py OUT.gltf
"""
import base64
import json
import struct
import sys

SQUARES = 48


def main():
    out = sys.argv[1]
    n = SQUARES + 1
    pos = []
    uv = []
    for j in range(n):
        for i in range(n):
            pos.append((i / SQUARES - 0.5, 0.0, j / SQUARES - 0.5))
            uv.append((i / SQUARES, j / SQUARES))
    nor = [(0.0, 1.0, 0.0)] * len(pos)
    idx = []
    for j in range(SQUARES):
        for i in range(SQUARES):
            a = j * n + i
            b = a + 1
            c = a + n + 1
            d = a + n
            idx += [a, d, c, a, c, b]
    vbytes = len(pos) * 12
    data = b"".join(struct.pack("<3f", *p) for p in pos)
    data += b"".join(struct.pack("<3f", *v) for v in nor)
    data += b"".join(struct.pack("<2f", *u) for u in uv)
    data += struct.pack("<%dH" % len(idx), *idx)
    doc = {
        "asset": {"version": "2.0"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"mesh": 0}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2}, "indices": 3, "material": 0}]}],
        "materials": [{"pbrMetallicRoughness": {"baseColorFactor": [1, 1, 1, 1], "metallicFactor": 0, "roughnessFactor": 1}}],
        "buffers": [{"byteLength": len(data), "uri": "data:application/octet-stream;base64," + base64.b64encode(data).decode()}],
        "bufferViews": [
            {"buffer": 0, "byteOffset": 0, "byteLength": vbytes},
            {"buffer": 0, "byteOffset": vbytes, "byteLength": vbytes},
            {"buffer": 0, "byteOffset": 2 * vbytes, "byteLength": len(pos) * 8},
            {"buffer": 0, "byteOffset": 2 * vbytes + len(pos) * 8, "byteLength": len(idx) * 2},
        ],
        "accessors": [
            {"bufferView": 0, "componentType": 5126, "count": len(pos), "type": "VEC3", "min": [-0.5, 0, -0.5], "max": [0.5, 0, 0.5]},
            {"bufferView": 1, "componentType": 5126, "count": len(pos), "type": "VEC3"},
            {"bufferView": 2, "componentType": 5126, "count": len(pos), "type": "VEC2"},
            {"bufferView": 3, "componentType": 5123, "count": len(idx), "type": "SCALAR"},
        ],
    }
    with open(out, "w") as f:
        f.write(json.dumps(doc, indent=1) + "\n")


if __name__ == "__main__":
    main()
