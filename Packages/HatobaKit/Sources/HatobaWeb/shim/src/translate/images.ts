// 画像の文字を表示の前に Swift で読んで訳し、元の文字を消して訳文を描く (試験的。bridge.md §8)。
import { adoptSheet, boot, g, hostURL, toPNG } from '../bridge.ts';
import { wrap } from './rpgmaker.ts';

const TIMEOUT = 5000;

type Line = { x: number; y: number; w: number; h: number; text: string; background: string; color: string;
  size: number; bold: boolean; centered: boolean; room: number };
type Block = { lines: Line[]; text: string };

/** 画像の文字を読んで訳す。読めないときは空。 */
async function read(image: CanvasImageSource & { width: number; height: number }): Promise<Block[]> {
  try {
    const png = await toPNG(image);
    if (!png) return [];
    // Blob のまま送ると Swift に本文が届かないので ArrayBuffer にする
    const r = await fetch(hostURL('/__translate/image'), { method: 'POST', body: await png.arrayBuffer() });
    const o = r.ok ? await r.json() : {};
    return Array.isArray(o.blocks) ? o.blocks : [];
  } catch (e) {
    console.warn('[hatoba] translate image: ' + e);
    return [];
  }
}

function rgba(css: string): number[] {
  return (css.match(/[\d.]+/g) ?? []).map(Number);
}

/** 枠のすぐ外の色を距離で混ぜて塗る。ponytail: 模様の上は跡が見える、目立つなら周りの模様で埋める */
function erase(ctx: CanvasRenderingContext2D, l: Line): void {
  const p = Math.max(2, Math.round(l.size * 0.08)), W = ctx.canvas.width, H = ctx.canvas.height;
  const x = Math.max(0, l.x - p), y = Math.max(0, l.y - p);
  const w = Math.min(W, l.x + l.w + p) - x, h = Math.min(H, l.y + l.h + p) - y;
  if (w <= 0 || h <= 0) return;
  const [r, g, b, a] = rgba(l.background), bg = [r, g, b, Math.round(a * 255)];
  // 枠と、そのまわり 1 画素 (画像の端では無い)
  const X = Math.max(0, x - 1), Y = Math.max(0, y - 1), RW = Math.min(W, x + w + 1) - X, RH = Math.min(H, y + h + 1) - Y;
  const img = ctx.getImageData(X, Y, RW, RH), d = img.data;
  const at = (i: number, j: number): number[] | null => {   // 枠の座標 (-1 と w・h は外の輪)
    const u = i + x - X, v = j + y - Y;
    if (u < 0 || v < 0 || u >= RW || v >= RH) return null;
    const k = (v * RW + u) * 4, q = [d[k], d[k + 1], d[k + 2], d[k + 3]];
    const far = Math.abs(q[0] - bg[0]) + Math.abs(q[1] - bg[1]) + Math.abs(q[2] - bg[2]) + Math.abs(q[3] - bg[3]) > 150;
    return far || (q[3] === 0 && bg[3] > 0) ? null : q;
  };
  // 外の輪の色を辺に沿って 5 画素でならす (ざらついた背景で筋にならないよう)
  const edge = (n: number, f: (k: number) => number[] | null) => {
    const raw = Array.from({ length: n }, (_, k) => f(k));
    return raw.map((_, k) => {
      const near = raw.slice(Math.max(0, k - 2), k + 3).filter((q): q is number[] => !!q);
      return raw[k] && near.length ? [0, 1, 2, 3].map(c => near.reduce((s, q) => s + q[c], 0) / near.length) : null;
    });
  };
  const top = edge(w, i => at(i, -1)), bottom = edge(w, i => at(i, h)), left = edge(h, j => at(-1, j)), right = edge(h, j => at(w, j));
  for (let j = 0; j < h; j++) {
    for (let i = 0; i < w; i++) {
      const c = [0, 0, 0, 0];
      let sum = 0;
      for (const [q, dist] of [[top[i], j + 1], [bottom[i], h - j], [left[j], i + 1], [right[j], w - i]] as [number[] | null, number][]) {
        if (!q) continue;
        for (let k = 0; k < 4; k++) c[k] += q[k] / dist;
        sum += 1 / dist;
      }
      const fill = sum ? c.map(v => Math.round(v / sum)) : bg, k = ((j + y - Y) * RW + i + x - X) * 4;
      d[k] = fill[0]; d[k + 1] = fill[1]; d[k + 2] = fill[2]; d[k + 3] = Math.min(d[k + 3], fill[3]);
    }
  }
  ctx.putImageData(img, X, Y);
}

/** 元の文字を消して、訳文を元の大きさ・太さ・揃え方で、段落の幅で折り返して描く。 */
export function paint(ctx: CanvasRenderingContext2D, blocks: Block[], face: string): void {
  ctx.save();
  ctx.textBaseline = 'middle';
  // 先に全部消す (1 段落ずつ消して描くと、次の段落を消すときに描いた訳文の端まで消える)
  for (const b of blocks) for (const l of b.lines) erase(ctx, l);
  for (const b of blocks) {
    const first = b.lines[0], n = b.lines.length;
    // 背景のある文字は、元が透明なところに描かない (ボタンの形とクリックの当たりを変えない)
    ctx.globalCompositeOperation = rgba(first.background)[3] > 0 ? 'source-atop' : 'source-over';
    const left = Math.min(...b.lines.map(l => l.x));
    const width = first.centered ? first.w + first.room * 2 : Math.min(...b.lines.map(l => l.x + l.w + l.room)) - left;
    const pitch = n > 1 ? (b.lines[n - 1].y - first.y) / (n - 1) : 0;
    // 元の行の数に収まるまで小さくする (6 割まで)
    let rows: string[] = [], size = first.size;
    for (; size >= Math.max(8, first.size * 0.6); size--) {
      ctx.font = `${first.bold ? 'bold ' : ''}${size}px ${face}`;
      rows = wrap(b.text, width, t => ctx.measureText(t).width).filter(r => r);
      if (rows.length <= n) break;
    }
    // 元の行の数を超えない (1 行のものは折り返さない)。長めに折り返して、描くときに横に縮める
    if (n === 1) rows = [b.text];
    for (let k = 1.1; rows.length > n; k += 0.1) rows = wrap(b.text, width * k, t => ctx.measureText(t).width).filter(r => r);
    ctx.fillStyle = first.color;
    ctx.textAlign = first.centered ? 'center' : 'left';
    const step = pitch || size * 1.3, x = first.centered ? first.x + first.w / 2 : left;
    rows.forEach((r, i) => ctx.fillText(r, x, first.y + first.h / 2 + i * step, width));
  }
  ctx.restore();
}

// MARK: - RPGツクール MV/MZ

function rebind(node: any, bitmap: any): void {
  if (!node) return;
  if (node._bitmap === bitmap) node._refresh?.();
  for (const c of node.children ?? []) rebind(c, bitmap);
}

/** ponytail: タイトルの画像は小さいもの (ボタン) だけ訳す。大きさで外れるゲームが出たら判定を足す */
function target(url: string, height: number): boolean {
  if (/(^|\/)img\/pictures\//.test(url)) return true;
  return /(^|\/)img\/titles[12]\//.test(url) && height <= (g('Graphics')?.height ?? 624) / 4;
}

/** ピクチャとタイトルのボタンの画像を読み込んだら、表示の前に訳して描き直す。 */
export function translatePictureImages(): void {
  const B = g('Bitmap')?.prototype;
  const orig = B?._onLoad;
  if (!boot.translate?.images || typeof orig !== 'function') return;
  B._onLoad = function (this: any, ...args: unknown[]) {
    // MV の先読み (requestImage) は読んだらすぐ捨てる (purged)。表示するときに読み直すので、そのときに訳す
    const purges = ['requesting', 'decrypting'].includes(this._loadingState) && !this._decodeAfterRequest;
    if (purges || this._hatobaImage || !this._image || !target(String(this._url ?? ''), this._image.height)) return orig.apply(this, args);
    this._hatobaImage = true;
    // 表示は訳を描いてから (待つ間は読み込み中のまま)。モデルの読み込みなどで遅いときは原文で出し、届いたら描き直す
    let shown = false;
    const show = () => { if (!shown) { shown = true; orig.apply(this, args); } };
    const timer = setTimeout(show, TIMEOUT);
    void read(this._image).then(blocks => {
      clearTimeout(timer);
      show();
      if (blocks.length) {
        try {
          const old = this._baseTexture;
          paint(this.context, blocks, g('$gameSystem')?.mainFontFace?.() ?? 'GameFont');
          this._baseTexture?.update?.();   // MZ
          this._setDirty?.();               // MV
          // テクスチャが作り直されても表示中のスプライトは前のまま (PIXI 5) なので張り直す
          if (old && old !== this._baseTexture) rebind(g('SceneManager')?._scene, this);
        } catch (e) { console.warn('[hatoba] translate image: ' + e); }
      }
      this._hatobaPainted = blocks.length;
    });
  };
}

// MARK: - TyranoScript

const done = new Set<string>();   // 見た元の URL

/** data/image の <img> (ボタン・メニューなど) を、訳した画像に見せる。背景・立ち絵は訳さない。
 *  セーブはレイヤーの HTML をそのまま書くので、要素 (src・style) は変えず、ページに足した CSS で隠したり差し替えたりする。 */
export function translateTyranoImages(face: () => string): void {
  if (!boot.translate?.images) return;
  const sheet = adoptSheet();
  const rule = (css: string): CSSRule => sheet.cssRules[sheet.insertRule(css, sheet.cssRules.length)];
  const drop = (r: CSSRule) => { const i = Array.from(sheet.cssRules).indexOf(r); if (i >= 0) sheet.deleteRule(i); };
  const handle = (img: HTMLImageElement) => {
    const src = img.getAttribute('src') ?? '';
    if (!/(^|\/)data\/image\//.test(src) || src.startsWith('blob:') || done.has(src)) return;
    done.add(src);
    const selector = `img[src="${CSS.escape(src)}"]`;
    const hide = rule(`${selector}{visibility:hidden !important}`);   // 訳を描くまで隠す (遅ければ原文で出す)
    const timer = setTimeout(() => drop(hide), TIMEOUT);
    const source = new Image();
    source.onload = () => void read(source).then(async blocks => {
      if (blocks.length) {
        const c = document.createElement('canvas');
        c.width = source.naturalWidth;
        c.height = source.naturalHeight;
        const ctx = c.getContext('2d')!;
        ctx.drawImage(source, 0, 0);
        paint(ctx, blocks, face());
        const url = URL.createObjectURL(await new Promise<Blob>(r => c.toBlob(b => r(b!))));
        rule(`${selector}{content:url("${url}") !important}`);
      }
    }).finally(() => { clearTimeout(timer); drop(hide); });
    source.onerror = () => { clearTimeout(timer); drop(hide); };
    source.src = src;
  };
  const scan = (n: Node) => {
    if (n instanceof HTMLImageElement) handle(n);
    else if (n instanceof Element) n.querySelectorAll('img').forEach(handle);
  };
  new MutationObserver(records => {
    for (const r of records) {
      if (r.type === 'attributes') scan(r.target);
      else r.addedNodes.forEach(scan);
    }
  }).observe(document.documentElement, { subtree: true, childList: true, attributes: true, attributeFilter: ['src'] });
  scan(document.documentElement);
}
