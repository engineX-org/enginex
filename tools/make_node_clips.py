#!/usr/bin/env python3
"""Writes src/testdata/models/node_clips.glb (CC0) for the tests of clips on nodes without a skin:

  Armature, a node that no skin names, holds the joint hips of the skin of the triangle body. The triangle door, a
  mesh without a skin, stands at x = 3. The file has three clips: the first has no name and moves Armature 1 m up
  y and door 2 m along x over one second; the second is named node_clips_0, which the name the loader would give
  the first takes; the third has no name.

Python standard library only; the file is the same on every run.

usage: make_node_clips.py OUT.glb
"""
import json
import os
import struct
import sys


def main():
    blob = bytearray()
    views = []
    accs = []

    def add(fmt, rows, kind, comp, target=None, minmax=False):
        while len(blob) % 4:
            blob.append(0)
        start = len(blob)
        for r in rows:
            blob.extend(struct.pack("<" + fmt, *r))
        view = {"buffer": 0, "byteOffset": start, "byteLength": len(blob) - start}
        if target:
            view["target"] = target
        views.append(view)
        acc = {"bufferView": len(views) - 1, "componentType": comp, "count": len(rows), "type": kind}
        if minmax:
            acc["min"] = [min(r[k] for r in rows) for k in range(len(rows[0]))]
            acc["max"] = [max(r[k] for r in rows) for k in range(len(rows[0]))]
        accs.append(acc)
        return len(accs) - 1

    tri = [(0.0, 0.0, 0.0), (1.0, 0.0, 0.0), (0.0, 1.0, 0.0)]
    body_pos = add("3f", tri, "VEC3", 5126, 34962, True)
    joints = add("4B", [(0, 0, 0, 0)] * 3, "VEC4", 5121, 34962)
    weights = add("4f", [(1.0, 0.0, 0.0, 0.0)] * 3, "VEC4", 5126, 34962)
    door_pos = add("3f", tri, "VEC3", 5126, 34962, True)
    times = add("f", [(0.0,), (1.0,)], "SCALAR", 5126, None, True)
    rise = add("3f", [(0.0, 0.0, 0.0), (0.0, 1.0, 0.0)], "VEC3", 5126)
    slide = add("3f", [(3.0, 0.0, 0.0), (5.0, 0.0, 0.0)], "VEC3", 5126)
    still = add("3f", [(3.0, 0.0, 0.0), (3.0, 0.0, 0.0)], "VEC3", 5126)

    def sampler(out):
        return {"input": times, "output": out, "interpolation": "LINEAR"}

    def door_only():
        return {"samplers": [sampler(still)], "channels": [{"sampler": 0, "target": {"node": 3, "path": "translation"}}]}

    named = door_only()
    named["name"] = "node_clips_0"
    doc = {
        "asset": {"version": "2.0", "generator": "make_node_clips.py"},
        "scene": 0,
        "scenes": [{"nodes": [0, 2, 3]}],
        "nodes": [
            {"name": "Armature", "children": [1]},
            {"name": "hips"},
            {"name": "body", "mesh": 0, "skin": 0},
            {"name": "door", "mesh": 1, "translation": [3.0, 0.0, 0.0]},
        ],
        "meshes": [
            {"name": "body", "primitives": [{"attributes": {"POSITION": body_pos, "JOINTS_0": joints, "WEIGHTS_0": weights}}]},
            {"name": "door", "primitives": [{"attributes": {"POSITION": door_pos}}]},
        ],
        "skins": [{"joints": [1]}],
        "animations": [
            {
                "samplers": [sampler(rise), sampler(slide)],
                "channels": [
                    {"sampler": 0, "target": {"node": 0, "path": "translation"}},
                    {"sampler": 1, "target": {"node": 3, "path": "translation"}},
                ],
            },
            named,
            door_only(),
        ],
        "accessors": accs,
        "bufferViews": views,
        "buffers": [{"byteLength": len(blob)}],
    }
    js = json.dumps(doc, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    while len(blob) % 4:
        blob.append(0)
    total = 12 + 8 + len(js) + 8 + len(blob)
    with open(sys.argv[1], "wb") as f:
        f.write(struct.pack("<4sII", b"glTF", 2, total))
        f.write(struct.pack("<II", len(js), 0x4E4F534A) + js)
        f.write(struct.pack("<II", len(blob), 0x004E4942) + bytes(blob))
    if os.environ.get("ENGINEX_VERBOSITY", "error") == "debug":
        print("%s: %d bytes" % (sys.argv[1], total))


if __name__ == "__main__":
    main()
