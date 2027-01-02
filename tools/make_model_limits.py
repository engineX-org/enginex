#!/usr/bin/env python3
"""Writes the models of the model loading checks and tests (CC0) into CHECKS_DIR (assets/3d/checks):

  scene_child.gltf  a base cube with an arm cube above it and a tip cube above that, each a child of the one below.
      The scene lists the arm, the base and the tip, so it names two nodes that are children of another node, which
      cgltf refuses. A fourth mesh is on no node.
  scene_child_fixed.gltf  the same file with the scene listing only the base, the top ancestor of the three.
  bind_pose.gltf  a bar 2 m long up +y of its mesh, skinned to one joint. The armature above the joint and the mesh
      node turns it 90 degrees about z and scales it by 1.5, and the inverse bind matrix keeps that, so the bind pose
      lays the bar 3 m long along -x. The file has no clip.
  node_scaled.gltf  a bar 0.03 m long along +x of its mesh, skinned to one joint under an armature. The mesh node has
      scale 100 and the inverse bind matrix keeps it, as in files exported from centimetres, so the bind pose draws
      the bar 3 m long. The file has no clip.
  node_unscaled.gltf  the same bar with the mesh node at scale 1, which draws it 0.03 m long.
  many_meshes.gltf  160 cubes of 0.3 m on a grid of 16 x 10, 0.5 m apart in x and y, each its own mesh on its own
      node: 320 GPU buffers, more than the 128 of sokol's default pool.
  split_mesh.gltf  one mesh, 'boxes', of four primitives: boxes of 0.8 m, red, green, blue and red, centred at x = -3,
      -1, 1 and 3, from y = 0 to 0.8. Each primitive has 24 vertices of its own.

Python standard library only; the files are the same on every run.

usage: make_model_limits.py CHECKS_DIR
"""
import base64
import json
import os
import struct
import sys

CUBE_FACES = [
    ((1, 0, 0), (0, 1, 0), (0, 0, 1)),
    ((-1, 0, 0), (0, 0, 1), (0, 1, 0)),
    ((0, 1, 0), (0, 0, 1), (1, 0, 0)),
    ((0, -1, 0), (1, 0, 0), (0, 0, 1)),
    ((0, 0, 1), (1, 0, 0), (0, 1, 0)),
    ((0, 0, -1), (0, 1, 0), (1, 0, 0)),
]


class Gltf:
    def __init__(self):
        self.blob = bytearray()
        self.views = []
        self.accs = []

    def add(self, data, ctype, count, typ, mm=None):
        while len(self.blob) % 4:
            self.blob.append(0)
        self.views.append({"buffer": 0, "byteOffset": len(self.blob), "byteLength": len(data)})
        self.blob.extend(data)
        a = {"bufferView": len(self.views) - 1, "componentType": ctype, "count": count, "type": typ}
        if mm:
            a["min"], a["max"] = mm
        self.accs.append(a)
        return len(self.accs) - 1

    def box(self, lo, hi):
        """Accessors of a box from lo to hi: positions, normals and indices."""
        pos, nor, idx = [], [], []
        c = [(lo[i] + hi[i]) / 2 for i in range(3)]
        h = [(hi[i] - lo[i]) / 2 for i in range(3)]
        for n, u, v in CUBE_FACES:
            base = len(pos)
            for su, sv in ((-1, -1), (1, -1), (1, 1), (-1, 1)):
                pos.append(tuple(c[i] + (n[i] + su * u[i] + sv * v[i]) * h[i] for i in range(3)))
                nor.append(n)
            idx += [base, base + 1, base + 2, base, base + 2, base + 3]
        p = self.add(b"".join(struct.pack("<3f", *q) for q in pos), 5126, len(pos), "VEC3", (list(lo), list(hi)))
        nn = self.add(b"".join(struct.pack("<3f", *q) for q in nor), 5126, len(nor), "VEC3")
        i = self.add(struct.pack("<%dH" % len(idx), *idx), 5123, len(idx), "SCALAR")
        return p, nn, i, len(pos)

    def write(self, path, doc):
        doc["accessors"] = self.accs
        doc["bufferViews"] = self.views
        doc["buffers"] = [{"byteLength": len(self.blob), "uri": "data:application/octet-stream;base64," + base64.b64encode(bytes(self.blob)).decode()}]
        with open(path, "w") as f:
            f.write(json.dumps(doc, indent=1) + "\n")


def material(rgb):
    return {"pbrMetallicRoughness": {"baseColorFactor": list(rgb) + [1], "metallicFactor": 0, "roughnessFactor": 0.8}}


def scene_child(path, listed):
    g = Gltf()
    p, n, i, _ = g.box((-0.5, 0, -0.5), (0.5, 1, 0.5))
    meshes = [{"primitives": [{"attributes": {"POSITION": p, "NORMAL": n}, "indices": i, "material": m}]} for m in range(4)]
    doc = {
        "asset": {"version": "2.0"},
        "scene": 0,
        "scenes": [{"nodes": listed}],
        "nodes": [
            {"name": "base", "mesh": 0, "translation": [0, 0, 0], "children": [1]},
            {"name": "arm", "mesh": 1, "translation": [0, 1, 0], "rotation": [0, 0.38268343, 0, 0.92387953], "children": [2]},
            {"name": "tip", "mesh": 2, "translation": [0, 1, 0], "scale": [0.5, 0.5, 0.5]},
        ],
        "meshes": meshes,
        "materials": [material((0.8, 0.2, 0.2)), material((0.2, 0.8, 0.2)), material((0.2, 0.2, 0.8)), material((0.8, 0.8, 0.2))],
    }
    g.write(path, doc)


def bind_pose(path):
    g = Gltf()
    lo, hi = (-0.1, 0, -0.1), (0.1, 2, 0.1)
    p, n, i, count = g.box(lo, hi)
    joints = g.add(struct.pack("<4B", 0, 0, 0, 0) * count, 5121, count, "VEC4")
    weights = g.add(struct.pack("<4f", 1, 0, 0, 0) * count, 5126, count, "VEC4")
    ibm = g.add(struct.pack("<16f", 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1), 5126, 1, "MAT4")
    doc = {
        "asset": {"version": "2.0"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [
            {"name": "armature", "rotation": [0, 0, 0.70710678, 0.70710678], "scale": [1.5, 1.5, 1.5], "children": [1, 2]},
            {"name": "bone"},
            {"name": "bar", "mesh": 0, "skin": 0},
        ],
        "skins": [{"name": "bar skin", "joints": [1], "skeleton": 1, "inverseBindMatrices": ibm}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": p, "NORMAL": n, "JOINTS_0": joints, "WEIGHTS_0": weights}, "indices": i, "material": 0}]}],
        "materials": [material((0.9, 0.5, 0.1))],
    }
    g.write(path, doc)


def node_scale(path, k):
    g = Gltf()
    p, n, i, count = g.box((0, -0.002, -0.002), (0.03, 0.002, 0.002))
    joints = g.add(struct.pack("<4B", 0, 0, 0, 0) * count, 5121, count, "VEC4")
    weights = g.add(struct.pack("<4f", 1, 0, 0, 0) * count, 5126, count, "VEC4")
    ibm = g.add(struct.pack("<16f", k, 0, 0, 0, 0, k, 0, 0, 0, 0, k, 0, 0, 0, 0, 1), 5126, 1, "MAT4")
    doc = {
        "asset": {"version": "2.0"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [
            {"name": "armature", "children": [1, 2]},
            {"name": "bone"},
            {"name": "bar", "mesh": 0, "skin": 0, "scale": [k, k, k]},
        ],
        "skins": [{"name": "bar skin", "joints": [1], "skeleton": 1, "inverseBindMatrices": ibm}],
        "meshes": [{"primitives": [{"attributes": {"POSITION": p, "NORMAL": n, "JOINTS_0": joints, "WEIGHTS_0": weights}, "indices": i, "material": 0}]}],
        "materials": [material((0.2, 0.7, 0.9))],
    }
    g.write(path, doc)


def many_meshes(path):
    g = Gltf()
    p, n, i, _ = g.box((-0.15, -0.15, -0.15), (0.15, 0.15, 0.15))
    cols, rows = 16, 10
    nodes, meshes = [], []
    for r in range(rows):
        for c in range(cols):
            k = r * cols + c
            meshes.append({"name": "cube %d" % k, "primitives": [{"attributes": {"POSITION": p, "NORMAL": n}, "indices": i, "material": 0}]})
            nodes.append({"name": "cube %d" % k, "mesh": k, "translation": [(c - (cols - 1) / 2) * 0.5, (r - (rows - 1) / 2) * 0.5, 0]})
    doc = {
        "asset": {"version": "2.0"},
        "scene": 0,
        "scenes": [{"nodes": list(range(len(nodes)))}],
        "nodes": nodes,
        "meshes": meshes,
        "materials": [material((0.9, 0.9, 0.9))],
    }
    g.write(path, doc)


def split_mesh(path):
    g = Gltf()
    prims = []
    for k, x in enumerate((-3, -1, 1, 3)):
        p, n, i, _ = g.box((x - 0.4, 0, -0.4), (x + 0.4, 0.8, 0.4))
        prims.append({"attributes": {"POSITION": p, "NORMAL": n}, "indices": i, "material": k})
    doc = {
        "asset": {"version": "2.0"},
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"name": "boxes", "mesh": 0}],
        "meshes": [{"name": "boxes", "primitives": prims}],
        "materials": [material((0.9, 0.1, 0.1)), material((0.1, 0.9, 0.1)), material((0.1, 0.1, 0.9)), material((0.9, 0.1, 0.1))],
    }
    g.write(path, doc)


def main():
    out = sys.argv[1]
    scene_child(os.path.join(out, "scene_child.gltf"), [1, 0, 2])
    scene_child(os.path.join(out, "scene_child_fixed.gltf"), [0])
    bind_pose(os.path.join(out, "bind_pose.gltf"))
    node_scale(os.path.join(out, "node_scaled.gltf"), 100)
    node_scale(os.path.join(out, "node_unscaled.gltf"), 1)
    many_meshes(os.path.join(out, "many_meshes.gltf"))
    split_mesh(os.path.join(out, "split_mesh.gltf"))
    if os.environ.get("ENGINEX_VERBOSITY") == "debug":
        print("make_model_limits: wrote 7 files to " + out)


if __name__ == "__main__":
    main()
