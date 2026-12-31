"""Writes the CC0 images of examples/hud. frame.png is 12 x 12 texels for a nine-slice panel: corners of 4 x 4
texels, each its own colour, edges and a middle of their own colours, so the rendered check can tell which slice
a pixel comes from. quads.png is 2 x 2 texels of four colours. coin.png is an 8 x 8 coin icon.

    python3 tools/make_hud_art.py [repository root]

The root defaults to the folder above this file. The PNGs are the same bytes on every run.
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
out = os.path.join(root, 'examples/hud/assets/art')

corners = [(240, 60, 60), (60, 240, 60), (60, 60, 240), (240, 240, 60)]
edge = (200, 120, 40)
middle = (40, 40, 60)
frame = []
for y in range(12):
    for x in range(12):
        cx, cy = x < 4 or x >= 8, y < 4 or y >= 8
        if cx and cy:
            frame.append(corners[(1 if x >= 8 else 0) + (2 if y >= 8 else 0)] + (255,))
        elif cx or cy:
            frame.append(edge + (255,))
        else:
            frame.append(middle + (255,))
png(os.path.join(out, 'frame.png'), 12, 12, frame)
png(os.path.join(out, 'quads.png'), 2, 2, [(255, 128, 0, 255), (0, 128, 255, 255), (128, 255, 0, 255), (255, 0, 128, 255)])
coin = []
for y in range(8):
    for x in range(8):
        d = (x - 3.5) ** 2 + (y - 3.5) ** 2
        coin.append((250, 200, 60, 255) if d < 9 else ((180, 130, 30, 255) if d < 14 else (0, 0, 0, 0)))
png(os.path.join(out, 'coin.png'), 8, 8, coin)
