#!/usr/bin/env python3
"""Writes the models of the clip library tests (src/testdata/models/lib_*.glb). Python standard library only; the
files are the same on every run. The art is CC0.

One skeleton, Hip -> Spine -> Head under a non-joint Armature node, in several files:

  lib_mesh.glb           a four-ring column skinned to [Hip, Spine, Head]; its own clip is Sway (Spine, 0.2 rad)
  lib_mesh_b.glb         another column (wider, other colour) with the same rig and no clips
  lib_inline.glb         lib_mesh.glb with the clips of the library baked into the file: the reference
  lib_clips.glb          the library: nodes in the other order, a skin whose joints run [Head, Spine, Hip], the clips
                         Walk-loop, Wave (cubic spline, scale) and Sway (0.5 rad, the name the mesh file has too)
  lib_clips_prop.glb     the library plus a joint Prop under Head that Hold animates
  lib_clips_renamed.glb  the library with Spine renamed Spine.001
  lib_other_rig.glb      the library for another rig: Hip, Spine and Head renamed Pelvis, Chest and Skull

and the morph ribbon of tools/make_morph.py (morph_skinned.glb, one target, the clip Curl has a weights channel):

  lib_morph_mesh.glb         the ribbon without clips, its target unnamed
  lib_morph_mesh_named.glb   the ribbon without clips, its target named widen
  lib_morph_mesh_other.glb   the ribbon without clips, its target named other
  lib_morph_clips_named.glb  the ribbon with its clips, the target named widen

usage: make_clip_library.py [OUT_DIR] [MORPH_SKINNED_GLB]
"""
import json
import math
import os
import struct
import sys

CHAIN = [("Hip", None, [0.0, 0.0, 0.0]), ("Spine", "Hip", [0.0, 1.0, 0.0]), ("Head", "Spine", [0.0, 1.0, 0.0])]
MESH_ORDER = ["Hip", "Spine", "Head"]


def quat(axis, angle):
    s = math.sin(angle / 2)
    return [axis[0] * s, axis[1] * s, axis[2] * s, math.cos(angle / 2)]


class Blob:
    def __init__(self):
        self.data = bytearray()
        self.views = []
        self.accs = []

    def add(self, raw, ctype, count, typ, target=None, mm=None, norm=False):
        while len(self.data) % 4:
            self.data.append(0)
        view = {"buffer": 0, "byteOffset": len(self.data), "byteLength": len(raw)}
        if target:
            view["target"] = target
        self.views.append(view)
        self.data.extend(raw)
        acc = {"bufferView": len(self.views) - 1, "componentType": ctype, "count": count, "type": typ}
        if mm:
            acc["min"], acc["max"] = mm
        if norm:
            acc["normalized"] = True
        self.accs.append(acc)
        return len(self.accs) - 1

    def floats(self, values, count, typ, **kw):
        return self.add(struct.pack("<%df" % len(values), *values), 5126, count, typ, **kw)


def write_glb(path, doc, blob):
    js = json.dumps(doc, separators=(",", ":")).encode()
    js += b" " * (-len(js) % 4)
    bl = bytes(blob) + b"\0" * (-len(blob) % 4)
    out = struct.pack("<III", 0x46546C67, 2, 12 + 8 + len(js) + 8 + len(bl))
    out += struct.pack("<II", len(js), 0x4E4F534A) + js + struct.pack("<II", len(bl), 0x004E4942) + bl
    with open(path, "wb") as f:
        f.write(out)


def flat(rows):
    return [v for r in rows for v in r]


def clips_data(sway_angle):
    """name -> list of (joint, path, interp, times, values)."""
    walk = [
        ("Hip", "translation", "LINEAR", [0, 0.5, 1.0], flat([[0, 0, 0], [0.1, 0.2, 0], [0, 0, 0]])),
        ("Hip", "rotation", "LINEAR", [0, 0.5, 1.0], flat([quat([0, 1, 0], a) for a in (0.0, 0.6, 0.0)])),
        ("Spine", "rotation", "LINEAR", [0, 0.25, 0.75, 1.0], flat([quat([0, 0, 1], a) for a in (0.0, 0.3, -0.3, 0.0)])),
        ("Head", "rotation", "STEP", [0, 0.5, 1.0], flat([quat([1, 0, 0], a) for a in (0.0, 0.2, 0.0)])),
    ]
    wave_t = [0, 0.4, 0.8]
    wave_rot = [quat([0, 0, 1], a) for a in (0.0, 0.9, 0.0)]
    cubic = []
    for q in wave_rot:
        cubic += [0, 0, 0, 0] + q + [0, 0, 0, 0]
    wave = [
        ("Head", "rotation", "CUBICSPLINE", wave_t, cubic),
        ("Spine", "scale", "LINEAR", wave_t, flat([[1, 1, 1], [1.2, 1, 1.2], [1, 1, 1]])),
    ]
    sway = [("Spine", "rotation", "LINEAR", [0, 0.5, 1.0], flat([quat([0, 0, 1], a) for a in (0.0, sway_angle, 0.0)]))]
    return {"Walk-loop": walk, "Wave": wave, "Sway": sway}


def column(blob, width, joint_order):
    """Four rings of four vertices, weighted to the joints by name; joint indices follow `joint_order`."""
    weights_by_ring = [[("Hip", 1.0)], [("Hip", 0.5), ("Spine", 0.5)], [("Spine", 0.5), ("Head", 0.5)], [("Head", 1.0)]]
    corners = [(-width, -width), (width, -width), (width, width), (-width, width)]
    pos, nor, jts, wts, idx = [], [], [], [], []
    for ri, ring in enumerate(weights_by_ring):
        j = [0, 0, 0, 0]
        w = [0, 0, 0, 0]
        for k, (name, wt) in enumerate(ring):
            j[k] = joint_order.index(name)
            w[k] = int(round(wt * 255))
        w[0] += 255 - sum(w)
        for x, z in corners:
            pos.append((x, float(ri), z))
            nor.append((x / width * 0.7071, 0.0, z / width * 0.7071))
            jts.append(j)
            wts.append(w)
    for ri in range(3):
        for ci in range(4):
            a = ri * 4 + ci
            b = ri * 4 + (ci + 1) % 4
            idx += [a, b, a + 4, b, b + 4, a + 4]
    a_pos = blob.floats(flat(pos), len(pos), "VEC3", target=34962, mm=([-width, 0, -width], [width, 3, width]))
    a_nor = blob.floats(flat(nor), len(nor), "VEC3", target=34962)
    a_jts = blob.add(bytes(flat(jts)), 5121, len(jts), "VEC4", 34962)
    a_wts = blob.add(bytes(flat(wts)), 5121, len(wts), "VEC4", 34962, norm=True)
    a_idx = blob.add(struct.pack("<%dH" % len(idx), *idx), 5123, len(idx), "SCALAR", 34963)
    return {"attributes": {"POSITION": a_pos, "NORMAL": a_nor, "JOINTS_0": a_jts, "WEIGHTS_0": a_wts}, "indices": a_idx, "material": 0}


def make(path, node_names, joint_order, clips, mesh=None, extra=None, rename=None):
    """node_names: the order of the nodes in the file (Armature included). joint_order: the skin's joints.
    mesh: (width, color) or None. extra: [(name, parent)] more nodes (animated props)."""
    blob = Blob()
    chain = {n: (p, t) for n, p, t in CHAIN}
    chain["Armature"] = (None, [0.0, 0.0, 0.0])
    for n, p in extra or []:
        chain[n] = (p, [0.0, 0.5, 0.0])
    names = list(node_names) + [n for n, _ in (extra or [])]
    index = {n: i for i, n in enumerate(names)}
    nodes = []
    for n in names:
        parent, t = chain[n]
        node = {"name": n}
        if t != [0.0, 0.0, 0.0] or n == "Armature":
            node["translation"] = t
        kids = [index[k] for k, (p, _) in chain.items() if k in index and (p == n or (n == "Armature" and p is None and k == "Hip"))]
        if kids:
            node["children"] = kids
        nodes.append(node)
    joints = [index[n] for n in joint_order] + [index[n] for n, _ in (extra or [])]
    skin = {"joints": joints, "skeleton": index["Armature"]}
    doc = {"asset": {"version": "2.0", "generator": "tools/make_clip_library.py"}, "scene": 0, "nodes": nodes, "skins": [skin]}
    roots = [index["Armature"]]
    if mesh:
        width, color = mesh
        prim = column(blob, width, joint_order)
        ibm = []
        for n in joint_order:
            y = {"Hip": 0.0, "Spine": 1.0, "Head": 2.0}[n]
            ibm += [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, -y, 0, 1]
        skin["inverseBindMatrices"] = blob.floats(ibm, len(joint_order), "MAT4")
        doc["meshes"] = [{"name": "Column", "primitives": [prim]}]
        doc["materials"] = [{"name": "Paint", "pbrMetallicRoughness": {"baseColorFactor": color, "metallicFactor": 0.0, "roughnessFactor": 0.8}}]
        nodes.append({"name": "Column", "mesh": 0, "skin": 0})
        roots.append(len(nodes) - 1)
    doc["scenes"] = [{"nodes": roots}]
    for node in nodes:
        node["name"] = (rename or {}).get(node["name"], node["name"])
    anims = []
    for name, chans in clips.items():
        samplers, channels = [], []
        for joint, p, interp, times, values in chans:
            t = blob.floats(times, len(times), "SCALAR", mm=([times[0]], [times[-1]]))
            comps = {"translation": 3, "rotation": 4, "scale": 3}[p]
            per = 3 if interp == "CUBICSPLINE" else 1
            o = blob.floats(values, len(values) // comps, "VEC4" if comps == 4 else "VEC3")
            assert len(values) == len(times) * comps * per, (name, joint, p)
            samplers.append({"input": t, "output": o, "interpolation": interp})
            channels.append({"sampler": len(samplers) - 1, "target": {"node": index[joint], "path": p}})
        anims.append({"name": name, "samplers": samplers, "channels": channels})
    if anims:
        doc["animations"] = anims
    doc["bufferViews"] = blob.views
    doc["accessors"] = blob.accs
    doc["buffers"] = [{"byteLength": len(blob.data)}]
    write_glb(path, doc, blob.data)


def read_glb(path):
    data = open(path, "rb").read()
    n, _ = struct.unpack("<II", data[12:20])
    doc = json.loads(data[20:20 + n])
    m = 20 + n
    bn = struct.unpack("<I", data[m:m + 4])[0]
    return doc, data[m + 8:m + 8 + bn]


def morph_variants(src, out_dir):
    doc, blob = read_glb(src)
    for name, strip, target in [("lib_morph_mesh", True, None), ("lib_morph_mesh_named", True, "widen"),
                                ("lib_morph_mesh_other", True, "other"), ("lib_morph_clips_named", False, "widen")]:
        d = json.loads(json.dumps(doc))
        if strip:
            d["animations"] = []
            d.pop("animations")
        if target:
            d["meshes"][0]["extras"] = {"targetNames": [target]}
        write_glb(os.path.join(out_dir, name + ".glb"), d, blob)


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "src/testdata/models"
    morph = sys.argv[2] if len(sys.argv) > 2 else os.path.join(out, "morph_skinned.glb")
    mesh_nodes = ["Armature", "Hip", "Spine", "Head"]
    lib_nodes = ["Head", "Spine", "Hip", "Armature"]
    lib_clips = clips_data(0.5)
    make(os.path.join(out, "lib_mesh.glb"), mesh_nodes, MESH_ORDER, {"Sway": clips_data(0.2)["Sway"]}, mesh=(0.4, [0.8, 0.5, 0.3, 1.0]))
    make(os.path.join(out, "lib_mesh_b.glb"), mesh_nodes, MESH_ORDER, {}, mesh=(0.7, [0.2, 0.5, 0.8, 1.0]))
    inline = {"Sway": clips_data(0.2)["Sway"], "Walk-loop": lib_clips["Walk-loop"], "Wave": lib_clips["Wave"]}
    make(os.path.join(out, "lib_inline.glb"), mesh_nodes, MESH_ORDER, inline, mesh=(0.4, [0.8, 0.5, 0.3, 1.0]))
    make(os.path.join(out, "lib_clips.glb"), lib_nodes, list(reversed(MESH_ORDER)), lib_clips)
    prop = dict(lib_clips)
    prop["Hold"] = [("Prop", "rotation", "LINEAR", [0, 1.0], flat([quat([0, 0, 1], 0.0), quat([0, 0, 1], 1.0)]))]
    make(os.path.join(out, "lib_clips_prop.glb"), lib_nodes, list(reversed(MESH_ORDER)), prop, extra=[("Prop", "Head")])
    make(os.path.join(out, "lib_clips_renamed.glb"), lib_nodes, list(reversed(MESH_ORDER)), lib_clips, rename={"Spine": "Spine.001"})
    make(os.path.join(out, "lib_other_rig.glb"), lib_nodes, list(reversed(MESH_ORDER)), lib_clips,
         rename={"Hip": "Pelvis", "Spine": "Chest", "Head": "Skull"})
    if os.path.exists(morph):
        morph_variants(morph, out)


if __name__ == "__main__":
    main()
