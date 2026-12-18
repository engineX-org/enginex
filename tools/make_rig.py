#!/usr/bin/env python3
"""Writes src/testdata/models/rig.glb: a three-joint column with three 1x1 textures and the
clips Idle-loop, Run-loop and Land. The engine's glTF and animation tests load it."""
import json
import math
import struct
import sys
import zlib


def png(r, g, b):
    def chunk(tag, data):
        body = tag + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))
    raw = b"\x00" + bytes([r, g, b, 255])
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", 1, 1, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def quat_z(angle):
    return [0.0, 0.0, math.sin(angle / 2), math.cos(angle / 2)]


rings = [(0.0, (255, 0, 0, 0), (0, 0, 0, 0)),
         (1.5, (128, 127, 0, 0), (0, 1, 0, 0)),
         (3.0, (0, 128, 127, 0), (1, 2, 0, 0)),
         (4.5, (0, 0, 255, 0), (2, 0, 0, 0))]
corners = [(-0.5, -0.5), (0.5, -0.5), (0.5, 0.5), (-0.5, 0.5)]
pos, nor, uv, jts, wts, idx = [], [], [], [], [], []
for ri, (y, w, j) in enumerate(rings):
    for ci, (x, z) in enumerate(corners):
        pos.append((x, y, z))
        nor.append((x * 1.4142135, 0.0, z * 1.4142135))
        uv.append((ci / 3.0, ri / 3.0))
        jts.append(j)
        wts.append(w)
for ri in range(3):
    for ci in range(4):
        a = ri * 4 + ci
        b = ri * 4 + (ci + 1) % 4
        idx += [a, b, a + 4, b, b + 4, a + 4]

blob = bytearray()
views, accs = [], []


def pad():
    while len(blob) % 4:
        blob.append(0)


def add(data, ctype, count, typ, target=None, mm=None, norm=False):
    pad()
    view = {"buffer": 0, "byteOffset": len(blob), "byteLength": len(data)}
    if target:
        view["target"] = target
    views.append(view)
    blob.extend(data)
    a = {"bufferView": len(views) - 1, "componentType": ctype, "count": count, "type": typ}
    if mm:
        a["min"], a["max"] = mm
    if norm:
        a["normalized"] = True
    accs.append(a)
    return len(accs) - 1


def f32(vals):
    return struct.pack("<%df" % len(vals), *vals)


def flat(rows):
    return [v for r in rows for v in r]


a_pos = add(f32(flat(pos)), 5126, len(pos), "VEC3", 34962, ([-0.5, 0, -0.5], [0.5, 4.5, 0.5]))
a_nor = add(f32(flat(nor)), 5126, len(nor), "VEC3", 34962)
a_uv = add(f32(flat(uv)), 5126, len(uv), "VEC2", 34962)
a_jts = add(bytes(flat(jts)), 5121, len(jts), "VEC4", 34962)
a_wts = add(bytes(flat(wts)), 5121, len(wts), "VEC4", 34962, norm=True)
a_idx = add(struct.pack("<%dH" % len(idx), *idx), 5123, len(idx), "SCALAR", 34963)
ibm = []
for y in (0.0, 1.5, 3.0):
    ibm += [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, -y, 0, 1]
a_ibm = add(f32(ibm), 5126, 3, "MAT4")


def clip(name, times, angles, node):
    t = add(f32(times), 5126, len(times), "SCALAR", None, ([times[0]], [times[-1]]))
    r = add(f32(flat(quat_z(a) for a in angles)), 5126, len(angles), "VEC4")
    return {"name": name, "samplers": [{"input": t, "output": r, "interpolation": "LINEAR"}],
            "channels": [{"sampler": 0, "target": {"node": node, "path": "rotation"}}]}


anims = [clip("Idle-loop", [0, 0.5, 1.0], [0.0, 0.15, 0.0], 2),
         clip("Run-loop", [0, 0.4, 0.8], [0.0, 0.7, 0.0], 2),
         clip("Land", [0, 0.3], [0.5, 0.0], 2)]

images = []
for rgb in ((200, 120, 60), (255, 128, 0), (128, 128, 255)):
    data = png(*rgb)
    pad()
    views.append({"buffer": 0, "byteOffset": len(blob), "byteLength": len(data)})
    blob.extend(data)
    images.append({"bufferView": len(views) - 1, "mimeType": "image/png"})

gltf = {
    "asset": {"version": "2.0", "generator": "tools/make_rig.py"},
    "scene": 0,
    "scenes": [{"nodes": [0, 1]}],
    "nodes": [
        {"name": "Column", "mesh": 0, "skin": 0},
        {"name": "Bone0", "children": [2], "translation": [0, 0, 0]},
        {"name": "Bone1", "children": [3], "translation": [0, 1.5, 0]},
        {"name": "Bone2", "translation": [0, 1.5, 0]},
    ],
    "skins": [{"inverseBindMatrices": a_ibm, "joints": [1, 2, 3], "skeleton": 1}],
    "meshes": [{"name": "Column", "primitives": [{"attributes": {"POSITION": a_pos, "NORMAL": a_nor, "TEXCOORD_0": a_uv, "JOINTS_0": a_jts, "WEIGHTS_0": a_wts}, "indices": a_idx, "material": 0}]}],
    "materials": [{"name": "Stone", "pbrMetallicRoughness": {"baseColorTexture": {"index": 0}, "metallicRoughnessTexture": {"index": 1}}, "normalTexture": {"index": 2}}],
    "textures": [{"source": i} for i in range(3)],
    "images": images,
    "animations": anims,
    "bufferViews": views,
    "accessors": accs,
    "buffers": [{"byteLength": len(blob)}],
}
js = json.dumps(gltf, separators=(",", ":")).encode()
js += b" " * (-len(js) % 4)
bl = bytes(blob) + b"\0" * (-len(blob) % 4)
out = struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(bl))
out += struct.pack("<II", len(js), 0x4E4F534A) + js + struct.pack("<II", len(bl), 0x004E4942) + bl
with open(sys.argv[1] if len(sys.argv) > 1 else "src/testdata/models/rig.glb", "wb") as f:
    f.write(out)
