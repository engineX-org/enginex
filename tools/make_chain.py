#!/usr/bin/env python3
"""Writes examples/hero3d/assets/checks/chain256.glb: a ribbon on a chain of 256 joints, for `--skin256-check`.

Joint i is a child of joint i - 1, 0.02 m above it, and the vertices of ring i (two, 0.2 m apart) are weighted to
joint i alone, so a vertex of a joint above 63 moves only if the palette has that joint. The clip Curl turns every
joint but the first by the same angle about z, which bends the straight ribbon into an arc of 0.6 turn.
Python standard library only; the file is the same on every run.

usage: make_chain.py OUT.glb
"""
import json
import math
import struct
import sys

JOINTS = 256
STEP = 0.02
HALF_WIDTH = 0.1
TURN = 0.6 * 2 * math.pi
ANGLE = TURN / (JOINTS - 1)


def main():
    out = sys.argv[1]
    pos, nor, uv, jts, wts, idx = [], [], [], [], [], []
    for i in range(JOINTS):
        for side, x in enumerate((-HALF_WIDTH, HALF_WIDTH)):
            pos.append((x, i * STEP, 0.0))
            nor.append((0.0, 0.0, 1.0))
            uv.append((float(side), i / (JOINTS - 1)))
            jts.append((i, 0, 0, 0))
            wts.append((1.0, 0.0, 0.0, 0.0))
    for i in range(JOINTS - 1):
        a, b = 2 * i, 2 * i + 1
        idx += [a, b, a + 2, b, b + 2, a + 2]
    ibm = []
    for i in range(JOINTS):
        m = [1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, -i * STEP, 0, 1.0]
        ibm += m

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

    def flat(rows):
        return [v for r in rows for v in r]

    lo = [min(p[k] for p in pos) for k in range(3)]
    hi = [max(p[k] for p in pos) for k in range(3)]
    a_pos = add(struct.pack("<%df" % (3 * len(pos)), *flat(pos)), 5126, len(pos), "VEC3", 34962, (lo, hi))
    a_nor = add(struct.pack("<%df" % (3 * len(nor)), *flat(nor)), 5126, len(nor), "VEC3", 34962)
    a_uv = add(struct.pack("<%df" % (2 * len(uv)), *flat(uv)), 5126, len(uv), "VEC2", 34962)
    a_jts = add(bytes(v for r in jts for v in r), 5121, len(jts), "VEC4", 34962)
    a_wts = add(struct.pack("<%df" % (4 * len(wts)), *flat(wts)), 5126, len(wts), "VEC4", 34962)
    a_idx = add(struct.pack("<%dH" % len(idx), *idx), 5123, len(idx), "SCALAR", 34963)
    a_ibm = add(struct.pack("<%df" % len(ibm), *ibm), 5126, JOINTS, "MAT4")
    a_time = add(struct.pack("<2f", 0.0, 1.0), 5126, 2, "SCALAR", None, ([0.0], [1.0]))

    half = ANGLE / 2
    q_end = (0.0, 0.0, math.sin(half), math.cos(half))
    samplers, channels = [], []
    for i in range(1, JOINTS):
        vals = struct.pack("<8f", 0.0, 0.0, 0.0, 1.0, *q_end)
        a_val = add(vals, 5126, 2, "VEC4")
        samplers.append({"input": a_time, "output": a_val, "interpolation": "LINEAR"})
        channels.append({"sampler": len(samplers) - 1, "target": {"node": i, "path": "rotation"}})

    nodes = []
    for i in range(JOINTS):
        n = {"name": "joint_%03d" % i}
        if i > 0:
            n["translation"] = [0.0, STEP, 0.0]
        if i < JOINTS - 1:
            n["children"] = [i + 1]
        nodes.append(n)
    nodes.append({"name": "Ribbon", "mesh": 0, "skin": 0})

    doc = {
        "asset": {"version": "2.0", "generator": "tools/make_chain.py"},
        "scene": 0,
        "scenes": [{"nodes": [0, JOINTS]}],
        "nodes": nodes,
        "meshes": [{"name": "Ribbon", "primitives": [{
            "attributes": {"POSITION": a_pos, "NORMAL": a_nor, "TEXCOORD_0": a_uv, "JOINTS_0": a_jts, "WEIGHTS_0": a_wts},
            "indices": a_idx, "material": 0}]}],
        "materials": [{"name": "Ribbon", "doubleSided": True, "pbrMetallicRoughness": {
            "baseColorFactor": [0.9, 0.55, 0.2, 1.0], "metallicFactor": 0.0, "roughnessFactor": 0.6}}],
        "skins": [{"name": "Chain", "inverseBindMatrices": a_ibm, "joints": list(range(JOINTS)), "skeleton": 0}],
        "animations": [{"name": "Curl", "samplers": samplers, "channels": channels}],
        "accessors": accs,
        "bufferViews": views,
        "buffers": [{"byteLength": len(blob)}],
    }
    js = json.dumps(doc, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    pad()
    total = 12 + 8 + len(js) + 8 + len(blob)
    with open(out, "wb") as f:
        f.write(struct.pack("<4sII", b"glTF", 2, total))
        f.write(struct.pack("<II", len(js), 0x4E4F534A) + js)
        f.write(struct.pack("<II", len(blob), 0x004E4942) + bytes(blob))
    print("%s: %d joints, %d vertices, %d bytes" % (out, JOINTS, len(pos), total))


if __name__ == "__main__":
    main()
