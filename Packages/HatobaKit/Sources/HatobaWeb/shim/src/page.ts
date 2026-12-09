// ページの手当て: console をネイティブへ送る・自動再生・getImageData・requestIdleCallback。
import { W, post } from './bridge.ts';

/** console.log・console.debug は量が多いので送らない (Web インスペクタで見る)。 */
export function forwardConsole(): void {
  for (const level of ['info', 'warn', 'error'] as const) {
    const orig = console[level]?.bind(console) ?? (() => {});
    console[level] = (...args: unknown[]) => {
      // WebKit の Error.stack には message が入らないので、先頭に付ける
      const text = args.map(a => {
        try { return typeof a === 'string' ? a : a instanceof Error ? `${a}\n${a.stack ?? ''}` : JSON.stringify(a) ?? String(a); }
        catch { return String(a); }
      }).join(' ');
      post({ type: 'console', level, text });
      orig(...args);
    };
  }
  addEventListener('error', e => {
    post({ type: 'console', level: 'uncaught', text: `${e.message || ''} @ ${e.filename || ''}:${e.lineno || 0}${e.error?.stack ? '\n' + e.error.stack : ''}` });
  });
  addEventListener('unhandledrejection', e => {
    post({ type: 'console', level: 'unhandledrejection', text: e.reason instanceof Error ? `${e.reason}\n${e.reason.stack ?? ''}` : String(e.reason) });
  });
}

/** WebKit は入力なしの再生を止めるので、作成直後と入力時に resume する。 */
export function allowAutoplay(): void {
  const Ctx = W.AudioContext || W.webkitAudioContext;
  if (!Ctx) return;
  const contexts = new Set<AudioContext>();
  const Patched = function (opts?: AudioContextOptions) {
    const c: AudioContext = new Ctx(opts);
    contexts.add(c);
    c.addEventListener('statechange', () => { if (c.state === 'closed') contexts.delete(c); });
    c.resume().catch(() => { /* 入力を待つ */ });
    return c;
  };
  Patched.prototype = Ctx.prototype;
  W.AudioContext = W.webkitAudioContext = Patched;
  const resumeAll = () => { for (const c of contexts) if (c.state !== 'running') c.resume().catch(() => { /* 次の入力で */ }); };
  for (const ev of ['keydown', 'mousedown', 'pointerdown', 'touchstart']) document.addEventListener(ev, resumeAll, true);
}

/** WebKit の getImageData は NaN で TypeError を投げるが、NW.js の Chrome は 0 にして続けるので合わせる。 */
export function lenientGetImageData(): void {
  const C = CanvasRenderingContext2D.prototype;
  const orig = C.getImageData;
  C.getImageData = function (this: CanvasRenderingContext2D, sx: number, sy: number, sw: number, sh: number, settings?: ImageDataSettings) {
    return orig.call(this, sx | 0, sy | 0, sw | 0, sh | 0, settings);
  } as typeof orig;
}

/** ponytail: WebKit に無い requestIdleCallback を setTimeout で代用。timeRemaining を当てにするゲームが出たら空き時間を測る */
export function idleCallback(): void {
  if (typeof W.requestIdleCallback === 'function') return;
  W.requestIdleCallback = (cb: (d: { didTimeout: boolean; timeRemaining: () => number }) => void) => {
    const start = performance.now();
    return setTimeout(() => cb({ didTimeout: false, timeRemaining: () => Math.max(0, 50 - (performance.now() - start)) }), 1);
  };
  W.cancelIdleCallback = (id: number) => clearTimeout(id);
}
