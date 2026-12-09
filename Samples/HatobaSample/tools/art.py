# 自作のドット絵: タイルセット (B)、キャラ、ウィンドウ。1 ドット = 3px (48px のタイルに 16 ドット)
import random, math
from png import Img, grid, hexrgba as H

PAL = {k: H(v) for k, v in {
 'k':'#2b2140','g':'#5ac85a','G':'#3a9a4e','D':'#2a7444','l':'#a8ec7a','p':'#f0c896','P':'#d49a6a',
 'w':'#4aa8f0','W':'#2f72c8','c':'#a6ecff','b':'#9a5a32','B':'#6a3a22','r':'#e0505a','R':'#ff8a6a',
 'y':'#ffd45a','f':'#fffaf0','s':'#b8c4d8','S':'#7a86a8','m':'#ffd8b8','n':'#ff9aa8','e':'#f7e6c4','E':'#d8bf96',
 'o':'#ff9a3a','v':'#8a6ad8','V':'#6a4ab8','t':'#4a8ae8','T':'#2f62b8','u':'#f0f0f0','h':'#7a4a2a','x':'#4a2a1a',
 'q':'#ff6fa0','Q':'#d0487a','z':'#ffe9a0','a':'#3a3a5a'}.items()}
X = 3  # 拡大

def up(img):  # 16 ドット → 48px
    o = Img(img.w*X, img.h*X); o.blit(img, 0, 0, X); return o

def grass(seed):
    rnd = random.Random(seed); t = Img(16,16); t.rect(0,0,16,16,PAL['g'])
    for _ in range(5):
        x, y = rnd.randrange(16), rnd.randrange(1,16)
        t.set(x,y,PAL['l']); t.set(x,y-1,PAL['l'])
    for _ in range(4): t.set(rnd.randrange(16), rnd.randrange(16), PAL['G'])
    return t

def flowers(seed):
    rnd = random.Random(seed); t = Img(16,16)
    for _ in range(3):
        x, y, c = rnd.randrange(2,13), rnd.randrange(2,13), rnd.choice('fqy')
        for dx, dy in [(0,-1),(-1,0),(1,0),(0,1)]: t.set(x+dx,y+dy,PAL[c])
        t.set(x,y,PAL['y' if c != 'y' else 'o'])
    return t

def edged(fill, mask, base, inset, line, deco=None):
    """base の上に、まわり (mask: 上右下左に同じ種類があるか) に合わせて fill を置く"""
    t = Img(16,16); t.blit(base, 0, 0)
    n, e, s, w = mask
    x0, y0, x1, y1 = (0 if w else inset), (0 if n else inset), (16 if e else 16-inset), (16 if s else 16-inset)
    for y in range(y0, y1):
        for x in range(x0, x1):
            corner = ((not n and not w and x == x0 and y == y0) or (not n and not e and x == x1-1 and y == y0) or
                      (not s and not w and x == x0 and y == y1-1) or (not s and not e and x == x1-1 and y == y1-1))
            if not corner: t.set(x, y, fill(x, y))
    if line:
        for x in range(x0, x1):
            if not n and x0 < x < x1-1: t.set(x, y0, line)
    return t

def water_px(x, y):
    return PAL['c'] if (x + 4*(y//4)) % 8 in (1,2) and y % 4 == 1 else PAL['w']
def path_px(x, y):
    return PAL['P'] if (x*7 + y*13) % 23 == 0 else PAL['p']

def tree():
    t = Img(16,32)
    t.rect(6,21,4,8,PAL['b']); t.rect(8,21,2,8,PAL['B']); t.rect(5,28,6,1,PAL['B'])
    blobs = [(8,8,7.2),(4,14,4.6),(12,14,4.6),(8,15,5)]
    def inside(x, y, grow=0): return any((x-cx)**2 + (y-cy)**2 < (r+grow)**2 for cx, cy, r in blobs)
    for y in range(0,22):
        for x in range(16):
            if inside(x+.5, y+.5):
                lit = (x-5)**2 + (y-5)**2
                c = 'l' if lit < 6 else 'g' if lit < 40 and y < 14 else 'G'
                if c == 'G' and (x*3 + y*5) % 11 == 0: c = 'g'
                t.set(x, y, PAL[c])
            elif inside(x+.5, y+.5, 1): t.set(x, y, PAL['k'])
    return t

def house():
    t = Img(48,48)
    t.rect(2,22,44,26,PAL['e']); t.rect(2,44,44,4,PAL['E'])
    for y in range(22,44,4): t.rect(2,y,44,1,PAL['E'])
    for y in range(0,22):
        inset = max(0, 10 - y//2) if y < 20 else 0
        t.rect(inset, y, 48-2*inset, 1, PAL['r' if (y//4) % 2 else 'R'])
    t.rect(0,21,48,2,PAL['k'])
    t.rect(19,30,10,18,PAL['B']); t.rect(20,31,8,17,PAL['b']); t.set(26,40,PAL['y'])
    for wx in (6,34):
        t.rect(wx,28,9,9,PAL['k']); t.rect(wx+1,29,7,7,PAL['c']); t.rect(wx+4,29,1,7,PAL['k']); t.rect(wx+1,32,7,1,PAL['k'])
        t.rect(wx,37,9,2,PAL['q'])
    t.rect(36,2,5,8,PAL['S']); t.rect(36,2,5,1,PAL['k'])
    return t

def fence():
    t = Img(16,16); t.rect(0,6,16,2,PAL['b']); t.rect(0,11,16,2,PAL['b'])
    for x in (2,12): t.rect(x,3,2,12,PAL['h']); t.rect(x,3,2,1,PAL['b'])
    return t

def sign():
    return grid(['................','................','..kkkkkkkkkkkk..','..kbbbbbbbbbbk..','..kbhhhhhhhhbk..',
                 '..kbbbbbbbbbbk..','..kbhhhhhhbbbk..','..kbbbbbbbbbbk..','..kkkkkbbkkkkk..','......kbbk......',
                 '......kbbk......','......kbbk......','.....GkbbkG.....','................','................','................'], PAL)

def rock():
    return grid(['................','................','................','................','................','......kkkk......',
                 '....kksssskk....','...kssfssssSk...','..ksfssssssSSk..','..ksssssssSSSk..','..kSsssssSSSSk..',
                 '...kkSSSSSSkk...','....GkkkkkkG....','................','................','................'], PAL)

def bush():
    return grid(['................','................','................','................','.....kkkkkk.....','...kkgglgggkk...',
                 '..kgglllggggGk..','..kglggggggGGk..','.kggggqgggGGGGk.','.kgggggggGGqGGk.','.kgggggGGGGGGGk.',
                 '..kGGGGGGGGGGk..','...kkkkkkkkkk...','................','................','................'], PAL)

# キャラ (16x16)。頭と体を向きごとに組む
HEAD = {
 'down': ['....kkkkkkkk....','...khhhhhhhhk...','..khhhhhhhhhhk..','..khhhhhhhhhhk..','..khmmhhhhmmhk..',
          '..kmmmmmmmmmmk..','..kmmkmmmmkmmk..','..kmnkmmmmknmk..','...kmmmmmmmmk...'],
 'up':   ['....kkkkkkkk....','...khhhhhhhhk...','..khhhhhhhhhhk..','..khhhhhhhhhhk..','..khhhhhhhhhhk..',
          '..khhhhhhhhhhk..','..khhhhhhhhhhk..','..kmhhhhhhhhmk..','...kmmmmmmmmk...'],
 'right':['....kkkkkkkk....','...khhhhhhhhk...','..khhhhhhhhhhk..','..khhhhhhhhhhk..','..khhhhhhmmhhk..',
          '..khhhmmmmmmmk..','..khhmmmmmkmmk..','..khhmmmmnkmmk..','...kkmmmmmmmk...'],
}
BODY = {
 'down': [['...kkttttttkk...','..kmkttyyttkmk..','..kmkTttttTkmk..','...kkTTTTTTkk...','....kddkkddk....','....kkk..kkk....','................'],
          ['...kkttttttkk...','..kmkttyyttkmk..','..kmkTttttTkmk..','...kkTTTTTTkk...','....kddkkddk....','....kkk..kk.....','.........k......'],
          ['...kkttttttkk...','..kmkttyyttkmk..','..kmkTttttTkmk..','...kkTTTTTTkk...','....kddkkddk....','.....kk..kkk....','......k.........']],
 'up':   [['...kkttttttkk...','..kmktttttTkmk..','..kmkTttttTkmk..','...kkTTTTTTkk...','....kddkkddk....','....kkk..kkk....','................'],
          ['...kkttttttkk...','..kmktttttTkmk..','..kmkTttttTkmk..','...kkTTTTTTkk...','....kddkkddk....','....kkk..kk.....','.........k......'],
          ['...kkttttttkk...','..kmktttttTkmk..','..kmkTttttTkmk..','...kkTTTTTTkk...','....kddkkddk....','.....kk..kkk....','......k.........']],
 'right':[['....kkttttkk....','....ktttttmk....','....kTtttmmk....','....kkTTTTkk....','.....kddddk.....','.....kkkkkk.....','................'],
          ['....kkttttkk....','....ktttttmk....','....kTtttmmk....','....kkTTTTkk....','....kddk.kddk...','....kkk...kkk...','................'],
          ['....kkttttkk....','....ktttttmk....','....kTtttmmk....','....kkTTTTkk....','.....kdkkdk.....','.....kkkkkk.....','................']],
}

def character(colors):
    """3 コマ x 4 向き (下・左・右・上) の 144x192。colors で髪・服・ズボンの色を差し替える"""
    pal = dict(PAL); pal.update({'h': H(colors[0]), 't': H(colors[1]), 'T': H(colors[2]), 'd': H(colors[3])})
    sheet = Img(48*3, 48*4)
    for row, d in enumerate(['down', 'left', 'right', 'up']):
        src = 'right' if d == 'left' else d
        for f in range(3):
            body = BODY[src][[1, 0, 2][f]]
            g = grid(HEAD[src] + body, pal)
            sheet.blit(g, f*48, row*48, X, flip=(d == 'left'))
    return sheet

def window_skin():
    w = Img(192,192)
    for y in range(96):  # 上から下へ少し明るく
        w.rect(0, y, 96, 1, H('#2a1f5e', 255))
    # 枠 (96,0 の 96x96。角 24px)
    f, f2 = H('#fffaf0'), H('#ffd45a')
    for i in range(96):
        for t in (3, 4): w.set(96+i, t, f); w.set(96+i, 95-t, f); w.set(96+t, i, f); w.set(191-t, i, f)
        w.set(96+i, 6, f2); w.set(96+i, 89, f2); w.set(102, i, f2); w.set(185, i, f2)
    # カーソル (96,96 の 48x48)
    for y in range(48):
        for x in range(48):
            edge = x < 3 or y < 3 or x > 44 or y > 44
            w.set(96+x, 96+y, H('#ffd45a', 255 if edge else 70))
    # 次へのしるし (144,96 の 24x24 x 4)
    for i in range(4):
        for y in range(6):
            w.rect(144 + (i % 2)*24 + 6 + y, 96 + (i//2)*24 + 8 + y + (i % 2), 12 - 2*y, 1, H('#ffd45a'))
    # 文字の色 (96,144 から 12x12 を 8x4)
    cols = ['#ffffff','#6ad0ff','#ff8a8a','#7aea7a','#a6c4ff','#d0a6ff','#ffe07a','#a0a0a0',
            '#c0c0c0','#2080cc','#ff3810','#00a010','#3e9ade','#a098ff','#ffcc20','#000000',
            '#84aaff','#ffff40','#ff2020','#202040','#e08040','#f0c040','#4080c0','#40c0f0',
            '#80ff80','#c08080','#8080ff','#ff80ff','#00a040','#00e060','#a060e0','#c080ff']
    for i, c in enumerate(cols): w.rect(96 + (i % 8)*12, 144 + (i//8)*12, 12, 12, H(c))
    return w
