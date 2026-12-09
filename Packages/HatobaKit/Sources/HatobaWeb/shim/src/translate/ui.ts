// 窓に描く文字を描くときに訳す。訳が無ければ原文で描いて頼み、届いたら開いている窓を描き直す。
import { g } from '../bridge.ts';
import { target, translateBatch } from './client.ts';
import { mark, restore } from './marks.ts';

const CONTEXT = 'Game UI text';
// ponytail: かな・漢字のある文だけ訳す (数字や HP と区別できない)。英語などの UI も訳すなら判定を足す
const source = target === 'ja' ? /[぀-ヿ]/ : /[぀-ヿ㐀-鿿]/;

const done = new Map<string, string>();
const pending = new Set<string>();
let queued: string[] = [];
let refreshing = false;

function request(text: string): void {
  if (pending.has(text)) return;
  pending.add(text);
  queued.push(text);
  if (queued.length > 1) return;
  queueMicrotask(() => {
    const texts = queued;
    queued = [];
    void translateBatch(texts.map(text => ({ text, context: CONTEXT })), (i, t) => {
      done.set(texts[i], t);
      refresh();
    }, 'label');
  });
}

/** 訳があれば訳を、無ければ原文を返して訳を頼む。 */
function translated(text: string): string {
  const t = done.get(text.trim());
  if (t) return t;
  request(text.trim());
  return text;
}

/** 今の場面の見えている窓を描き直す (届いた訳をまとめて 1 回)。 */
function refresh(): void {
  if (refreshing) return;
  refreshing = true;
  requestAnimationFrame(() => {
    refreshing = false;
    for (const w of g('SceneManager')?._scene?._windowLayer?.children ?? []) {
      if (w.visible && typeof w.refresh === 'function') {   // 開く途中の窓 (タイトルのコマンド) も描き直す
        try { w.refresh(); } catch (e) { console.warn('[hatoba] translate: ' + e); }
      }
    }
  });
}

/** 文章を 1 文字ずつ (MV) や切れ端で (MZ) 描いている間。切れ端は訳さない (「月」が moon になる)。 */
let inText = 0;

export function translateUI(): void {
  const B = g('Bitmap')?.prototype;
  const orig = B?.drawText;
  if (!target || typeof orig !== 'function') return;
  const WB = g('Window_Base')?.prototype;
  for (const name of ['processNormalCharacter', 'flushTextState']) {   // MV / MZ
    const o = WB?.[name];
    if (typeof o === 'function') WB[name] = function (this: any, ...args: unknown[]) {
      inText++;
      try { return o.apply(this, args); } finally { inText--; }
    };
  }
  // 色・アイコンは目印にして訳し、戻す。ほかの制御文字 (値の \V・文字の大きさなど) のある文は訳さない
  const ex = WB?.drawTextEx;
  if (typeof ex === 'function') WB.drawTextEx = function (this: any, text: unknown, ...rest: unknown[]) {
    if (typeof text === 'string' && source.test(text) && !/\\(?![CI]\[\d+\])/i.test(text)) {
      const m = mark(text), t = translated(m.text);
      if (t !== m.text) text = restore(t.replace(/\\/g, '\\\\'), m.codes);
    }
    return ex.call(this, text, ...rest);
  };
  // 1 文字は訳さない (1 文字ずつ自分で描くプラグインの切れ端なので)
  B.drawText = function (this: any, text: unknown, ...rest: unknown[]) {
    if (!inText && typeof text === 'string' && [...text.trim()].length > 1 && source.test(text)) text = translated(text);
    return orig.call(this, text, ...rest);
  };
}
