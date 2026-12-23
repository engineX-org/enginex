#!/usr/bin/env python3
"""Writes the malformed models of the `gltf:` tests in src/render3d/model.zig, which the loader must refuse:
  bad_joint_index.glb   a skinned ribbon on 2 joints in which one vertex is weighted to joint 5
  bad_sparse_index.glb  a mesh of 4 vertices whose morph target is a sparse accessor with an index of 9
  two_morph_meshes.glb  two meshes with 1 and with 2 morph targets, which one entity's weights cannot serve
Python standard library only.

usage: make_bad_models.py OUT_DIR
"""
import json
import os
import struct
import sys


def main():
    out = sys.argv[1]
    pos = [(-0.1, 0.0, 0.0), (0.1, 0.0, 0.0), (-0.1, 1.0, 0.0), (0.1, 1.0, 0.0)]
    nor = [(0.0, 0.0, 1.0)] * 4
    jts = [(0, 0, 0, 0), (0, 0, 0, 0), (5, 0, 0, 0), (5, 0, 0, 0)]
    wts = [(1.0, 0.0, 0.0, 0.0)] * 4
    idx = [0, 1, 2, 1, 3, 2]
    ibm = [1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, -1.0, 0, 1.0]
    blob = bytearray()
    views, accs = [], []

    def add(data, ctype, count, typ, target=None, mm=None):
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
        accs.append(a)
        return len(accs) - 1

    flat = lambda rows: [x for r in rows for x in r]
    a_pos = add(struct.pack("<12f", *flat(pos)), 5126, 4, "VEC3", 34962, ([-0.1, 0, 0], [0.1, 1, 0]))
    a_nor = add(struct.pack("<12f", *flat(nor)), 5126, 4, "VEC3", 34962)
    a_jts = add(bytes(flat(jts)), 5121, 4, "VEC4", 34962)
    a_wts = add(struct.pack("<16f", *flat(wts)), 5126, 4, "VEC4", 34962)
    a_idx = add(struct.pack("<6H", *idx), 5123, 6, "SCALAR", 34963)
    a_ibm = add(struct.pack("<32f", *ibm), 5126, 2, "MAT4")
    doc = {
        "asset": {"version": "2.0", "generator": "tools/make_bad_models.py"},
        "scene": 0, "scenes": [{"nodes": [0, 2]}],
        "nodes": [{"name": "j0", "children": [1]}, {"name": "j1", "translation": [0, 1, 0]}, {"name": "Ribbon", "mesh": 0, "skin": 0}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": a_pos, "NORMAL": a_nor, "JOINTS_0": a_jts, "WEIGHTS_0": a_wts}, "indices": a_idx}]}],
        "skins": [{"inverseBindMatrices": a_ibm, "joints": [0, 1], "skeleton": 0}],
        "accessors": accs, "bufferViews": views, "buffers": [{"byteLength": len(blob)}],
    }
    js = json.dumps(doc, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    while len(blob) % 4:
        blob.append(0)
    total = 12 + 8 + len(js) + 8 + len(blob)
    path = os.path.join(out, "bad_joint_index.glb")
    with open(path, "wb") as f:
        f.write(struct.pack("<4sII", b"glTF", 2, total))
        f.write(struct.pack("<II", len(js), 0x4E4F534A) + js)
        f.write(struct.pack("<II", len(blob), 0x004E4942) + bytes(blob))
    print("%s: %d bytes" % (path, total))


def glb(path, doc, blob):
    js = json.dumps(doc, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    while len(blob) % 4:
        blob.append(0)
    total = 12 + 8 + len(js) + 8 + len(blob)
    with open(path, "wb") as f:
        f.write(struct.pack("<4sII", b"glTF", 2, total))
        f.write(struct.pack("<II", len(js), 0x4E4F534A) + js)
        f.write(struct.pack("<II", len(blob), 0x004E4942) + bytes(blob))
    print("%s: %d bytes" % (path, total))


def morph_models(out):
    pos = [(0.0, 0.0, 0.0), (1.0, 0.0, 0.0), (0.0, 1.0, 0.0), (1.0, 1.0, 0.0)]
    blob = bytearray(struct.pack("<12f", *[x for r in pos for x in r]))
    blob += struct.pack("<6H", 0, 1, 2, 1, 3, 2)
    blob += struct.pack("<H2x", 9)
    blob += struct.pack("<3f", 0.0, 0.5, 0.0)
    blob += struct.pack("<12f", *([0.0] * 12))
    views = [
        {"buffer": 0, "byteOffset": 0, "byteLength": 48, "target": 34962},
        {"buffer": 0, "byteOffset": 48, "byteLength": 12, "target": 34963},
        {"buffer": 0, "byteOffset": 60, "byteLength": 2},
        {"buffer": 0, "byteOffset": 64, "byteLength": 12},
        {"buffer": 0, "byteOffset": 76, "byteLength": 48},
    ]
    base = [
        {"bufferView": 0, "componentType": 5126, "count": 4, "type": "VEC3", "min": [0, 0, 0], "max": [1, 1, 0]},
        {"bufferView": 1, "componentType": 5123, "count": 6, "type": "SCALAR"},
    ]
    sparse = {"componentType": 5126, "count": 4, "type": "VEC3", "sparse": {"count": 1, "indices": {"bufferView": 2, "componentType": 5123}, "values": {"bufferView": 3}}}
    doc = {
        "asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0]}], "nodes": [{"mesh": 0}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": 0}, "indices": 1, "targets": [{"POSITION": 2}]}]}],
        "accessors": base + [sparse], "bufferViews": views, "buffers": [{"byteLength": len(blob)}],
    }
    glb(os.path.join(out, "bad_sparse_index.glb"), doc, bytearray(blob))

    dense = {"bufferView": 4, "componentType": 5126, "count": 4, "type": "VEC3"}
    prim = lambda targets: {"attributes": {"POSITION": 0}, "indices": 1, "targets": [{"POSITION": 2} for _ in range(targets)]}
    doc = {
        "asset": {"version": "2.0"}, "scene": 0, "scenes": [{"nodes": [0, 1]}], "nodes": [{"mesh": 0}, {"mesh": 1}],
        "meshes": [{"primitives": [prim(1)]}, {"primitives": [prim(2)]}],
        "accessors": base + [dense], "bufferViews": views, "buffers": [{"byteLength": len(blob)}],
    }
    glb(os.path.join(out, "two_morph_meshes.glb"), doc, bytearray(blob))


if __name__ == "__main__":
    main()
    morph_models(sys.argv[1])
