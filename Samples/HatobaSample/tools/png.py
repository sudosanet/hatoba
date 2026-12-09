# 依存なしの PNG 書き出しと、ドット絵を描く小さな道具
import struct, zlib

def hexrgba(h, a=255):
    h = h.lstrip('#'); return (int(h[0:2],16), int(h[2:4],16), int(h[4:6],16), a)

class Img:
    def __init__(s, w, h): s.w, s.h = w, h; s.p = [(0,0,0,0)] * (w*h)
    def set(s, x, y, c):
        if 0 <= x < s.w and 0 <= y < s.h and c[3]: s.p[y*s.w+x] = c
    def get(s, x, y): return s.p[y*s.w+x]
    def rect(s, x, y, w, h, c):
        for yy in range(y, y+h):
            for xx in range(x, x+w): s.set(xx, yy, c)
    def blit(s, o, dx, dy, scale=1, flip=False):
        for y in range(o.h):
            for x in range(o.w):
                c = o.get(o.w-1-x if flip else x, y)
                if c[3]:
                    s.rect(dx+x*scale, dy+y*scale, scale, scale, c)
    def save(s, path):
        raw = b''.join(b'\0' + b''.join(struct.pack('4B', *s.p[y*s.w+x]) for x in range(s.w)) for y in range(s.h))
        def chunk(t, d): return struct.pack('>I', len(d)) + t + d + struct.pack('>I', zlib.crc32(t+d) & 0xffffffff)
        open(path, 'wb').write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', s.w, s.h, 8, 6, 0, 0, 0))
                               + chunk(b'IDAT', zlib.compress(raw, 9)) + chunk(b'IEND', b''))

def grid(rows, pal):
    """文字の格子 → Img。'.' は透明"""
    g = Img(len(rows[0]), len(rows))
    for y, r in enumerate(rows):
        for x, ch in enumerate(r):
            if ch != '.': g.set(x, y, pal[ch])
    return g
