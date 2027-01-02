#!/usr/bin/env python3
"""Writes assets/3d/checks/knight.glb: a knight of boxes for the hidden nodes check of checks/3d and its tests. CC0 1.0.

The nodes: `Knight` (the grey body) holds `HandR`, with a red `Sword` and a green `Axe`, and `HandL`, with a blue
`Shield` and a yellow `Lantern`; a white plume on the head is a node without a name. The hands have no mesh. Each
mesh has a material of the name of its node, and the plume's is `Plume`.

    python3 tools/make_knight.py
"""
import json, struct

OUT = "assets/3d/checks/knight.glb"


def box(lo, hi):
    pos, nor, idx = [], [], []
    for axis in range(3):
        for sign in (-1, 1):
            n = [0, 0, 0]
            n[axis] = sign
            u = (axis + 1) % 3
            v = (axis + 2) % 3
            base = len(pos)
            for cu, cv in ((0, 0), (1, 0), (1, 1), (0, 1)):
                p = [0, 0, 0]
                p[axis] = hi[axis] if sign > 0 else lo[axis]
                p[u] = hi[u] if cu else lo[u]
                p[v] = hi[v] if cv else lo[v]
                pos.append(p)
                nor.append(n)
            quad = [0, 1, 2, 0, 2, 3] if sign > 0 else [0, 2, 1, 0, 3, 2]
            idx += [base + q for q in quad]
    return pos, nor, idx


meshes = [
    ("Body", (-0.3, 0, -0.2), (0.3, 1.6, 0.2), [0.6, 0.6, 0.6, 1]),
    ("Sword", (-0.05, -0.1, -0.05), (0.05, 0.9, 0.05), [0.9, 0.1, 0.1, 1]),
    ("Axe", (-0.1, -0.1, -0.05), (0.1, 0.8, 0.05), [0.1, 0.8, 0.1, 1]),
    ("Shield", (-0.25, -0.35, -0.03), (0.25, 0.35, 0.03), [0.1, 0.1, 0.9, 1]),
    ("Lantern", (-0.08, -0.08, -0.08), (0.08, 0.08, 0.08), [0.9, 0.8, 0.2, 1]),
    ("Plume", (-0.05, 0, -0.05), (0.05, 0.25, 0.05), [1, 1, 1, 1]),
]
nodes = [
    {"name": "Knight", "mesh": 0, "children": [1, 4, 7]},
    {"name": "HandR", "translation": [0.55, 0.9, 0], "children": [2, 3]},
    {"name": "Sword", "mesh": 1},
    {"name": "Axe", "mesh": 2, "translation": [0.35, 0, 0]},
    {"name": "HandL", "translation": [-0.55, 0.9, 0], "children": [5, 6]},
    {"name": "Shield", "mesh": 3, "translation": [0, 0, 0.15]},
    {"name": "Lantern", "mesh": 4, "translation": [-0.35, -0.2, 0]},
    {"mesh": 5, "translation": [0, 1.65, 0]},
]

blob = b""
views = []
accessors = []
gl_meshes = []


def add_view(data, target):
    global blob
    while len(blob) % 4:
        blob += b"\0"
    views.append({"buffer": 0, "byteOffset": len(blob), "byteLength": len(data), "target": target})
    blob += data
    return len(views) - 1


for i, (name, lo, hi, _) in enumerate(meshes):
    pos, nor, idx = box(lo, hi)
    pv = add_view(b"".join(struct.pack("<3f", *p) for p in pos), 34962)
    nv = add_view(b"".join(struct.pack("<3f", *n) for n in nor), 34962)
    iv = add_view(struct.pack("<%dH" % len(idx), *idx), 34963)
    accessors.append({"bufferView": pv, "componentType": 5126, "count": len(pos), "type": "VEC3", "min": list(lo), "max": list(hi)})
    accessors.append({"bufferView": nv, "componentType": 5126, "count": len(nor), "type": "VEC3"})
    accessors.append({"bufferView": iv, "componentType": 5123, "count": len(idx), "type": "SCALAR"})
    a = len(accessors) - 3
    gl_meshes.append({"name": name, "primitives": [{"attributes": {"POSITION": a, "NORMAL": a + 1}, "indices": a + 2, "material": i}]})
while len(blob) % 4:
    blob += b"\0"

gltf = {
    "asset": {"version": "2.0", "generator": "tools/make_knight.py"},
    "scene": 0,
    "scenes": [{"nodes": [0]}],
    "nodes": nodes,
    "meshes": gl_meshes,
    "materials": [{"name": name, "pbrMetallicRoughness": {"baseColorFactor": col, "metallicFactor": 0.0, "roughnessFactor": 1.0}} for name, _, _, col in meshes],
    "buffers": [{"byteLength": len(blob)}],
    "bufferViews": views,
    "accessors": accessors,
}
js = json.dumps(gltf, separators=(",", ":")).encode()
while len(js) % 4:
    js += b" "
out = struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(blob))
out += struct.pack("<II", len(js), 0x4E4F534A) + js + struct.pack("<II", len(blob), 0x004E4942) + blob
open(OUT, "wb").write(out)
print(OUT, len(out), "bytes")
