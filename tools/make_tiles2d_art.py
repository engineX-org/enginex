"""Writes the CC0 atlas of examples/tiles2d: 4 x 2 tiles of 8 x 8 texels with a margin of 1 texel and 2
texels between tiles. Every texel of a tile differs from the others, and the margin and the gaps are magenta,
so a pixel drawn from the wrong rect, or mixed with a neighbour, does not match the texel it should show.

    python3 tools/make_tiles2d_art.py [repository root]

The root defaults to the folder above this file. The PNG is the same bytes on every run.
"""
import zlib, struct, os, sys


def png(path, w, h, px):
    raw = b''.join(b'\x00' + bytes(sum((list(px[y * w + x]) for x in range(w)), [])) for y in range(h))

    def chunk(t, d):
        c = struct.pack('>I', len(d)) + t + d
        return c + struct.pack('>I', zlib.crc32(t + d) & 0xffffffff)

    data = b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', w, h, 8, 6, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b'')
    os.makedirs(os.path.dirname(path), exist_ok=True)
    open(path, 'wb').write(data)


root = sys.argv[1] if len(sys.argv) > 1 else os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')
out = os.path.join(root, 'examples/tiles2d/assets/tiles')

T, MARGIN, GAP, COLS, ROWS = 8, 1, 2, 4, 2
W = 2 * MARGIN + COLS * T + (COLS - 1) * GAP
H = 2 * MARGIN + ROWS * T + (ROWS - 1) * GAP
# grass, wall, water, ledge, spikes, crate, sand, door
base = [(70, 150, 60), (120, 110, 100), (40, 90, 190), (150, 120, 80), (200, 200, 210), (170, 110, 40), (220, 200, 130), (110, 60, 30)]
px = [(255, 0, 255, 255)] * (W * H)
for i, (r, g, b) in enumerate(base):
    x0 = MARGIN + (i % COLS) * (T + GAP)
    y0 = MARGIN + (i // COLS) * (T + GAP)
    for y in range(T):
        for x in range(T):
            px[(y0 + y) * W + x0 + x] = (r + 4 * x, g + 4 * y, b + 2 * ((x + 3 * y) % 8), 255)
png(os.path.join(out, 'tiles.png'), W, H, px)

# The normal map of the atlas, for the lit check of flipped and turned cells: every texel of a tile leans
# towards +x, (0.6, 0, 0.8), and the margin and the gaps are flat.
lean = (round((0.6 * 0.5 + 0.5) * 255), 128, round((0.8 * 0.5 + 0.5) * 255), 255)
npx = [(128, 128, 255, 255)] * (W * H)
for i in range(COLS * ROWS):
    x0 = MARGIN + (i % COLS) * (T + GAP)
    y0 = MARGIN + (i // COLS) * (T + GAP)
    for y in range(T):
        for x in range(T):
            npx[(y0 + y) * W + x0 + x] = lean
png(os.path.join(out, 'tiles_n.png'), W, H, npx)
