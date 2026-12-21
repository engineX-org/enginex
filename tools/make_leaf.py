#!/usr/bin/env python3
"""Writes examples/hero3d/assets/props/leaf.glb, leaf_skinned.glb and leaf_blend.glb: a 2 x 2 m cut-out
leaf (a glTF material in alpha mode MASK, cutoff 0.5, double sided) with big notches and holes, as a plain
mesh, as a mesh on two joints whose clip `Sway-loop` bends the top sideways, and as a plain mesh in alpha
mode BLEND. Made for the temporal antialiasing check of masked and blended surfaces. CC0 1.0.

    python3 tools/make_leaf.py
"""
import json
import math
import struct
import zlib

SIZE = 256
OUT = "examples/hero3d/assets/props/"


def texture():
    rows = []
    for j in range(SIZE):
        row = bytearray([0])
        for i in range(SIZE):
            u = (i + 0.5) / SIZE * 2 - 1
            v = 1 - (j + 0.5) / SIZE * 2
            inside = (u / 0.92) ** 2 + (v / 0.96) ** 2 < 1
            notch = abs(v - 0.5 * u - 0.1) < 0.07 and u > 0.1 or abs(v + 0.6 * u + 0.35) < 0.07 and u < -0.1
            hole = (u - 0.45) ** 2 + (v + 0.4) ** 2 < 0.04 or (u + 0.4) ** 2 + (v - 0.45) ** 2 < 0.03
            vein = abs(u) < 0.035 or abs(abs(u) - (v + 1) * 0.35) < 0.025 and v < 0.7
            a = 255 if inside and not notch and not hole else 0
            rgb = (235, 225, 60) if vein else (30 + int(40 * (v + 1) / 2), 170, 40)
            row += bytes(rgb + (a,))
        rows.append(bytes(row))

    def chunk(tag, data):
        body = tag + data
        return struct.pack(">I", len(data)) + body + struct.pack(">I", zlib.crc32(body))

    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", SIZE, SIZE, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(b"".join(rows), 9)) + chunk(b"IEND", b""))


def f32(vals):
    return struct.pack("<%df" % len(vals), *vals)


def write(path, skinned, png, mode="MASK"):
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

    ys = [-1.0, 0.0, 1.0] if skinned else [-1.0, 1.0]
    pos, uv, jts, wts, idx = [], [], [], [], []
    for y in ys:
        for x in (-1.0, 1.0):
            pos.append((x, y, 0.0))
            uv.append(((x + 1) / 2, (1 - y) / 2))
            if y < 0:
                jts.append((0, 0, 0, 0))
                wts.append((255, 0, 0, 0))
            elif y == 0:
                jts.append((0, 1, 0, 0))
                wts.append((128, 127, 0, 0))
            else:
                jts.append((1, 0, 0, 0))
                wts.append((255, 0, 0, 0))
    for r in range(len(ys) - 1):
        a = r * 2
        idx += [a, a + 1, a + 2, a + 1, a + 3, a + 2]
    attrs = {}
    attrs["POSITION"] = add(f32([c for p in pos for c in p]), 5126, len(pos), "VEC3", 34962, ([-1, -1, 0], [1, 1, 0]))
    attrs["NORMAL"] = add(f32([0, 0, 1] * len(pos)), 5126, len(pos), "VEC3", 34962)
    attrs["TEXCOORD_0"] = add(f32([c for t in uv for c in t]), 5126, len(uv), "VEC2", 34962)
    if skinned:
        attrs["JOINTS_0"] = add(bytes([c for j in jts for c in j]), 5121, len(jts), "VEC4", 34962)
        attrs["WEIGHTS_0"] = add(bytes([c for w in wts for c in w]), 5121, len(wts), "VEC4", 34962, norm=True)
    a_idx = add(struct.pack("<%dH" % len(idx), *idx), 5123, len(idx), "SCALAR", 34963)

    pad()
    views.append({"buffer": 0, "byteOffset": len(blob), "byteLength": len(png)})
    blob.extend(png)
    image_view = len(views) - 1

    gltf = {
        "asset": {"version": "2.0", "generator": "tools/make_leaf.py"},
        "scene": 0,
        "meshes": [{"name": "Leaf", "primitives": [{"attributes": attrs, "indices": a_idx, "material": 0}]}],
        "materials": [{"name": "Leaf", "alphaMode": mode, "alphaCutoff": 0.5, "doubleSided": True,
                       "pbrMetallicRoughness": {"baseColorTexture": {"index": 0}, "metallicFactor": 0.0, "roughnessFactor": 0.9}}],
        "textures": [{"source": 0, "sampler": 0}],
        "samplers": [{"magFilter": 9729, "minFilter": 9987, "wrapS": 33071, "wrapT": 33071}],
        "images": [{"bufferView": image_view, "mimeType": "image/png"}],
    }
    if skinned:
        ibm = [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 1, 0, 1,
               1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, -1, 0, 1]
        a_ibm = add(f32(ibm), 5126, 2, "MAT4")
        times = [0.0, 0.5, 1.0]
        a_t = add(f32(times), 5126, 3, "SCALAR", None, ([0.0], [1.0]))
        a_v = add(f32([0, 2, 0, 0.6, 2, 0, 0, 2, 0]), 5126, 3, "VEC3")
        gltf["scenes"] = [{"nodes": [0, 1]}]
        gltf["nodes"] = [{"name": "Leaf", "mesh": 0, "skin": 0},
                         {"name": "Bone0", "children": [2], "translation": [0, -1, 0]},
                         {"name": "Bone1", "translation": [0, 2, 0]}]
        gltf["skins"] = [{"inverseBindMatrices": a_ibm, "joints": [1, 2], "skeleton": 1}]
        gltf["animations"] = [{"name": "Sway-loop", "samplers": [{"input": a_t, "output": a_v, "interpolation": "LINEAR"}],
                               "channels": [{"sampler": 0, "target": {"node": 2, "path": "translation"}}]}]
    else:
        gltf["scenes"] = [{"nodes": [0]}]
        gltf["nodes"] = [{"name": "Leaf", "mesh": 0}]
    gltf["bufferViews"] = views
    gltf["accessors"] = accs
    gltf["buffers"] = [{"byteLength": len(blob) + (-len(blob) % 4)}]

    js = json.dumps(gltf, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    bl = bytes(blob) + b"\0" * (-len(blob) % 4)
    out = struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(bl))
    out += struct.pack("<II", len(js), 0x4E4F534A) + js + struct.pack("<II", len(bl), 0x004E4942) + bl
    with open(path, "wb") as f:
        f.write(out)


image = texture()
write(OUT + "leaf.glb", False, image)
write(OUT + "leaf_skinned.glb", True, image)
write(OUT + "leaf_blend.glb", False, image, "BLEND")
