"""Writes the CC0 files of examples/skel2d: a jointed 2D character and a plate for the normal checks.

    python3 tools/make_skel2d_art.py [repository root]

hero.png and hero_n.png are the character painted in its rest pose (diffuse and normal map), hero.skel2d
holds its bones and the meshes of its parts, hero.clips2d the idle, walk and wave clips, hero.animgraph the
graph that plays them. plate.png is a flat gray square and plate_l.png and plate_r.png are normal maps of
a plate that faces left and right, for the checks that turn a bone half way round.

The files are the same bytes on every run.
"""
import zlib, struct, math, os, sys


def png(path, w, h, px):
    raw = b''.join(b'\x00' + bytes(sum((list(px[y * w + x]) for x in range(w)), [])) for y in range(h))

    def chunk(t, d):
        c = struct.pack('>I', len(d)) + t + d
        return c + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)

    data = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b'')
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, 'wb').write(data)


def text(path, s):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, 'w').write(s)


def enc(v):
    return int(round((v * 0.5 + 0.5) * 255))


def num(v):
    s = ('%.4f' % v).rstrip('0').rstrip('.')
    return '0' if s in ('-0', '') else s


def pair(a, b):
    return '.{ %s, %s }' % (num(a), num(b))


root = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
assets = os.path.join(root, 'examples/skel2d/assets')

TEX = 128
OX, OY = 64, 70


def uv(x, y):
    return ((x + OX) / TEX, (y + OY) / TEX)


bones = [
    ('hip', '', (0, 0), 0),
    ('spine', 'hip', (0, -2), 38),
    ('head', 'spine', (0, -42), 20),
    ('arm_l_up', 'spine', (-12, -34), 18),
    ('arm_l_lo', 'arm_l_up', (0, 18), 18),
    ('arm_r_up', 'spine', (12, -34), 18),
    ('arm_r_lo', 'arm_r_up', (0, 18), 18),
    ('leg_l_up', 'hip', (-5.5, 0), 20),
    ('leg_l_lo', 'leg_l_up', (0, 20), 26),
    ('leg_r_up', 'hip', (5.5, 0), 20),
    ('leg_r_lo', 'leg_r_up', (0, 20), 26),
]
bi = {b[0]: i for i, b in enumerate(bones)}

JOINT = 0.5


def part(name, x0, x1, rows, cols=3):
    verts, idx = [], []
    for y, ws in rows:
        for c in range(cols):
            x = x0 + (x1 - x0) * c / (cols - 1)
            verts.append((x, y, ws))
    for r in range(len(rows) - 1):
        for c in range(cols - 1):
            a = r * cols + c
            b = a + 1
            d = a + cols
            e = d + 1
            idx += [a, b, d, b, e, d]
    return name, verts, idx


def limb(prefix, cx, y0, y1, y2, up, lo, foot=0.0):
    hw = 4.5
    ym1 = y0 + (y1 - y0) * 0.5
    ym2 = y1 + (y2 - y1) * 0.5
    joint = ((up, JOINT), (lo, JOINT))
    return [
        part(prefix + '_up', cx - hw, cx + hw, [(y0, ((up, 1),)), (ym1, ((up, 1),)), (y1, joint)]),
        part(prefix + '_lo', cx - hw, cx + hw, [(y1, joint), (ym2, ((lo, 1),)), (y2, ((lo, 1),))]),
    ] + ([part(prefix + '_foot', cx - hw, cx + hw + foot, [(40, ((lo, 1),)), (y2, ((lo, 1),))], cols=2)] if foot else [])


parts = []
parts += limb('leg_r', 5.5, 0, 20, 46, 'leg_r_up', 'leg_r_lo', foot=4)
parts += limb('leg_l', -5.5, 0, 20, 46, 'leg_l_up', 'leg_l_lo', foot=4)
parts.append(part('torso', -10, 10, [(-40, (('spine', 1),)), (-20, (('spine', 1),)), (4, (('spine', 0.5), ('hip', 0.5)))]))
parts.append(part('head', -10, 10, [(-62, (('head', 1),)), (-42, (('head', 1),))], cols=2))
parts += limb('arm_r', 12, -36, -18, 0, 'arm_r_up', 'arm_r_lo')
parts += limb('arm_l', -12, -36, -18, 0, 'arm_l_up', 'arm_l_lo')

lines = ['.{', '    .version = 1,', '    .bones = .{']
for name, parent, pos, length in bones:
    f = '        .{ .name = "%s"' % name
    if parent:
        f += ', .parent = "%s"' % parent
    if pos != (0, 0):
        f += ', .pos = %s' % pair(*pos)
    if length:
        f += ', .tip = %s' % pair(0, -length if name in ('spine', 'head') else length)
    lines.append(f + ' },')
lines += ['    },', '    .parts = .{']
for name, verts, idx in parts:
    lines.append('        .{ .name = "%s",' % name)
    lines.append('            .indices = .{ %s },' % ', '.join(str(i) for i in idx))
    lines.append('            .vertices = .{')
    for x, y, ws in verts:
        u, v = uv(x, y)
        bs = ', '.join(str(bi[b]) for b, _ in ws)
        wl = ', '.join(num(w) for _, w in ws)
        lines.append('                .{ .pos = %s, .uv = %s, .bones = .{ %s }, .weights = .{ %s } },' % (pair(x, y), pair(u, v), bs, wl))
    lines += ['            },', '        },']
lines += ['    },', '}', '']
text(os.path.join(assets, 'rig/hero.skel2d'), '\n'.join(lines))



def shade(kind, x, y, cx, cy, hw, hh):
    """The normal of a limb or body (a cylinder across x) or of the head (a sphere)."""
    nx = (x - cx) / hw
    ny = ((y - cy) / hh) if kind == 'sphere' else 0
    d = nx * nx + ny * ny
    nz = math.sqrt(max(0.0, 1 - d))
    l = math.sqrt(nx * nx + ny * ny + nz * nz) or 1
    return nx / l, ny / l, nz / l


SKIN = (233, 190, 150)
SHIRT = (64, 112, 204)
PANTS = (70, 66, 96)
SHOE = (120, 78, 50)
HAIR = (70, 46, 30)

shapes = []  # (x0, x1, y0, y1, kind, colour function)
shapes.append((-10, 10, -40, 4, 'cyl', lambda x, y: SHIRT))
shapes.append((-10, 10, -62, -42, 'sphere', lambda x, y: HAIR if y < -58 else SKIN))
for side, cx in (('l', -12), ('r', 12)):
    shapes.append((cx - 4.5, cx + 4.5, -36, 0, 'cyl', lambda x, y: SKIN if y > -7 else SHIRT))
for side, cx in (('l', -5.5), ('r', 5.5)):
    shapes.append((cx - 4.5, cx + 4.5, 0, 40, 'cyl', lambda x, y: PANTS))
    shapes.append((cx - 4.5, cx + 8.5, 40, 46, 'cyl', lambda x, y: SHOE))

diffuse = [[(0, 0, 0, 0)] * TEX for _ in range(TEX)]
normal = [[(128, 128, 255, 0)] * TEX for _ in range(TEX)]
for py in range(TEX):
    for px in range(TEX):
        x = px + 0.5 - OX
        y = py + 0.5 - OY
        for x0, x1, y0, y1, kind, col in shapes:
            if x0 <= x < x1 and y0 <= y < y1:
                if kind == 'sphere':
                    if ((x - 0) / 10) ** 2 + ((y + 52) / 10) ** 2 >= 1:
                        continue
                    n = shade('sphere', x, y, 0, -52, 10, 10)
                else:
                    n = shade('cyl', x, y, (x0 + x1) / 2, 0, (x1 - x0) / 2, 1)
                r, g, b = col(x, y)
                edge = 1.0
                diffuse[py][px] = (int(r * edge), int(g * edge), int(b * edge), 255)
                normal[py][px] = (enc(n[0]), enc(-n[1]), enc(n[2]), 255)

def bleed(img, passes):
    """Copies the colour of the opaque texels into the transparent ones next to them, so that a filtered edge
    blends towards the art and not towards black."""
    for _ in range(passes):
        out = [row[:] for row in img]
        for y in range(TEX):
            for x in range(TEX):
                if img[y][x][3] != 0:
                    continue
                near = [img[y + dy][x + dx] for dy in (-1, 0, 1) for dx in (-1, 0, 1)
                        if 0 <= y + dy < TEX and 0 <= x + dx < TEX and img[y + dy][x + dx][3] != 0]
                if near:
                    out[y][x] = tuple(sum(c[k] for c in near) // len(near) for k in range(3)) + (0,)
        img = out
    return img


diffuse = bleed(diffuse, 2)
png(os.path.join(assets, 'art/hero.png'), TEX, TEX, [p for row in diffuse for p in row])
png(os.path.join(assets, 'art/hero_n.png'), TEX, TEX, [p for row in normal for p in row])



def rot(bone, keys, interp=None):
    ks = ', '.join('.{ .t = %s, .angle = %s }' % (num(t), num(a)) for t, a in keys)
    return '            .{ .bone = "%s", .rotate = .{ %s } },' % (bone, ks)


def move(bone, keys):
    ks = ', '.join('.{ .t = %s, .v = %s }' % (num(t), pair(*v)) for t, v in keys)
    return '            .{ .bone = "%s", .translate = .{ %s } },' % (bone, ks)


def grow(bone, keys):
    ks = ', '.join('.{ .t = %s, .v = %s }' % (num(t), pair(*v)) for t, v in keys)
    return '            .{ .bone = "%s", .scale = .{ %s } },' % (bone, ks)


def cyc(vals, dur):
    n = len(vals) - 1
    return [(dur * i / n, v) for i, v in enumerate(vals)]


clips = []
walk = 0.8
w = []
w.append(move('hip', cyc([(0, 0), (0, -2), (0, 0), (0, -2), (0, 0)], walk)))
w.append(rot('spine', cyc([0.03, 0, -0.03, 0, 0.03], walk)))
w.append(rot('leg_l_up', cyc([0.5, 0, -0.5, 0, 0.5], walk)))
w.append(rot('leg_r_up', cyc([-0.5, 0, 0.5, 0, -0.5], walk)))
w.append(rot('leg_l_lo', cyc([0.1, 0.7, 0, 0, 0.1], walk)))
w.append(rot('leg_r_lo', cyc([0, 0, 0.1, 0.7, 0], walk)))
w.append(rot('arm_l_up', cyc([-0.5, 0, 0.5, 0, -0.5], walk)))
w.append(rot('arm_r_up', cyc([0.5, 0, -0.5, 0, 0.5], walk)))
w.append(rot('arm_l_lo', cyc([-0.3, -0.3, -0.3, -0.3, -0.3], walk)))
w.append(rot('arm_r_lo', cyc([-0.3, -0.3, -0.3, -0.3, -0.3], walk)))
clips.append(('walk', walk, w))
idle = 2.0
i = []
i.append(grow('spine', cyc([(1, 1), (1, 1.03), (1, 1)], idle)))
i.append(rot('arm_l_up', cyc([0.06, 0, 0.06], idle)))
i.append(rot('arm_r_up', cyc([-0.06, 0, -0.06], idle)))
i.append(rot('head', cyc([0, 0.04, 0], idle)))
clips.append(('idle', idle, i))
wave = 1.0
v = []
v.append(rot('arm_r_up', [(0, 2.6), (1, 2.6)]))
v.append(rot('arm_r_lo', cyc([-0.6, 0.4, -0.6], wave)))
clips.append(('wave', wave, v))

lines = ['.{', '    .version = 1,', '    .clips = .{']
for name, dur, tracks in clips:
    lines.append('        .{ .name = "%s", .duration = %s, .tracks = .{' % (name, num(dur)))
    lines += tracks
    lines.append('        } },')
lines += ['    },', '}', '']
text(os.path.join(assets, 'rig/hero.clips2d'), '\n'.join(lines))

text(os.path.join(assets, 'rig/hero.animgraph'), '''.{
    .version = 1,
    .params = .{
        .{ .name = "speed" },
        .{ .name = "wave" },
    },
    .masks = .{
        .{ .name = "right_arm", .joints = .{"arm_r_up"} },
    },
    .nodes = .{
        .{ .id = 1, .pos = .{ 0, 0 }, .kind = .{ .clip = .{ .clip = "idle" } } },
        .{ .id = 2, .pos = .{ 0, 80 }, .kind = .{ .clip = .{ .clip = "walk" } } },
        .{ .id = 3, .pos = .{ 160, 0 }, .kind = .{ .state = .{ .name = "idle", .motion = 1 } } },
        .{ .id = 4, .pos = .{ 160, 80 }, .kind = .{ .state = .{ .name = "walk", .motion = 2 } } },
        .{ .id = 5, .pos = .{ 320, 40 }, .kind = .{ .machine = .{ .entry = 3, .states = .{ 3, 4 }, .transitions = .{
            .{ .from = 3, .to = 4, .duration = 0.25, .conditions = .{.{ .param = "speed", .op = .gt, .value = 0.1 }} },
            .{ .from = 4, .to = 3, .duration = 0.25, .conditions = .{.{ .param = "speed", .op = .le, .value = 0.1 }} },
        } } } },
        .{ .id = 6, .pos = .{ 480, 40 }, .kind = .{ .layer = .{ .input = 5 } } },
        .{ .id = 7, .pos = .{ 0, 200 }, .kind = .{ .clip = .{ .clip = "wave" } } },
        .{ .id = 8, .pos = .{ 480, 200 }, .kind = .{ .layer = .{ .input = 7, .weight_param = "wave", .mask = "right_arm" } } },
        .{ .id = 9, .pos = .{ 640, 120 }, .kind = .{ .output = .{ .layers = .{ 6, 8 } } } },
    },
    .output = 9,
}
''')


P = 64
sq = [(153, 153, 153, 255)] * (P * P)
png(os.path.join(assets, 'art/plate.png'), P, P, sq)
png(os.path.join(assets, 'art/plate_l.png'), P, P, [(enc(-0.6), 128, enc(0.8), 255)] * (P * P))
png(os.path.join(assets, 'art/plate_r.png'), P, P, [(enc(0.6), 128, enc(0.8), 255)] * (P * P))

text(os.path.join(assets, 'rig/plate.skel2d'), '''.{
    .version = 1,
    .bones = .{
        .{ .name = "plate", .tip = .{ 64, 0 } },
    },
    .parts = .{
        .{ .name = "plate",
            .indices = .{ 0, 1, 2, 1, 3, 2 },
            .vertices = .{
                .{ .pos = .{ -64, -64 }, .uv = .{ 0, 0 }, .bones = .{ 0 }, .weights = .{ 1 } },
                .{ .pos = .{ 64, -64 }, .uv = .{ 1, 0 }, .bones = .{ 0 }, .weights = .{ 1 } },
                .{ .pos = .{ -64, 64 }, .uv = .{ 0, 1 }, .bones = .{ 0 }, .weights = .{ 1 } },
                .{ .pos = .{ 64, 64 }, .uv = .{ 1, 1 }, .bones = .{ 0 }, .weights = .{ 1 } },
            },
        },
    },
}
''')
text(os.path.join(assets, 'rig/plate.clips2d'), '''.{
    .version = 1,
    .clips = .{
        .{ .name = "still", .duration = 1, .tracks = .{.{ .bone = "plate", .rotate = .{ .{ .t = 0, .angle = 0 }, .{ .t = 1, .angle = 0 } } }} },
        .{ .name = "half_turn", .duration = 1, .tracks = .{.{ .bone = "plate", .rotate = .{ .{ .t = 0, .angle = 3.1415927 }, .{ .t = 1, .angle = 3.1415927 } } }} },
    },
}
''')
