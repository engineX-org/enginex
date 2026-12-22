#!/usr/bin/env python3
"""Writes the models of the eight-influence checks (CC0):

  examples/hero3d/assets/checks/influence8.glb  for `--influence8-check`: a ribbon on 8 joints, every vertex weighted to
      all 8 with distinct weights. The window of high weights slides from joint 0 at the bottom ring to joint 7 at the top
      one, and the weights of a vertex are sorted, so JOINTS_0 holds its 4 largest and JOINTS_1 its 4 smallest. The clip
      Spread moves joints 1 to 7 apart in the plane of the ribbon; a ribbon skinned with the 4 largest weights ends up
      0.3 m or more from where all 8 put it.
  src/testdata/models/bad_joint_index1.glb  for the loader test: the same kind of ribbon on 2 joints in which a vertex has
      a nonzero weight in WEIGHTS_1 to joint 5, which the skin does not have.
  src/testdata/models/three_sets.glb  for the loader test: a ribbon on 12 joints with three sets of joints and weights,
      joint k weighted (k + 1) / 78, so that the 8 largest weights are those of joints 4 to 11.

Python standard library only; the files are the same on every run.

usage: make_influence8.py CHECKS_DIR TESTDATA_DIR
"""
import json
import math
import os
import struct
import sys

JOINTS = 8
RINGS = 48
HEIGHT = 3.0
HALF_WIDTH = 0.15
SIGMA = 2.2
FLOOR = 0.1
TILT = 0.003
SHIFT = [(0.0, 0.0), (-2.4, 0.5), (-1.8, -0.6), (-2.6, 0.3), (2.4, 0.0), (1.8, 1.0), (2.6, -0.8), (3.0, 0.5)]


def weights_of(t):
    c = (JOINTS - 1) * t
    w = [FLOOR + math.exp(-((k - c) ** 2) / (2 * SIGMA * SIGMA)) + TILT * k for k in range(JOINTS)]
    s = sum(w)
    return [x / s for x in w]


class Gltf:
    def __init__(self):
        self.blob = bytearray()
        self.views = []
        self.accs = []

    def add(self, data, ctype, count, typ, target=None, mm=None):
        while len(self.blob) % 4:
            self.blob.append(0)
        view = {"buffer": 0, "byteOffset": len(self.blob), "byteLength": len(data)}
        if target:
            view["target"] = target
        self.views.append(view)
        self.blob.extend(data)
        a = {"bufferView": len(self.views) - 1, "componentType": ctype, "count": count, "type": typ}
        if mm:
            a["min"], a["max"] = mm
        self.accs.append(a)
        return len(self.accs) - 1

    def write(self, path, doc):
        doc["accessors"] = self.accs
        doc["bufferViews"] = self.views
        while len(self.blob) % 4:
            self.blob.append(0)
        doc["buffers"] = [{"byteLength": len(self.blob)}]
        js = json.dumps(doc, separators=(",", ":")).encode()
        js += b" " * (-len(js) % 4)
        total = 12 + 8 + len(js) + 8 + len(self.blob)
        with open(path, "wb") as f:
            f.write(struct.pack("<4sII", b"glTF", 2, total))
            f.write(struct.pack("<II", len(js), 0x4E4F534A) + js)
            f.write(struct.pack("<II", len(self.blob), 0x004E4942) + bytes(self.blob))
        print("%s: %d bytes" % (path, total))


def flat(rows):
    return [v for r in rows for v in r]


def ribbon(g, pos, *sets):
    nor = [(0.0, 0.0, 1.0)] * len(pos)
    idx = []
    for i in range(len(pos) // 2 - 1):
        a, b = 2 * i, 2 * i + 1
        idx += [a, b, a + 2, b, b + 2, a + 2]
    lo = [min(p[k] for p in pos) for k in range(3)]
    hi = [max(p[k] for p in pos) for k in range(3)]
    attrs = {
        "POSITION": g.add(struct.pack("<%df" % (3 * len(pos)), *flat(pos)), 5126, len(pos), "VEC3", 34962, (lo, hi)),
        "NORMAL": g.add(struct.pack("<%df" % (3 * len(nor)), *flat(nor)), 5126, len(nor), "VEC3", 34962),
    }
    for n, (jts, wts) in enumerate(sets):
        attrs["JOINTS_%d" % n] = g.add(bytes(flat(jts)), 5121, len(jts), "VEC4", 34962)
        attrs["WEIGHTS_%d" % n] = g.add(struct.pack("<%df" % (4 * len(wts)), *flat(wts)), 5126, len(wts), "VEC4", 34962)
    return attrs, g.add(struct.pack("<%dH" % len(idx), *idx), 5123, len(idx), "SCALAR", 34963)


def identity_ibm(n):
    return [v for _ in range(n) for v in (1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0)]


def check_model(path):
    g = Gltf()
    pos, j0, w0, j1, w1 = [], [], [], [], []
    for i in range(RINGS):
        t = i / (RINGS - 1)
        order = sorted(range(JOINTS), key=lambda k: -weights_of(t)[k])
        w = weights_of(t)
        for x in (-HALF_WIDTH, HALF_WIDTH):
            pos.append((x, HEIGHT * t, 0.0))
            j0.append(tuple(order[:4]))
            w0.append(tuple(w[k] for k in order[:4]))
            j1.append(tuple(order[4:]))
            w1.append(tuple(w[k] for k in order[4:]))
    attrs, a_idx = ribbon(g, pos, (j0, w0), (j1, w1))
    a_ibm = g.add(struct.pack("<%df" % (16 * JOINTS), *identity_ibm(JOINTS)), 5126, JOINTS, "MAT4")
    a_time = g.add(struct.pack("<2f", 0.0, 1.0), 5126, 2, "SCALAR", None, ([0.0], [1.0]))
    samplers, channels = [], []
    for k in range(1, JOINTS):
        vals = struct.pack("<6f", 0.0, 0.0, 0.0, SHIFT[k][0], SHIFT[k][1], 0.0)
        a_val = g.add(vals, 5126, 2, "VEC3")
        samplers.append({"input": a_time, "output": a_val, "interpolation": "LINEAR"})
        channels.append({"sampler": len(samplers) - 1, "target": {"node": k, "path": "translation"}})
    nodes = [{"name": "joint_0", "children": list(range(1, JOINTS))}]
    nodes += [{"name": "joint_%d" % k} for k in range(1, JOINTS)]
    nodes.append({"name": "Ribbon", "mesh": 0, "skin": 0})
    doc = {
        "asset": {"version": "2.0", "generator": "tools/make_influence8.py"},
        "scene": 0,
        "scenes": [{"nodes": [0, JOINTS]}],
        "nodes": nodes,
        "meshes": [{"name": "Ribbon", "primitives": [{"attributes": attrs, "indices": a_idx, "material": 0}]}],
        "materials": [{"name": "Ribbon", "doubleSided": True, "pbrMetallicRoughness": {
            "baseColorFactor": [0.9, 0.55, 0.2, 1.0], "metallicFactor": 0.0, "roughnessFactor": 0.6}}],
        "skins": [{"name": "Spread", "inverseBindMatrices": a_ibm, "joints": list(range(JOINTS)), "skeleton": 0}],
        "animations": [{"name": "Spread", "samplers": samplers, "channels": channels}],
    }
    g.write(path, doc)
    report()


def report():
    """How far the 4 largest weights put a ring from where all 8 do, at the end of the clip."""
    far = []
    for i in range(RINGS):
        t = i / (RINGS - 1)
        w = weights_of(t)
        order = sorted(range(JOINTS), key=lambda k: -w[k])
        full = [HEIGHT * t + sum(w[k] * SHIFT[k][1] for k in range(JOINTS)), sum(w[k] * SHIFT[k][0] for k in range(JOINTS))]
        kept = sum(w[k] for k in order[:4])
        part = [HEIGHT * t + sum(w[k] * SHIFT[k][1] for k in order[:4]) / kept, sum(w[k] * SHIFT[k][0] for k in order[:4]) / kept]
        far.append(math.hypot(full[0] - part[0], full[1] - part[1]))
    print("4 of 8 influences: ring off by %.2f m at least, %.2f m on average" % (min(far), sum(far) / len(far)))


def bad_model(path):
    g = Gltf()
    pos = [(-0.1, 0.0, 0.0), (0.1, 0.0, 0.0), (-0.1, 1.0, 0.0), (0.1, 1.0, 0.0)]
    j0 = [(0, 1, 0, 0)] * 4
    w0 = [(0.5, 0.5, 0.0, 0.0)] * 4
    j1 = [(0, 0, 0, 0), (0, 0, 0, 0), (5, 0, 0, 0), (5, 0, 0, 0)]
    w1 = [(0.0, 0.0, 0.0, 0.0), (0.0, 0.0, 0.0, 0.0), (0.2, 0.0, 0.0, 0.0), (0.2, 0.0, 0.0, 0.0)]
    attrs, a_idx = ribbon(g, pos, (j0, w0), (j1, w1))
    a_ibm = g.add(struct.pack("<%df" % (16 * 2), *identity_ibm(2)), 5126, 2, "MAT4")
    doc = {
        "asset": {"version": "2.0", "generator": "tools/make_influence8.py"},
        "scene": 0, "scenes": [{"nodes": [0, 2]}],
        "nodes": [{"name": "j0", "children": [1]}, {"name": "j1", "translation": [0, 1, 0]}, {"name": "Ribbon", "mesh": 0, "skin": 0}],
        "meshes": [{"primitives": [{"attributes": attrs, "indices": a_idx}]}],
        "skins": [{"inverseBindMatrices": a_ibm, "joints": [0, 1], "skeleton": 0}],
    }
    g.write(path, doc)


def three_sets_model(path):
    g = Gltf()
    n = 12
    pos = [(-0.1, 0.0, 0.0), (0.1, 0.0, 0.0), (-0.1, 1.0, 0.0), (0.1, 1.0, 0.0)]
    w = [(k + 1) / 78.0 for k in range(n)]
    sets = []
    for s in range(3):
        ks = [n - 1 - 4 * s - i for i in range(4)]
        sets.append(([tuple(ks)] * 4, [tuple(w[k] for k in ks)] * 4))
    attrs, a_idx = ribbon(g, pos, *sets)
    a_ibm = g.add(struct.pack("<%df" % (16 * n), *identity_ibm(n)), 5126, n, "MAT4")
    doc = {
        "asset": {"version": "2.0", "generator": "tools/make_influence8.py"},
        "scene": 0, "scenes": [{"nodes": [0, n]}],
        "nodes": [{"name": "j0", "children": list(range(1, n))}] + [{"name": "j%d" % k} for k in range(1, n)] + [{"name": "Ribbon", "mesh": 0, "skin": 0}],
        "meshes": [{"primitives": [{"attributes": attrs, "indices": a_idx}]}],
        "skins": [{"inverseBindMatrices": a_ibm, "joints": list(range(n)), "skeleton": 0}],
    }
    g.write(path, doc)


if __name__ == "__main__":
    check_model(os.path.join(sys.argv[1], "influence8.glb"))
    bad_model(os.path.join(sys.argv[2], "bad_joint_index1.glb"))
    three_sets_model(os.path.join(sys.argv[2], "three_sets.glb"))
