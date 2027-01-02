#!/usr/bin/env python3
"""Writes assets/3d/checks/two_surfaces.glb: one mesh of three primitives, a 1 m square called "Cloth" left of
the origin, one called "Trim" right of it, and a 0.5 m square above them whose material has no name, all upright
and facing +z, white and without textures. Made for the surfaces check of checks/3d, which gives each surface a
material of its own, and for the editor test that lists the surfaces. CC0 1.0.

    python3 tools/make_two_surfaces.py
"""
import json, struct

OUT = "assets/3d/checks/two_surfaces.glb"

pos = [(-1, 0, 0), (0, 0, 0), (0, 1, 0), (-1, 1, 0), (0, 0, 0), (1, 0, 0), (1, 1, 0), (0, 1, 0)]
pos += [(-0.25, 1.25, 0), (0.25, 1.25, 0), (0.25, 1.75, 0), (-0.25, 1.75, 0)]
uv = [(0, 1), (1, 1), (1, 0), (0, 0)] * 3
vbuf = b"".join(struct.pack("<3f", *p) for p in pos)
nbuf = b"".join(struct.pack("<3f", 0, 0, 1) for _ in pos)
tbuf = b"".join(struct.pack("<2f", *t) for t in uv)
cloth = struct.pack("<6H", 0, 1, 2, 0, 2, 3)
trim = struct.pack("<6H", 4, 5, 6, 4, 6, 7)
cap = struct.pack("<6H", 8, 9, 10, 8, 10, 11)
blob = b""
views = []
for data in (vbuf, nbuf, tbuf, cloth, trim, cap):
    while len(blob) % 4:
        blob += b"\0"
    views.append({"buffer": 0, "byteOffset": len(blob), "byteLength": len(data)})
    blob += data
while len(blob) % 4:
    blob += b"\0"

attributes = {"POSITION": 0, "NORMAL": 1, "TEXCOORD_0": 2}
white = {"baseColorFactor": [1, 1, 1, 1], "metallicFactor": 0.0, "roughnessFactor": 1.0}
gltf = {
    "asset": {"version": "2.0", "generator": "tools/make_two_surfaces.py"},
    "scene": 0,
    "scenes": [{"nodes": [0]}],
    "nodes": [{"mesh": 0, "name": "Panel"}],
    "meshes": [{"name": "Panel", "primitives": [
        {"attributes": attributes, "indices": 3, "material": 0},
        {"attributes": attributes, "indices": 4, "material": 1},
        {"attributes": attributes, "indices": 5, "material": 2},
    ]}],
    "materials": [{"name": "Cloth", "pbrMetallicRoughness": white}, {"name": "Trim", "pbrMetallicRoughness": white}, {"pbrMetallicRoughness": white}],
    "buffers": [{"byteLength": len(blob)}],
    "bufferViews": [dict(v, target=t) for v, t in zip(views, (34962, 34962, 34962, 34963, 34963, 34963))],
    "accessors": [
        {"bufferView": 0, "componentType": 5126, "count": 12, "type": "VEC3", "min": [-1, 0, 0], "max": [1, 1.75, 0]},
        {"bufferView": 1, "componentType": 5126, "count": 12, "type": "VEC3"},
        {"bufferView": 2, "componentType": 5126, "count": 12, "type": "VEC2"},
        {"bufferView": 3, "componentType": 5123, "count": 6, "type": "SCALAR"},
        {"bufferView": 4, "componentType": 5123, "count": 6, "type": "SCALAR"},
        {"bufferView": 5, "componentType": 5123, "count": 6, "type": "SCALAR"},
    ],
}
js = json.dumps(gltf, separators=(",", ":")).encode()
while len(js) % 4:
    js += b" "
out = struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(blob))
out += struct.pack("<II", len(js), 0x4E4F534A) + js + struct.pack("<II", len(blob), 0x004E4942) + blob
open(OUT, "wb").write(out)
print(OUT, len(out), "bytes")
