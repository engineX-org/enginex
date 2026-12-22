#!/usr/bin/env python3
"""Writes src/testdata/models/bad_joint_index.glb: a skinned ribbon on 2 joints in which one vertex is weighted to joint 5.
The loader must refuse it (`gltf:` test in src/r3d/model.zig). Python standard library only.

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


if __name__ == "__main__":
    main()
