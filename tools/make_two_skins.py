#!/usr/bin/env python3
"""Writes the models of files with more than one skin (CC0):

  assets/3d/checks/twoskin.glb  for `--check=twoskin` and the animation test: two ribbons, one skin each, on one
      chain of four joints spine0 to spine3, 1 m apart up y. The left ribbon's skin names spine0 to spine2; the right
      one's names all four in another order, and its vertices are in a frame 0.4 m to the left of the armature's, which
      its inverse bind matrices undo. Both ribbons stand 0.4 m from the chain. The clip Bend turns spine1, spine2 and
      spine3 about z, so both ribbons bend together.
  src/testdata/models/two_skeletons.glb  for the animation test: two armatures of two joints with no joint in common,
      a_root and b_root, each with a child joint named tip, and a ribbon on each. The clip Wave moves the tip of the
      first 0.5 m along x, b_root 1 m along z and the tip of the second 1 m back along z, so that tip stays where it
      was unless b_root is locked.
  src/testdata/models/two_skins_two_poses.glb  for the animation test: two skins on joints j0 and j1 that agree on j0
      and bind j1 0.5 m apart, which no one transform of a skin's meshes reconciles. The right ribbon's top is bound
      with j1 0.5 m higher, so at rest it sits at 0.5 m. The clip Swing moves j1 0.5 m along x.
  src/testdata/models/two_skins_mirrored.glb  for the animation test: two skins on j0 and j1 whose inverse bind
      matrices differ by a mirror in x. The right ribbon is written at x = -0.5 with tangents along +x and comes out at
      x = 0.5.

Python standard library only; the files are the same on every run.

usage: make_two_skins.py CHECKS_DIR TESTDATA_DIR
"""
import json
import math
import os
import struct
import sys

HALF_WIDTH = 0.15
SIDE = 0.4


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
        if os.environ.get("ENGINEX_VERBOSITY", "error") == "debug":
            print("%s: %d bytes" % (path, total))

    def ribbon(self, pos, jts, wts, tangents=False):
        nor = [(0.0, 0.0, 1.0)] * len(pos)
        idx = []
        for i in range(len(pos) // 2 - 1):
            a, b = 2 * i, 2 * i + 1
            idx += [a, b, a + 2, b, b + 2, a + 2]
        lo = [min(p[k] for p in pos) for k in range(3)]
        hi = [max(p[k] for p in pos) for k in range(3)]
        attrs = {
            "POSITION": self.add(struct.pack("<%df" % (3 * len(pos)), *flat(pos)), 5126, len(pos), "VEC3", 34962, (lo, hi)),
            "NORMAL": self.add(struct.pack("<%df" % (3 * len(nor)), *flat(nor)), 5126, len(nor), "VEC3", 34962),
            "JOINTS_0": self.add(bytes(flat(jts)), 5121, len(jts), "VEC4", 34962),
            "WEIGHTS_0": self.add(struct.pack("<%df" % (4 * len(wts)), *flat(wts)), 5126, len(wts), "VEC4", 34962),
        }
        if tangents:
            tan = [(1.0, 0.0, 0.0, 1.0)] * len(pos)
            attrs["TANGENT"] = self.add(struct.pack("<%df" % (4 * len(tan)), *flat(tan)), 5126, len(tan), "VEC4", 34962)
        return {"attributes": attrs, "indices": self.add(struct.pack("<%dH" % len(idx), *idx), 5123, len(idx), "SCALAR", 34963), "material": 0}

    def ibm(self, mats):
        return self.add(struct.pack("<%df" % (16 * len(mats)), *flat(mats)), 5126, len(mats), "MAT4")

    def keys(self, times, rows, typ):
        a_t = self.add(struct.pack("<%df" % len(times), *times), 5126, len(times), "SCALAR", None, ([times[0]], [times[-1]]))
        a_v = self.add(struct.pack("<%df" % (len(rows) * len(rows[0])), *flat(rows)), 5126, len(rows), typ)
        return {"input": a_t, "output": a_v, "interpolation": "LINEAR"}


def flat(rows):
    return [v for r in rows for v in r]


def translate(x, y, z):
    return (1.0, 0, 0, 0, 0, 1.0, 0, 0, 0, 0, 1.0, 0, x, y, z, 1.0)


def material(rgb):
    return {"name": "Ribbon", "doubleSided": True, "pbrMetallicRoughness": {"baseColorFactor": list(rgb) + [1.0], "metallicFactor": 0.0, "roughnessFactor": 0.6}}


def chain_ribbon(g, x, rings, names, local_x):
    """A ribbon at `x` in the armature's frame, written at `local_x`, weighted to the spine joints of `names`."""
    pos, jts, wts = [], [], []
    top = max(int(n[5:]) for n in names)
    for k in range(rings):
        y = k / 10.0
        lo = min(int(math.floor(y)), top)
        hi = min(lo + 1, top)
        f = 0.0 if hi == lo else y - lo
        for dx in (-HALF_WIDTH, HALF_WIDTH):
            pos.append((local_x + dx, y, 0.0))
            jts.append((names.index("spine%d" % lo), names.index("spine%d" % hi), 0, 0))
            wts.append((1.0 - f, f, 0.0, 0.0))
    return g.ribbon(pos, jts, wts)


def twoskin(path):
    g = Gltf()
    left = ["spine0", "spine1", "spine2"]
    right = ["spine3", "spine1", "spine2", "spine0"]
    prim_l = chain_ribbon(g, -SIDE, 30, left, -SIDE)
    prim_r = chain_ribbon(g, SIDE, 35, right, 0.0)
    ibm_l = g.ibm([translate(0, -int(n[5:]), 0) for n in left])
    ibm_r = g.ibm([translate(SIDE, -int(n[5:]), 0) for n in right])
    turn = lambda deg: (0.0, 0.0, math.sin(math.radians(deg) / 2), math.cos(math.radians(deg) / 2))
    samplers, channels = [], []
    for node, deg in ((1, 40), (2, 40), (3, 30)):
        samplers.append(g.keys([0.0, 1.0], [turn(0), turn(deg)], "VEC4"))
        channels.append({"sampler": len(samplers) - 1, "target": {"node": node, "path": "rotation"}})
    nodes = [
        {"name": "spine0", "children": [1]},
        {"name": "spine1", "translation": [0, 1, 0], "children": [2]},
        {"name": "spine2", "translation": [0, 1, 0], "children": [3]},
        {"name": "spine3", "translation": [0, 1, 0]},
        {"name": "RibbonLeft", "mesh": 0, "skin": 0},
        {"name": "RibbonRight", "mesh": 1, "skin": 1, "translation": [SIDE, 0, 0]},
    ]
    doc = {
        "asset": {"version": "2.0", "generator": "tools/make_two_skins.py"},
        "scene": 0,
        "scenes": [{"nodes": [0, 4, 5]}],
        "nodes": nodes,
        "meshes": [
            {"name": "RibbonLeft", "primitives": [prim_l]},
            {"name": "RibbonRight", "primitives": [dict(prim_r, material=1)]},
        ],
        "materials": [material((0.9, 0.55, 0.2)), material((0.85, 0.2, 0.3))],
        "skins": [
            {"name": "Left", "inverseBindMatrices": ibm_l, "joints": [0, 1, 2], "skeleton": 0},
            {"name": "Right", "inverseBindMatrices": ibm_r, "joints": [3, 1, 2, 0], "skeleton": 0},
        ],
        "animations": [{"name": "Bend", "samplers": samplers, "channels": channels}],
    }
    g.write(path, doc)


def two_skeletons(path):
    g = Gltf()
    prims, samplers, channels = [], [], []
    roots = [(-2.0, 0.0, 0.0), (2.0, 0.0, 0.0)]
    moves = [(0.5, 0.0, 0.0), (0.0, 0.0, -1.0)]
    for x, _, _ in roots:
        pos = [(x - HALF_WIDTH, 0.0, 0.0), (x + HALF_WIDTH, 0.0, 0.0), (x - HALF_WIDTH, 1.0, 0.0), (x + HALF_WIDTH, 1.0, 0.0)]
        prims.append(g.ribbon(pos, [(0, 0, 0, 0)] * 2 + [(1, 0, 0, 0)] * 2, [(1.0, 0.0, 0.0, 0.0)] * 4))
    ibms = [g.ibm([translate(-x, 0, 0), translate(-x, -1, 0)]) for x, _, _ in roots]
    for i, m in enumerate(moves):
        samplers.append(g.keys([0.0, 1.0], [(0.0, 1.0, 0.0), (m[0], 1.0 + m[1], m[2])], "VEC3"))
        channels.append({"sampler": len(samplers) - 1, "target": {"node": 2 * i + 1, "path": "translation"}})
    samplers.append(g.keys([0.0, 1.0], [roots[1], (roots[1][0], 0.0, 1.0)], "VEC3"))
    channels.append({"sampler": len(samplers) - 1, "target": {"node": 2, "path": "translation"}})
    nodes = [
        {"name": "a_root", "translation": list(roots[0]), "children": [1]},
        {"name": "tip", "translation": [0, 1, 0]},
        {"name": "b_root", "translation": list(roots[1]), "children": [3]},
        {"name": "tip", "translation": [0, 1, 0]},
        {"name": "A", "mesh": 0, "skin": 0},
        {"name": "B", "mesh": 1, "skin": 1},
    ]
    doc = {
        "asset": {"version": "2.0", "generator": "tools/make_two_skins.py"},
        "scene": 0,
        "scenes": [{"nodes": [0, 2, 4, 5]}],
        "nodes": nodes,
        "meshes": [{"name": "A", "primitives": [prims[0]]}, {"name": "B", "primitives": [prims[1]]}],
        "materials": [material((0.8, 0.8, 0.8))],
        "skins": [
            {"inverseBindMatrices": ibms[0], "joints": [0, 1], "skeleton": 0},
            {"inverseBindMatrices": ibms[1], "joints": [2, 3], "skeleton": 2},
        ],
        "animations": [{"name": "Wave", "samplers": samplers, "channels": channels}],
    }
    g.write(path, doc)


def pair_on_j1(path, ibm_b, x_b, tangents, clip):
    """Two ribbons on j0 and j1 (1 m above it): the left at x = -0.5 bound as the skeleton stands, the right written
    at x = `x_b` with the inverse bind matrices `ibm_b`."""
    g = Gltf()
    jts = [(0, 0, 0, 0)] * 2 + [(1, 0, 0, 0)] * 2
    wts = [(1.0, 0.0, 0.0, 0.0)] * 4
    prims = []
    for x in (-0.5, x_b):
        pos = [(x - HALF_WIDTH, 0.0, 0.0), (x + HALF_WIDTH, 0.0, 0.0), (x - HALF_WIDTH, 1.0, 0.0), (x + HALF_WIDTH, 1.0, 0.0)]
        prims.append(g.ribbon(pos, jts, wts, tangents))
    ibm_a = g.ibm([translate(0, 0, 0), translate(0, -1, 0)])
    doc = {
        "asset": {"version": "2.0", "generator": "tools/make_two_skins.py"},
        "scene": 0,
        "scenes": [{"nodes": [0, 2, 3]}],
        "nodes": [{"name": "j0", "children": [1]}, {"name": "j1", "translation": [0, 1, 0]}, {"name": "Left", "mesh": 0, "skin": 0}, {"name": "Right", "mesh": 1, "skin": 1}],
        "meshes": [{"name": "Left", "primitives": [prims[0]]}, {"name": "Right", "primitives": [prims[1]]}],
        "materials": [material((0.8, 0.8, 0.8))],
        "skins": [{"inverseBindMatrices": ibm_a, "joints": [0, 1]}, {"inverseBindMatrices": g.ibm(ibm_b), "joints": [0, 1]}],
    }
    if clip:
        sampler = g.keys([0.0, 1.0], [(0.0, 1.0, 0.0), (0.5, 1.0, 0.0)], "VEC3")
        doc["animations"] = [{"name": clip, "samplers": [sampler], "channels": [{"sampler": 0, "target": {"node": 1, "path": "translation"}}]}]
    g.write(path, doc)


def mirror_x(m):
    """`m` times a mirror in x, both column-major."""
    return tuple(-v if k < 4 else v for k, v in enumerate(m))


if __name__ == "__main__":
    twoskin(os.path.join(sys.argv[1], "twoskin.glb"))
    two_skeletons(os.path.join(sys.argv[2], "two_skeletons.glb"))
    pair_on_j1(os.path.join(sys.argv[2], "two_skins_two_poses.glb"), [translate(0, 0, 0), translate(0, -1.5, 0)], 0.5, False, "Swing")
    pair_on_j1(os.path.join(sys.argv[2], "two_skins_mirrored.glb"), [mirror_x(translate(0, 0, 0)), mirror_x(translate(0, -1, 0))], -0.5, True, None)
