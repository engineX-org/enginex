#!/usr/bin/env python3
"""Cut a glTF binary (.glb) down to the clips a game uses.

usage: trim_glb.py IN.glb OUT.glb --clips Idle_Loop,Walk_Loop,... [--max-joints N] [--mesh-only | --clips-only]

Clips not listed are dropped, together with the accessors and buffer data only they used. The skin keeps all its
joints (the engine takes 256). With --max-joints, while the skin has more joints than N its last joint is dropped
if no vertex is weighted to it, along with the channels that animate it. With --mesh-only the file keeps no clips
(a model that takes its clips from a library). With --clips-only it keeps no meshes, materials or images: a clip
library for the model of the same skeleton (see `src/render3d/clip_library.zig`). Python standard library only.
"""
import argparse
import json
import struct

COMPONENT_SIZE = {5120: 1, 5121: 1, 5122: 2, 5123: 2, 5125: 4, 5126: 4}
TYPE_COUNT = {"SCALAR": 1, "VEC2": 2, "VEC3": 3, "VEC4": 4, "MAT2": 4, "MAT3": 9, "MAT4": 16}


def read_glb(path):
    data = open(path, "rb").read()
    magic, version, _ = struct.unpack("<4sII", data[:12])
    if magic != b"glTF" or version != 2:
        raise SystemExit(f"{path}: not a glTF 2 binary")
    pos = 12
    doc = None
    blob = b""
    while pos < len(data):
        n, kind = struct.unpack("<II", data[pos:pos + 8])
        chunk = data[pos + 8:pos + 8 + n]
        if kind == 0x4E4F534A:
            doc = json.loads(chunk)
        elif kind == 0x004E4942:
            blob = chunk
        pos += 8 + n
    return doc, blob


def write_glb(path, doc, blob):
    js = json.dumps(doc, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    blob += b"\0" * (-len(blob) % 4)
    total = 12 + 8 + len(js) + 8 + len(blob)
    with open(path, "wb") as f:
        f.write(struct.pack("<4sII", b"glTF", 2, total))
        f.write(struct.pack("<II", len(js), 0x4E4F534A) + js)
        f.write(struct.pack("<II", len(blob), 0x004E4942) + blob)


def accessor_values(doc, blob, index):
    acc = doc["accessors"][index]
    view = doc["bufferViews"][acc["bufferView"]]
    size = COMPONENT_SIZE[acc["componentType"]]
    width = TYPE_COUNT[acc["type"]]
    stride = view.get("byteStride", size * width)
    base = view.get("byteOffset", 0) + acc.get("byteOffset", 0)
    fmt = {5121: "B", 5123: "H", 5125: "I", 5126: "f"}[acc["componentType"]]
    out = []
    for i in range(acc["count"]):
        out.append(struct.unpack_from("<" + fmt * width, blob, base + i * stride))
    return out


def drop_extra_joints(doc, blob, limit):
    skin = doc["skins"][0]
    while len(skin["joints"]) > limit:
        last = len(skin["joints"]) - 1
        for mesh in doc["meshes"]:
            for prim in mesh["primitives"]:
                joints = accessor_values(doc, blob, prim["attributes"]["JOINTS_0"])
                weights = accessor_values(doc, blob, prim["attributes"]["WEIGHTS_0"])
                for j, w in zip(joints, weights):
                    if any(ji == last and wi > 0 for ji, wi in zip(j, w)):
                        raise SystemExit(f"joint {last} carries vertex weight, cannot drop it")
        node = skin["joints"].pop()
        ibm = doc["accessors"][skin["inverseBindMatrices"]]
        ibm["count"] -= 1
        for anim in doc["animations"]:
            anim["channels"] = [c for c in anim["channels"] if c["target"].get("node") != node]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("src")
    ap.add_argument("dst")
    ap.add_argument("--clips", default="")
    group = ap.add_mutually_exclusive_group()
    group.add_argument("--mesh-only", action="store_true")
    group.add_argument("--clips-only", action="store_true")
    ap.add_argument("--max-joints", type=int, default=256)
    args = ap.parse_args()
    keep = args.clips.split(",") if args.clips else []

    doc, blob = read_glb(args.src)
    if args.mesh_only:
        doc["animations"] = []
    else:
        if not keep:
            raise SystemExit("--clips is required unless --mesh-only")
        names = [a["name"] for a in doc["animations"]]
        missing = [c for c in keep if c not in names]
        if missing:
            raise SystemExit("no such clip: " + ", ".join(missing))
        doc["animations"] = [a for a in doc["animations"] if a["name"] in keep]
    drop_extra_joints(doc, blob, args.max_joints)
    if args.clips_only:
        for key in ("meshes", "materials", "textures", "images", "samplers"):
            doc.pop(key, None)
        for node in doc["nodes"]:
            node.pop("mesh", None)
            node.pop("skin", None)

    used = set()
    for mesh in doc.get("meshes", []):
        for prim in mesh["primitives"]:
            used.update(prim["attributes"].values())
            if "indices" in prim:
                used.add(prim["indices"])
    for skin in doc["skins"]:
        used.add(skin["inverseBindMatrices"])
    for anim in doc["animations"]:
        sampler_used = set()
        for ch in anim["channels"]:
            sampler_used.add(ch["sampler"])
        remap = {}
        samplers = []
        for i, s in enumerate(anim["samplers"]):
            if i in sampler_used:
                remap[i] = len(samplers)
                samplers.append(s)
        for ch in anim["channels"]:
            ch["sampler"] = remap[ch["sampler"]]
        anim["samplers"] = samplers
        for s in samplers:
            used.add(s["input"])
            used.add(s["output"])

    acc_map = {}
    accessors = []
    for i, a in enumerate(doc["accessors"]):
        if i in used:
            acc_map[i] = len(accessors)
            accessors.append(a)

    view_map = {}
    views = []
    new_blob = bytearray()
    for a in accessors:
        if "bufferView" not in a:
            continue
        v = a["bufferView"]
        if v not in view_map:
            old = doc["bufferViews"][v]
            start = old.get("byteOffset", 0)
            new_blob += b"\0" * (-len(new_blob) % 4)
            nv = dict(old)
            nv["byteOffset"] = len(new_blob)
            new_blob += blob[start:start + old["byteLength"]]
            view_map[v] = len(views)
            views.append(nv)
        a["bufferView"] = view_map[v]

    for mesh in doc.get("meshes", []):
        for prim in mesh["primitives"]:
            prim["attributes"] = {k: acc_map[v] for k, v in prim["attributes"].items()}
            if "indices" in prim:
                prim["indices"] = acc_map[prim["indices"]]
    for skin in doc["skins"]:
        skin["inverseBindMatrices"] = acc_map[skin["inverseBindMatrices"]]
    for anim in doc["animations"]:
        for s in anim["samplers"]:
            s["input"] = acc_map[s["input"]]
            s["output"] = acc_map[s["output"]]

    doc["accessors"] = accessors
    doc["bufferViews"] = views
    doc["buffers"] = [{"byteLength": len(new_blob)}]
    if not doc["animations"]:
        del doc["animations"]
    write_glb(args.dst, doc, bytes(new_blob))
    print(f"{args.dst}: {len(doc.get('animations', []))} clips, {len(doc['skins'][0]['joints'])} joints, {len(new_blob)} bytes of data")


if __name__ == "__main__":
    main()
