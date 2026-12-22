#!/usr/bin/env python3
"""Writes the two morph target models of `--morph-check` (examples/hero3d/assets/checks):

  morph_sparse.glb   a 5 x 5 grid of vertices, 2 m across, with three targets and the default weights 0, 0, 0.5:
                       lift   sparse: the top row of vertices moves up 0.5 m
                       slide  sparse: the right column moves right 0.4 m and its normals lean to the right
                       grow   dense: every vertex moves 25% away from the centre
  morph_skinned.glb  a ribbon on a chain of 9 joints with the target widen (dense: the two vertices of a ring move
                     0.3 m apart). The clip Curl bends the chain by turning every joint but the first and raises the
                     weight of widen from 0 to 1, so a widened ribbon shows whether a target is blended before the skin.
                     The clip Sway turns joint 1 and has no weights channel.

Python standard library only; the files are the same on every run.

usage: make_morph.py OUT_DIR
"""
import json
import math
import os
import struct
import sys


class Gltf:
    def __init__(self):
        self.blob = bytearray()
        self.views = []
        self.accs = []

    def pad(self):
        while len(self.blob) % 4:
            self.blob.append(0)

    def view(self, data, target=None):
        self.pad()
        v = {"buffer": 0, "byteOffset": len(self.blob), "byteLength": len(data)}
        if target:
            v["target"] = target
        self.views.append(v)
        self.blob.extend(data)
        return len(self.views) - 1

    def accessor(self, data, ctype, count, typ, target=None, mm=None):
        a = {"bufferView": self.view(data, target), "componentType": ctype, "count": count, "type": typ}
        if mm:
            a["min"], a["max"] = mm
        self.accs.append(a)
        return len(self.accs) - 1

    def vec3s(self, rows, target=None, with_range=False):
        flat = [x for r in rows for x in r]
        mm = None
        if with_range:
            mm = ([min(r[k] for r in rows) for k in range(3)], [max(r[k] for r in rows) for k in range(3)])
        return self.accessor(struct.pack("<%df" % len(flat), *flat), 5126, len(rows), "VEC3", target, mm)

    def sparse_vec3s(self, count, indices, rows):
        """An accessor of `count` VEC3 that is zero but at `indices`, where it has `rows` (a sparse accessor)."""
        iv = self.view(struct.pack("<%dH" % len(indices), *indices))
        vv = self.view(struct.pack("<%df" % (3 * len(rows)), *[x for r in rows for x in r]))
        self.accs.append({
            "componentType": 5126, "count": count, "type": "VEC3",
            "sparse": {"count": len(indices), "indices": {"bufferView": iv, "componentType": 5123}, "values": {"bufferView": vv}},
        })
        return len(self.accs) - 1

    def write(self, path, doc):
        doc["accessors"] = self.accs
        doc["bufferViews"] = self.views
        doc["buffers"] = [{"byteLength": len(self.blob)}]
        js = json.dumps(doc, separators=(",", ":")).encode()
        js += b" " * (-len(js) % 4)
        self.pad()
        total = 12 + 8 + len(js) + 8 + len(self.blob)
        with open(path, "wb") as f:
            f.write(struct.pack("<4sII", b"glTF", 2, total))
            f.write(struct.pack("<II", len(js), 0x4E4F534A) + js)
            f.write(struct.pack("<II", len(self.blob), 0x004E4942) + bytes(self.blob))
        print("%s: %d bytes" % (path, total))


def sparse_model(out):
    n = 5
    pos, nor, uv = [], [], []
    for j in range(n):
        for i in range(n):
            pos.append(((i - 2) * 0.5, (j - 2) * 0.5, 0.0))
            nor.append((0.0, 0.0, 1.0))
            uv.append((i / (n - 1), 1 - j / (n - 1)))
    idx = []
    for j in range(n - 1):
        for i in range(n - 1):
            a = j * n + i
            idx += [a, a + 1, a + n, a + 1, a + n + 1, a + n]
    g = Gltf()
    a_pos = g.vec3s(pos, 34962, True)
    a_nor = g.vec3s(nor, 34962)
    a_uv = g.accessor(struct.pack("<%df" % (2 * len(uv)), *[x for r in uv for x in r]), 5126, len(uv), "VEC2", 34962)
    a_idx = g.accessor(struct.pack("<%dH" % len(idx), *idx), 5123, len(idx), "SCALAR", 34963)
    top = [j * n + i for j in (n - 1,) for i in range(n)]
    lift = g.sparse_vec3s(len(pos), top, [(0.0, 0.5, 0.0)] * len(top))
    right = [j * n + (n - 1) for j in range(n)]
    slide = g.sparse_vec3s(len(pos), right, [(0.4, 0.0, 0.0)] * len(right))
    slide_n = g.sparse_vec3s(len(pos), right, [(0.5, 0.0, 0.0)] * len(right))
    grow = g.vec3s([(0.25 * x, 0.25 * y, 0.0) for (x, y, z) in pos])
    doc = {
        "asset": {"version": "2.0", "generator": "tools/make_morph.py"},
        "scene": 0, "scenes": [{"nodes": [0]}],
        "nodes": [{"name": "Grid", "mesh": 0}],
        "meshes": [{"name": "Grid", "weights": [0.0, 0.0, 0.5], "primitives": [{
            "attributes": {"POSITION": a_pos, "NORMAL": a_nor, "TEXCOORD_0": a_uv}, "indices": a_idx, "material": 0,
            "targets": [{"POSITION": lift}, {"POSITION": slide, "NORMAL": slide_n}, {"POSITION": grow}]}]}],
        "materials": [{"name": "Grid", "doubleSided": True, "pbrMetallicRoughness": {
            "baseColorFactor": [0.85, 0.45, 0.2, 1.0], "metallicFactor": 0.0, "roughnessFactor": 0.6}}],
    }
    g.write(os.path.join(out, "morph_sparse.glb"), doc)


JOINTS = 9
STEP = 0.4
HALF = 0.1
WIDEN = 0.3
BEND = 0.35


def skinned_model(out):
    pos, nor, uv, jts, wts, idx = [], [], [], [], [], []
    for i in range(JOINTS):
        for side, x in enumerate((-HALF, HALF)):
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
        ibm += [1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, 0, -i * STEP, 0, 1.0]
    g = Gltf()
    a_pos = g.vec3s(pos, 34962, True)
    a_nor = g.vec3s(nor, 34962)
    a_uv = g.accessor(struct.pack("<%df" % (2 * len(uv)), *[x for r in uv for x in r]), 5126, len(uv), "VEC2", 34962)
    a_jts = g.accessor(bytes(v for r in jts for v in r), 5121, len(jts), "VEC4", 34962)
    a_wts = g.accessor(struct.pack("<%df" % (4 * len(wts)), *[x for r in wts for x in r]), 5126, len(wts), "VEC4", 34962)
    a_idx = g.accessor(struct.pack("<%dH" % len(idx), *idx), 5123, len(idx), "SCALAR", 34963)
    a_ibm = g.accessor(struct.pack("<%df" % len(ibm), *ibm), 5126, JOINTS, "MAT4")
    widen = g.vec3s([((-WIDEN if k % 2 == 0 else WIDEN), 0.0, 0.0) for k in range(len(pos))])
    a_time = g.accessor(struct.pack("<2f", 0.0, 1.0), 5126, 2, "SCALAR", None, ([0.0], [1.0]))
    half = BEND / 2
    q_end = (0.0, 0.0, math.sin(half), math.cos(half))
    samplers, channels = [], []
    for i in range(1, JOINTS):
        a_val = g.accessor(struct.pack("<8f", 0.0, 0.0, 0.0, 1.0, *q_end), 5126, 2, "VEC4")
        samplers.append({"input": a_time, "output": a_val, "interpolation": "LINEAR"})
        channels.append({"sampler": len(samplers) - 1, "target": {"node": i, "path": "rotation"}})
    a_w = g.accessor(struct.pack("<2f", 0.0, 1.0), 5126, 2, "SCALAR")
    samplers.append({"input": a_time, "output": a_w, "interpolation": "LINEAR"})
    channels.append({"sampler": len(samplers) - 1, "target": {"node": JOINTS, "path": "weights"}})
    a_sway = g.accessor(struct.pack("<8f", 0.0, 0.0, 0.0, 1.0, 0.0, 0.0, math.sin(0.1), math.cos(0.1)), 5126, 2, "VEC4")
    sway = {"samplers": [{"input": a_time, "output": a_sway, "interpolation": "LINEAR"}], "channels": [{"sampler": 0, "target": {"node": 1, "path": "rotation"}}], "name": "Sway"}
    nodes = []
    for i in range(JOINTS):
        n = {"name": "joint_%d" % i}
        if i > 0:
            n["translation"] = [0.0, STEP, 0.0]
        if i < JOINTS - 1:
            n["children"] = [i + 1]
        nodes.append(n)
    nodes.append({"name": "Ribbon", "mesh": 0, "skin": 0})
    doc = {
        "asset": {"version": "2.0", "generator": "tools/make_morph.py"},
        "scene": 0, "scenes": [{"nodes": [0, JOINTS]}],
        "nodes": nodes,
        "meshes": [{"name": "Ribbon", "weights": [0.0], "primitives": [{
            "attributes": {"POSITION": a_pos, "NORMAL": a_nor, "TEXCOORD_0": a_uv, "JOINTS_0": a_jts, "WEIGHTS_0": a_wts},
            "indices": a_idx, "material": 0, "targets": [{"POSITION": widen}]}]}],
        "materials": [{"name": "Ribbon", "doubleSided": True, "pbrMetallicRoughness": {
            "baseColorFactor": [0.9, 0.5, 0.15, 1.0], "metallicFactor": 0.0, "roughnessFactor": 0.6}}],
        "skins": [{"name": "Chain", "inverseBindMatrices": a_ibm, "joints": list(range(JOINTS)), "skeleton": 0}],
        "animations": [{"name": "Curl", "samplers": samplers, "channels": channels}, sway],
    }
    g.write(os.path.join(out, "morph_skinned.glb"), doc)


if __name__ == "__main__":
    sparse_model(sys.argv[1])
    skinned_model(sys.argv[1])
