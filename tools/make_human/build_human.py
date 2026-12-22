import bpy, bmesh, sys, os, importlib, math

OUT = sys.argv[sys.argv.index("--") + 1]
P = "bl_ext.user_default.mpfb"
HS = importlib.import_module(P + ".services.humanservice").HumanService
FS = importlib.import_module(P + ".services.faceservice").FaceService
TS = importlib.import_module(P + ".services.targetservice").TargetService
LS = importlib.import_module(P + ".services.locationservice").LocationService
DATA = LS.get_user_data()

for o in list(bpy.data.objects):
    bpy.data.objects.remove(o, do_unlink=True)

basemesh = HS.create_human()
TS.bake_targets(basemesh)
rig = HS.add_builtin_rig(basemesh, "default")

def asset(kind, name):
    return os.path.join(DATA, kind, name, name + ".mhclo")

HS.add_mhclo_asset(os.path.join(DATA, "eyes", "low-poly", "low-poly.mhclo"), basemesh, asset_type="Eyes", subdiv_levels=0)
HS.add_mhclo_asset(asset("teeth", "teeth_base"), basemesh, asset_type="Teeth", subdiv_levels=0)
HS.add_mhclo_asset(asset("tongue", "tongue01"), basemesh, asset_type="Tongue", subdiv_levels=0)
HS.add_mhclo_asset(asset("eyebrows", "eyebrow001"), basemesh, asset_type="Eyebrows", subdiv_levels=0)
HS.add_mhclo_asset(asset("eyelashes", "eyelashes01"), basemesh, asset_type="Eyelashes", subdiv_levels=0)
HS.add_mhclo_asset(asset("hair", "short02"), basemesh, asset_type="Hair", subdiv_levels=0)
HS.add_mhclo_asset(asset("clothes", "male_casualsuit01"), basemesh, asset_type="Clothes", subdiv_levels=0)
HS.add_mhclo_asset(asset("clothes", "shoes01"), basemesh, asset_type="Clothes", subdiv_levels=0)
skin = os.path.join(DATA, "skins", "young_caucasian_male", "young_caucasian_male.mhmat")
if os.path.exists(skin):
    HS.set_character_skin(skin, basemesh, skin_type="GAMEENGINE")

FS.load_targets(basemesh, load_microsoft_visemes=False, load_meta_visemes=False, load_arkit_faceunits=True)
FS.interpolate_targets(basemesh)

# Drop what the mask modifiers hide (helpers, skin under clothes), keeping the shape keys.
def apply_masks(ob):
    masks = [m for m in ob.modifiers if m.type == "MASK"]
    if not masks:
        return
    keep = [True] * len(ob.data.vertices)
    for m in masks:
        g = ob.vertex_groups.get(m.vertex_group)
        if g is None:
            continue
        inside = [False] * len(keep)
        for v in ob.data.vertices:
            for e in v.groups:
                if e.group == g.index and e.weight > 0.0:
                    inside[v.index] = True
        for i in range(len(keep)):
            if inside[i] == m.invert_vertex_group:
                keep[i] = False
    bm = bmesh.new()
    bm.from_mesh(ob.data)
    bm.verts.ensure_lookup_table()
    bmesh.ops.delete(bm, geom=[bm.verts[i] for i in range(len(keep)) if not keep[i]], context="VERTS")
    bm.to_mesh(ob.data)
    bm.free()
    for m in masks:
        ob.modifiers.remove(m)

order = [k.name for k in basemesh.data.shape_keys.key_blocks[1:]]

def align_keys(ob):
    # Every mesh with face targets gets all of them, in the base mesh's order: one weight set drives the model.
    kb = ob.data.shape_keys.key_blocks
    basis = [v.co.copy() for v in kb[0].data]
    have = {k.name: [v.co.copy() for v in k.data] for k in kb[1:]}
    for k in list(kb)[::-1]:
        if k != kb[0]:
            ob.shape_key_remove(k)
    for name in order:
        k = ob.shape_key_add(name=name, from_mix=False)
        src = have.get(name, basis)
        for i, v in enumerate(k.data):
            v.co = src[i]
    print("aligned", ob.name, len(have), "->", len(order))

for ob in [o for o in bpy.data.objects if o.type == "MESH"]:
    if ob != basemesh and ob.data.shape_keys:
        if len(ob.data.shape_keys.key_blocks) > 1:
            align_keys(ob)
        else:
            ob.shape_key_clear()
    apply_masks(ob)
    for m in list(ob.modifiers):
        if m.type not in ("ARMATURE",):
            ob.modifiers.remove(m)

# The engine reads 8 influences a vertex (JOINTS_0 and JOINTS_1): keep the 8 largest weights and normalise them.
def limit_influences(ob, limit=8):
    cut = 0
    for v in ob.data.vertices:
        if len(v.groups) <= limit:
            continue
        gs = sorted(((g.group, g.weight) for g in v.groups), key=lambda g: -g[1])
        for index, _ in gs[limit:]:
            ob.vertex_groups[index].remove([v.index])
            cut += 1
        total = sum(w for _, w in gs[:limit])
        for index, w in gs[:limit]:
            ob.vertex_groups[index].add([v.index], w / total, "REPLACE")
    print("limited", ob.name, "influences removed:", cut)

for ob in [o for o in bpy.data.objects if o.type == "MESH"]:
    limit_influences(ob)

# Textures at 1024 to keep the file small.
for img in bpy.data.images:
    if img.size[0] > 1024:
        img.scale(1024, max(1, img.size[1] * 1024 // img.size[0]))

arm = [o for o in bpy.data.objects if o.type == "ARMATURE"][0]
bones = arm.pose.bones
print("bones:", len(bones))

# Two 4 s clips at 30 fps, looping: Idle_Loop (breath, head turn, finger curls, jaw, blinks, smile) and Talk_Loop (syllables
# on the jaw bone and the ARKit mouth, brow and eye targets).
scene = bpy.context.scene
scene.render.fps = 30
F = 120
arm.animation_data_create()

def key(pb, frame, rot):
    pb.rotation_mode = "XYZ"
    pb.rotation_euler = rot
    pb.keyframe_insert("rotation_euler", frame=frame)

def bone_clip(name, pose):
    act = bpy.data.actions.new(name)
    arm.animation_data.action = act
    for f in range(0, F + 1, 10 if name == "Idle_Loop" else 3):
        for pb in bones:
            r = pose(pb.name.lower(), f / F * 2 * math.pi, f / 30.0)
            if r is not None:
                key(pb, f, r)
    track = arm.animation_data.nla_tracks.new(); track.name = name
    track.strips.new(name, 0, act)
    arm.animation_data.action = None

def idle_pose(n, t, sec):
    if n.startswith("finger"):
        return (0, 0, 0.35 * (0.5 - 0.5 * math.cos(2 * t)))
    if n in ("spine03", "spine02"):
        return (0.03 * math.sin(t), 0, 0)
    if n == "head":
        return (0, 0.35 * math.sin(t), 0)
    if n == "jaw":
        return (0.12 * max(0.0, math.sin(3 * t)), 0, 0)
    return None

SYLLABLE = 0.25
VOWELS = ("ah", "oo", "ee", "mm", "ah", "ee", "oo", "ah")
AMPLITUDE = (0.9, 0.6, 0.8, 0.5, 1.0, 0.7, 0.0, 0.85, 0.6, 0.9, 0.5, 0.75, 0.0, 0.8, 0.65, 0.9)

def syllable(sec):
    i = min(int(sec / SYLLABLE), len(AMPLITUDE) - 1)
    phase = sec / SYLLABLE - i
    return VOWELS[i % len(VOWELS)], AMPLITUDE[i] * math.sin(math.pi * phase) ** 1.5

def talk_pose(n, t, sec):
    v, a = syllable(sec)
    if n == "jaw":
        return (0.08 * a * (0.25 if v == "mm" else 1.0), 0, 0)
    if n == "head":
        return (0.05 * math.sin(2 * t), 0.12 * math.sin(t), 0.04 * math.sin(3 * t))
    if n in ("spine03", "spine02"):
        return (0.03 * math.sin(t), 0, 0)
    return None

def talk_weights(sec):
    v, a = syllable(sec)
    w = {
        "jawOpen": a * {"ah": 0.35, "oo": 0.15, "ee": 0.1, "mm": 0.0}[v],
        "mouthFunnel": a * (0.8 if v == "oo" else 0.0),
        "mouthPucker": a * (0.7 if v == "oo" else 0.0),
        "mouthSmileLeft": a * (0.7 if v == "ee" else 0.1),
        "mouthSmileRight": a * (0.7 if v == "ee" else 0.1),
        "mouthClose": a * (0.6 if v == "mm" else 0.0),
        "mouthPressLeft": a * (0.5 if v == "mm" else 0.0),
        "mouthPressRight": a * (0.5 if v == "mm" else 0.0),
        "browInnerUp": 0.6 * a + 0.3 * math.sin(math.pi * min(1.0, sec / 4.0)) ** 2,
        "browDownLeft": 0.5 * max(0.0, math.sin(2 * math.pi * sec / 4.0 - 1.0)) ** 2,
        "browDownRight": 0.3 * max(0.0, math.sin(2 * math.pi * sec / 4.0 - 1.0)) ** 2,
        "browOuterUpLeft": 0.4 * a,
        "browOuterUpRight": 0.4 * a,
        "eyeWideLeft": 0.5 * max(0.0, math.sin(2 * math.pi * sec / 2.0)) ** 4,
        "eyeWideRight": 0.5 * max(0.0, math.sin(2 * math.pi * sec / 2.0)) ** 4,
        "cheekSquintLeft": 0.4 * a * (1.0 if v == "ee" else 0.0),
        "cheekSquintRight": 0.4 * a * (1.0 if v == "ee" else 0.0),
    }
    blink = 1.0 if 2.4 <= sec <= 2.6 else 0.0
    w["eyeBlinkLeft"] = w["eyeBlinkRight"] = blink
    return w

def idle_weights(sec):
    blink = 1.0 if int(round(sec * 30)) % 60 in (28, 30, 32) else 0.0
    smile = 0.5 - 0.5 * math.cos(sec / 4.0 * 2 * math.pi)
    return {"eyeBlinkLeft": blink, "eyeBlinkRight": blink, "mouthSmileLeft": smile, "mouthSmileRight": smile}

def morph_clip(name, weights, step):
    for ob in [o for o in bpy.data.objects if o.type == "MESH" and o.data.shape_keys]:
        kb = ob.data.shape_keys.key_blocks
        ob.data.shape_keys.animation_data_create()
        sa = bpy.data.actions.new(name + "_" + ob.name)
        ob.data.shape_keys.animation_data.action = sa
        for f in range(0, F + 1, step):
            w = weights(f / 30.0)
            for tname in w:
                k = kb.get(tname)
                if k is None:
                    raise RuntimeError("no target " + tname)
                k.value = w[tname]
                k.keyframe_insert("value", frame=f)
        t = ob.data.shape_keys.animation_data.nla_tracks.new(); t.name = name
        t.strips.new(name, 0, sa)
        ob.data.shape_keys.animation_data.action = None
        for k in kb[1:]:
            k.value = 0.0

bone_clip("Idle_Loop", idle_pose)
bone_clip("Talk_Loop", talk_pose)
morph_clip("Idle_Loop", idle_weights, 2)
morph_clip("Talk_Loop", talk_weights, 3)
scene.frame_start, scene.frame_end = 0, F

# Opaque skin, eyes and clothes; alpha-tested hair, brows and lashes.
CLIP = ("short02", "eyebrow001", "eyelashes01")
for mat in bpy.data.materials:
    if not mat.use_nodes:
        continue
    nt = mat.node_tree
    bsdf = next((n for n in nt.nodes if n.type == "BSDF_PRINCIPLED"), None)
    if bsdf is None:
        continue
    # The eye material mixes its texture into Base Color through a MIX_RGB node, which the exporter flattens to white.
    bc = bsdf.inputs["Base Color"]
    if bc.links and bc.links[0].from_node.type == "MIX_RGB":
        tex = next((n for n in nt.nodes if n.type == "TEX_IMAGE" and n.image is not None), None)
        if tex is not None:
            nt.links.new(tex.outputs["Color"], bc)
    a = bsdf.inputs["Alpha"]
    src = a.links[0].from_socket if a.links else None
    for l in list(a.links):
        nt.links.remove(l)
    a.default_value = 1.0
    if src is not None and any(c in mat.name for c in CLIP):
        gt = nt.nodes.new("ShaderNodeMath"); gt.operation = "ROUND"
        nt.links.new(src, gt.inputs[0])
        nt.links.new(gt.outputs[0], a)
    print("material", mat.name, "clip" if a.links else "opaque")

keep = {arm} | {o for o in bpy.data.objects if o.type == "MESH" and o.parent == arm}
for o in list(bpy.data.objects):
    if o not in keep:
        print("dropping", o.name, o.type)
        bpy.data.objects.remove(o, do_unlink=True)

bpy.ops.object.select_all(action="DESELECT")
for o in bpy.data.objects:
    o.select_set(True)
bpy.ops.export_scene.gltf(filepath=OUT, export_format="GLB", use_selection=True,
                          export_morph=True, export_morph_normal=True, export_skins=True,
                          export_animations=True, export_animation_mode="NLA_TRACKS",
                          export_image_format="JPEG", export_jpeg_quality=85, export_apply=False,
                          export_all_influences=True)
print("wrote", OUT, os.path.getsize(OUT))
