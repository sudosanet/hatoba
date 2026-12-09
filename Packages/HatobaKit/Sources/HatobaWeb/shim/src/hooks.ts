// ゲームの解像度をネイティブへ通知する (ウィンドウを合わせるため)。
import { W, g, post, waitFor } from './bridge.ts';

function resolutionReporter() {
  let lastW = 0, lastH = 0;
  return (width: number, height: number) => {
    if (width > 0 && height > 0 && (width !== lastW || height !== lastH)) {
      lastW = width; lastH = height;
      post({ type: 'resolution', width, height });
    }
    return lastW > 0;
  };
}

/** MZ はコアを後から読むので Graphics の定義を待つ。解像度の変更は _updateAllElements を通る。 */
export function hookRPGMaker(): void {
  const report = resolutionReporter();
  waitFor(() => {
    const G = g('Graphics');
    if (typeof G?._updateAllElements !== 'function') return false;
    for (const name of ['initialize', '_updateAllElements']) {
      const orig = G[name];
      if (typeof orig !== 'function') continue;
      G[name] = function (this: unknown, ...args: unknown[]) { const r = orig.apply(this, args); report(G._width, G._height); return r; };
    }
    report(G._width, G._height);   // フック前に初期化済みだった場合
    return true;
  }, 50, 600);
}

/** userAgent の "TyranoErectron" で Electron 版と判定させる ($.isElectron)。NW.js 版には足さない。 */
export function markElectron(): void {
  const ua = navigator.userAgent + ' TyranoErectron';
  try { Object.defineProperty(navigator, 'userAgent', { get: () => ua, configurable: true }); }
  catch { console.warn('[hatoba] cannot override userAgent'); }
}

/** TYRANO が出てくるまで待つので、MV/MZ のページで呼んでも何もしない。 */
export function hookTyrano(): void {
  const report = resolutionReporter();
  const check = () => {
    const c = W.TYRANO?.kag?.config;
    return report(parseInt(c?.scWidth, 10), parseInt(c?.scHeight, 10));
  };
  // ponytail: 見つけたあとも 1 秒ごとに見て解像度の変更を拾う。変更を通る関数をフックできれば止める
  waitFor(() => {
    if (!check()) return false;
    setInterval(check, 1000);
    return true;
  }, 100, 600);
}
