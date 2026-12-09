// 大きな画像を Swift (waifu2x) で 2 倍にする (試験的。bridge.md §9) と、MV/MZ を Retina の解像度で描く。
// ゲームから見た大きさ (Bitmap.width・テクスチャの frame・Tyrano の画像の大きさ) は変えず、画素だけ 2 倍にする。
import { W, adoptSheet, boot, g, hostURL, toPNG, waitFor } from './bridge.ts';

/** 種類 (GameUpscale.Kind) ごとのフォルダ。ドット絵 (タイル・キャラ・顔・img/system) は waifu2x に向かないので入れない。 */
const KINDS: Record<string, string[]> = {
  pictures: ['img/pictures'], titles: ['img/titles1', 'img/titles2'],
  backgrounds: ['img/parallaxes', 'img/battlebacks1', 'img/battlebacks2', 'data/bgimage'],
  enemies: ['img/enemies', 'img/sv_enemies'], characters: ['data/fgimage'],
};
const folders = new RegExp(`(^|/)(${(boot.upscale?.kinds ?? []).flatMap(k => KINDS[k] ?? []).join('|') || '(?!)'})/`);
/** ボタンなどの小物は飛ばす。 */
const MIN = 200;
const pixelated = (): boolean => !!W.__hatobaControl?.get?.().pixelated;
const target = (url: string, w: number, h: number): boolean => folders.test(url) && Math.max(w, h) >= MIN;

/** 2 倍にした PNG。できなければ undefined。 */
async function upscaledPNG(image: CanvasImageSource & { width: number; height: number }): Promise<Blob | undefined> {
  const png = await toPNG(image);
  if (!png) return undefined;
  // Blob のまま送ると Swift に本文が届かないので ArrayBuffer にする
  const r = await fetch(hostURL('/__upscale/image'), { method: 'POST', body: await png.arrayBuffer() });
  return r.status === 200 ? await r.blob() : undefined;
}

async function upscaled(image: CanvasImageSource & { width: number; height: number }): Promise<HTMLImageElement | undefined> {
  const png = await upscaledPNG(image).catch(e => { console.warn('[hatoba] upscale: ' + e); return undefined; });
  if (!png) return undefined;
  const img = new Image();
  img.src = URL.createObjectURL(png);
  try { await img.decode(); } catch { return undefined; } finally { URL.revokeObjectURL(img.src); }   // MZ も復号した画像で同じことをしている
  return img;
}

/** MZ の Effekseer のアニメーションは view の大きさと gl.viewport を画素で使う。描く間だけ view をゲームの大きさに見せ、viewport を解像度の倍にする。 */
function effekseerInLogicalPixels(): boolean {
  const A = g('Sprite_Animation')?.prototype;
  if (typeof A?._render !== 'function') return false;
  const render = A._render;
  A._render = function (this: unknown, renderer: any) {
    const r = renderer?.resolution ?? 1;
    if (r === 1) return render.call(this, renderer);
    const real = renderer.gl, view = { width: renderer.view.width / r, height: renderer.view.height / r };
    const gl = new Proxy(real, {
      get: (t, k) => k === 'viewport' ? (x: number, y: number, w: number, h: number) => t.viewport(x * r, y * r, w * r, h * r)
        : typeof t[k] === 'function' ? t[k].bind(t) : t[k],
    });
    return render.call(this, new Proxy(renderer, { get: (t, k) => k === 'view' ? view : k === 'gl' ? gl : t[k] }));
  };
  return true;
}

export function upscaleRPGMaker(): void {
  if (!boot.retina) return;
  waitFor(() => {
    const G = g('Graphics'), B = g('Bitmap')?.prototype;
    if (typeof G?._updateAllElements !== 'function' || typeof B?._callLoadListeners !== 'function') return false;
    const mv = typeof G._createRenderer === 'function';   // MZ は _createPixiApp
    // 描く解像度は 2 (拡大した画像が 2 倍なので)。始めたときにドット優先なら 1 (ドット絵が GPU の補間でぼやけるので)。
    // 遊んでいる間は変えない (変えると MZ の Effekseer の位置と大きさがずれる)。
    // _updateAllElements が canvas の大きさをゲームの解像度に戻すので、そのあとに合わせ直す
    const r = pixelated() ? 1 : 2;
    if (r === 1) return true;
    const sharpen = () => {
      const rd = mv ? G._renderer : G._app?.renderer;
      if (!rd || !G._width) return;
      if (rd.resolution === r && G._canvas?.width === G._width * r) return;
      rd.resolution = r;
      if (rd.rootRenderTarget) rd.rootRenderTarget.resolution = r;   // MV (PIXI 4)
      rd.resize(G._width, G._height);
      // フィルター (戦闘やマップ全体の色調など) の下も同じ解像度で描く
      const settings = g('PIXI')?.settings;
      if (settings) settings.FILTER_RESOLUTION = r;
    };
    // MV の initialize は _updateAllElements を通らないので、両方のあとで合わせる
    for (const name of ['initialize', '_updateAllElements']) {
      const orig = G[name];
      G[name] = function (this: unknown, ...args: unknown[]) { const r = orig.apply(this, args); sharpen(); return r; };
    }
    sharpen();
    waitFor(effekseerInLogicalPixels, 50, 600);
    if (boot.upscale) upscaleBitmaps(B, mv, boot.upscale.wait);
    return true;
  }, 50, 600);
}

/** 読み込んだ画像を送り、返ってきたらテクスチャの画素だけ差し替える。wait (ミリ秒) があれば、その間は読み込みが終わったことにしない。 */
function upscaleBitmaps(B: any, mv: boolean, wait: number): void {
  const canvasOf = (b: any) => mv ? b.__canvas : b._canvas;   // MV の _canvas は読むと canvas を作ってしまう
  const requests = new WeakMap<object, Promise<HTMLImageElement | undefined>>();
  const request = (b: any): Promise<HTMLImageElement | undefined> | undefined => {
    const img = b._image;
    if (requests.has(b)) return requests.get(b);
    if (!img?.width || canvasOf(b) || !target(String(b._url ?? ''), img.width, img.height)) return undefined;
    b._hatobaUpscale = true;
    const p = upscaled(img);
    requests.set(b, p);
    return p;
  };
  if (wait > 0) {
    // MZ は _onLoad、MV は decode (読み終わったあと) で読み込みが終わる。どちらも呼ぶのを遅らせる
    const name = mv ? 'decode' : '_onLoad';
    const orig = B[name];
    B[name] = function (this: any, ...args: unknown[]) {
      if (this._hatobaHolding) return;   // 待っている間にもう一度呼ばれた (待ち終わりに呼ぶ)
      const ready = !mv || this._loadingState === 'requestCompleted' || this._loadingState === 'decryptCompleted';
      const p = ready ? request(this) : undefined;
      if (!p) return orig.apply(this, args);
      this._hatobaHolding = true;
      const go = () => { if (this._hatobaHolding) { this._hatobaHolding = false; orig.apply(this, args); } };
      setTimeout(go, wait);
      void p.then(go);
    };
  }
  const loaded = B._callLoadListeners;
  B._callLoadListeners = function (this: any, ...args: unknown[]) {
    const r = loaded.apply(this, args);
    const bt = this._baseTexture;
    void (bt ? request(this) : undefined)?.then((big: HTMLImageElement | undefined) => {
      // 待つ間にゲームが描き込んだ (canvas に替わった) ものはそのまま
      if (!big || this._baseTexture !== bt || canvasOf(this) || bt.destroyed || this._hatobaUpscale === 2) return;
      bt.resolution = 2;
      if (bt.resource) { bt.resource.source = big; bt.resource.update(); }   // MZ (PIXI 5)
      else { bt.source = big; bt.update(); }                                  // MV (PIXI 4)
      this._hatobaUpscale = 2;
    });
    return r;
  };
}

/** Tyrano の背景 (レイヤーの background-image) と立ち絵 (<img>) を、CSS で 2 倍の画像に見せる。
 *  セーブは レイヤーの HTML をそのまま書くので、要素 (src・style) は変えない。image-set の 2x で、見た目の大きさは元のまま。 */
export function upscaleTyrano(): void {
  if (!boot.upscale) return;
  waitFor(() => {
    if (!W.TYRANO?.kag) return false;
    const sheet = adoptSheet();
    const seen = new Set<string>();
    const add = (raw: string, img: boolean) => {
      if (seen.has(raw + img) || raw.startsWith('blob:') || raw.startsWith('data:')) return;
      const url = new URL(raw, location.href).href;
      if (!folders.test(url)) return;
      // ponytail: 2000 を超えたら忘れる (同じ画像をもう一度拡大することがある)。足りなければ LRU にする
      if (seen.size >= 2000) seen.clear();
      seen.add(raw + img);
      const source = new Image();
      source.src = url;
      void source.decode().then(async () => {
        if (Math.max(source.naturalWidth, source.naturalHeight) < MIN) return;
        const png = await upscaledPNG(source);
        if (!png) return;
        const set = `image-set(url("${URL.createObjectURL(png)}") 2x)`, v = CSS.escape(raw);
        sheet.insertRule(img ? `img[src="${v}"]{content:${set} !important}` : `[style*="${v}"]{background-image:${set} !important}`, sheet.cssRules.length);
      }).catch(e => console.warn('[hatoba] upscale: ' + e));
    };
    // jQuery のアニメーションは style を何度も書くので、同じ文字列は読み直さない
    const lastStyle = new WeakMap<Element, string>();
    const scan = (n: Element) => {
      if (n instanceof HTMLImageElement) { const s = n.getAttribute('src'); if (s) add(s, true); }
      const style = n.getAttribute('style');
      if (!style?.includes('url(') || lastStyle.get(n) === style) return;
      lastStyle.set(n, style);
      for (const m of style.matchAll(/url\(\s*(['"]?)([^'")]+)\1\s*\)/g)) add(m[2], false);
    };
    new MutationObserver(records => {
      for (const r of records) {
        if (r.type === 'attributes') scan(r.target as Element);
        else r.addedNodes.forEach(n => { if (n instanceof Element) { scan(n); n.querySelectorAll('img,[style]').forEach(scan); } });
      }
    }).observe(document.documentElement, { subtree: true, childList: true, attributes: true, attributeFilter: ['src', 'style'] });
    document.querySelectorAll('img,[style]').forEach(scan);
    return true;
  }, 100, 600);
}
