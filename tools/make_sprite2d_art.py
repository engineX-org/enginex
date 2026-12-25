"""Writes the CC0 art of examples/sprite2d and of the 2D template of `enginex init`.

sheet_s.png is a specular map of sheet.png whose colour differs in every texel, and dome_s.png a white one
of the dome. walk.png and walk_n.png are the sprite animator's sheet: 4 x 2 frames of 16 x 16 texels with no gap
between them. A frame's red channel is in a band of its column and its green channel in a band of its
row, so the colour of any texel names its frame and a pixel that mixes in a neighbour leaves the band.
Every texel of a frame is different, so a flipped frame has one right answer.

    python3 tools/make_sprite2d_art.py [repository root]

The root defaults to the folder above this file. The PNGs are the same bytes on every run.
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


def enc(v):
    return int(round((v * 0.5 + 0.5) * 255))


def normal_px(nx, ny, nz):
    l = math.sqrt(nx * nx + ny * ny + nz * nz)
    return (enc(nx / l), enc(ny / l), enc(nz / l), 255)


root = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
ex = os.path.join(root, 'examples/sprite2d/assets/art')
tpl = os.path.join(root, 'tools/enginex/templates/2d/assets/art')

W = 8
sheet, sheet_n = [], []
for y in range(W):
    for x in range(W):
        reg = (x // 4) + 2 * (y // 4)
        lo, hi = (20, 110) if reg == 0 else (150, 250)
        i = (x % 4) + 4 * (y % 4)
        r = lo + (hi - lo) * ((i * 5) % 16) // 15
        g = lo + (hi - lo) * ((i * 7 + 3) % 16) // 15
        b = lo + (hi - lo) * ((i * 11 + 5) % 16) // 15
        sheet.append((r, g, b, 255))
        ang = (x + 8 * y) * 2.399963
        tilt = 0.25 + 0.5 * (((x * 3 + y * 5) % 8) / 7.0)
        sheet_n.append(normal_px(math.cos(ang) * tilt, math.sin(ang) * tilt, math.sqrt(1 - tilt * tilt)))
png(os.path.join(ex, 'sheet.png'), W, W, sheet)
png(os.path.join(ex, 'sheet_n.png'), W, W, sheet_n)
sheet_s = [(64 + 40 * ((x * 3 + y) % 5), 64 + 40 * ((x + 2 * y) % 5), 64 + 40 * ((x * 2 + y * 3) % 5), 255) for y in range(W) for x in range(W)]
png(os.path.join(ex, 'sheet_s.png'), W, W, sheet_s)

N = 64
dome, dome_n = [], []
for y in range(N):
    for x in range(N):
        dx = (x + 0.5) / N * 2 - 1
        dy = (y + 0.5) / N * 2 - 1
        r2 = dx * dx + dy * dy
        if r2 < 1:
            dome.append((153, 153, 153, 255))
            dome_n.append(normal_px(dx, -dy, math.sqrt(1 - r2)))
        else:
            dome.append((153, 153, 153, 0))
            dome_n.append((128, 128, 255, 0))
png(os.path.join(ex, 'dome.png'), N, N, dome)
png(os.path.join(ex, 'dome_n.png'), N, N, dome_n)
png(os.path.join(ex, 'dome_s.png'), N, N, [(255, 255, 255, a[3]) for a in dome])

png(os.path.join(ex, 'floor.png'), 4, 4, [(128, 128, 128, 255)] * 16)

C = 32
crate, crate_n = [], []
for y in range(C):
    for x in range(C):
        edge = min(x, y, C - 1 - x, C - 1 - y)
        plank = y // 8
        groove = (y % 8 == 0 and 0 < y < C)
        base = [(184, 134, 78), (172, 122, 70), (190, 142, 86), (166, 118, 66)][plank]
        grain = ((x * 7 + plank * 13) % 11) - 5
        col = tuple(max(0, min(255, c + grain)) for c in base)
        if edge < 2:
            col = tuple(int(c * 0.62) for c in base)
        if groove:
            col = tuple(int(c * 0.55) for c in base)
        crate.append(col + (255,))
        nx = ny = 0.0
        if edge < 3:
            s = (3 - edge) / 3.0 * 0.9
            if x == edge:
                nx = -s
            if y == edge:
                ny = s
            if C - 1 - x == edge:
                nx = s
            if C - 1 - y == edge:
                ny = -s
        if groove:
            ny = 0.7
        elif y % 8 == 7 and y < C - 1:
            ny = -0.7
        crate_n.append(normal_px(nx, ny, 1.0))
png(os.path.join(tpl, 'crate.png'), C, C, crate)
png(os.path.join(tpl, 'crate_n.png'), C, C, crate_n)

FW = 16
COLS, ROWS = 4, 2
walk, walk_n = [], []
for y in range(ROWS * FW):
    for x in range(COLS * FW):
        col, row = x // FW, y // FW
        k = col + COLS * row
        u, v = x % FW, y % FW
        r = 20 + 60 * col + 2 * u
        g = (20 if row == 0 else 150) + 5 * v
        b = 30 + (u * 13 + v * 29 + k * 37) % 200
        walk.append((r, g, b, 255))
        ang = (u + 16 * v + 7 * k) * 2.399963
        tilt = 0.25 + 0.5 * (((u * 3 + v * 5 + k) % 8) / 7.0)
        walk_n.append(normal_px(math.cos(ang) * tilt, math.sin(ang) * tilt, math.sqrt(1 - tilt * tilt)))
png(os.path.join(ex, 'walk.png'), COLS * FW, ROWS * FW, walk)
png(os.path.join(ex, 'walk_n.png'), COLS * FW, ROWS * FW, walk_n)
