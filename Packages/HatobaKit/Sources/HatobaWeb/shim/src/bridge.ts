// ワイヤプロトコルは docs/contracts/bridge.md。

/** 起動時の値 (bridge.md §6)。 */
export interface Boot {
  entry?: string;
  saveDirectory?: string;
  manifest?: Record<string, unknown>;
  host?: 'nwjs' | 'electron';
  process?: { mainModule?: string; cwd?: string; execPath?: string; platform?: string; env?: Record<string, string> };
  /** 翻訳するときだけ (bridge.md §8)。 */
  translate?: { target: string; images?: boolean };
  /** 大きな画像を AI で 2 倍にするときだけ (bridge.md §9)。kinds は拡大する種類、wait は MV/MZ で待つミリ秒 (0 なら待たない)。 */
  upscale?: { kinds: string[]; wait: number };
  /** MV/MZ を Retina の解像度で描くときだけ true (upscale があればいつも)。 */
  retina?: boolean;
}

export const W = window as any;
export const boot: Boot = W.__hatoba ?? {};
export const saveDirectory = boot.saveDirectory || '/save';

export const noop = () => {};

/** コアを class に書き換えたゲームもある。class 宣言は window に載らないので、無ければグローバルの eval で引く。 */
export function g(name: string): any {
  return W[name] ?? (0, eval)(`typeof ${name} === "undefined" ? undefined : ${name}`);
}

/** cond が真を返すまで ms ごとに呼ぶ (tries 回まで)。 */
export function waitFor(cond: () => boolean, ms: number, tries: number): void {
  if (!cond() && tries > 0) setTimeout(() => waitFor(cond, ms, tries - 1), ms);
}

export const hostURL = (path: string) => location.protocol + '//' + location.host + path;

/** 画像の PNG。toDataURL は大きな画像だとメインで 20 ms ほど止まるので、toBlob (メインの外で PNG にする) で作る。 */
export async function toPNG(image: CanvasImageSource & { width: number; height: number }): Promise<Blob | undefined> {
  const c = document.createElement('canvas');
  c.width = image.width;
  c.height = image.height;
  c.getContext('2d')!.drawImage(image, 0, 0);
  return await new Promise<Blob | null>(done => c.toBlob(done, 'image/png')) ?? undefined;
}

/** ページに足す CSS。 */
export function adoptSheet(): CSSStyleSheet {
  const sheet = new CSSStyleSheet();
  document.adoptedStyleSheets = [...document.adoptedStyleSheets, sheet];
  return sheet;
}

/** 要素フルスクリーン。ユーザー操作の中から呼ぶ必要がある。 */
export function setFullscreen(on: boolean): void {
  if (on === !!document.fullscreenElement) return;
  const p = on ? document.documentElement.requestFullscreen?.() : document.exitFullscreen?.();
  p?.catch(e => console.warn('[hatoba] fullscreen: ' + e));
}

const native = W.webkit?.messageHandlers?.hatoba;

export function post(msg: object): void {
  try { native?.postMessage(JSON.stringify(msg)); } catch { /* 無視 */ }
}

/** ページの遷移にしてネイティブで確認させる。http / https / mailto 以外はゲームが移ってしまうので捨てる。 */
export function openExternal(url: unknown): void {
  try {
    const u = new URL(String(url));
    if (['http:', 'https:', 'mailto:'].includes(u.protocol)) location.assign(u.href);
  } catch { /* 不正な URL は無視 */ }
}

const ERRNO: Record<string, number> = { ENOENT: -2, EACCES: -13, EROFS: -30, EISDIR: -21, ENOTDIR: -20, EIO: -5, ENOSYS: -78, EINVAL: -22, ENOTEMPTY: -66 };

export function makeError(code: string, path: string, syscall: string): Error {
  const e: any = new Error(`${code}: ${code === 'ENOENT' ? 'no such file or directory' : 'operation failed'}, ${syscall} '${path}'`);
  e.code = code; e.errno = ERRNO[code] ?? -1; e.syscall = syscall; e.path = path;
  return e;
}

/** エラーはステータスではなく X-Hatoba-Error ヘッダーで判定する。 */
export function request(method: string, url: string, body: XMLHttpRequestBodyInit | null, binary: boolean, errPath: string, syscall: string): XMLHttpRequest {
  const x = new XMLHttpRequest();
  x.open(method, hostURL(url), false);
  if (binary) x.overrideMimeType('text/plain; charset=x-user-defined');
  x.send(body);
  const code = x.getResponseHeader('X-Hatoba-Error');
  if (code) throw makeError(code, errPath, syscall);
  if (x.status === 0) throw makeError('EIO', errPath, syscall);
  return x;
}
