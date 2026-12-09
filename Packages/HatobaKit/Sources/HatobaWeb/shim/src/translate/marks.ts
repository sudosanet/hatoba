// ツクールの色・アイコンの制御文字を、訳しても残る目印 (<c1>…</c1>、<i2/>) にして訳し、訳文で戻す。

/** 訳す文と、目印の番号 (1 から) → 元の制御文字。 */
export type Marked = { text: string; codes: string[] };

const TAG = /<(\/?)([ci])(\d+)(\/?)>/g;

/** 色とアイコンを目印にし、ほかの制御文字は外す (\ と convertEscapeCharacters 後の \x1b のどちらでもよい)。 */
export function mark(src: string): Marked {
  const codes: string[] = [];
  let open = 0;
  let out = src.replace(/[\x1b\\](?:([CI])\[(\d+)\]|[A-Z]+(?:\[[^\]]*\])?|[$.|!><^{}])/gi, (_all, k?: string, n?: string) => {
    if (!k) return '';
    if (k.toUpperCase() === 'I') {
      codes.push(`\\I[${n}]`);
      return `<i${codes.length}/>`;
    }
    let s = open ? `</c${open}>` : '';
    open = 0;
    if (n !== '0') {
      codes.push(`\\C[${n}]`);
      open = codes.length;
      s += `<c${open}>`;
    }
    return s;
  });
  if (open) out += `</c${open}>`;
  return { text: out.trim(), codes };
}

/** 目印を外す (表示する途中経過、目印が崩れた訳)。 */
export function strip(t: string): string {
  return t.replace(TAG, '');
}

/** 幅を測るための形。アイコンは全角 2 文字ぶんとみなす。 */
export function visible(t: string): string {
  return t.replace(TAG, (_a, _c, kind: string) => kind === 'i' ? '　　' : '');
}

/** 訳文の目印が元とそろっているか。色の閉じが無いのは許す (行の終わりまでその色)。 */
export function intact(t: string, codes: string[]): boolean {
  const seen = new Map<string, number>();
  for (const m of t.matchAll(TAG)) {
    const n = Number(m[3]), code = codes[n - 1];
    if (!code || (m[2] === 'i') !== code.startsWith('\\I')) return false;
    const k = m[1] + m[2] + n;
    seen.set(k, (seen.get(k) ?? 0) + 1);
  }
  return codes.every((c, i) => (seen.get((c.startsWith('\\I') ? 'i' : 'c') + (i + 1)) ?? 0) === 1)
    && [...seen.entries()].every(([k, v]) => !k.startsWith('/') || v === 1);
}

/** 目印を元の制御文字に戻す (そろっているかは先に intact で確かめる。行に分けた後でも使える)。 */
export function unmark(t: string, codes: string[]): string {
  return t.replace(TAG, (_a, close: string, _k, n: string) => close ? '\\C[0]' : codes[Number(n) - 1] ?? '');
}

/** 目印を元の制御文字に戻す。そろっていなければ外す。 */
export function restore(t: string, codes: string[]): string {
  return intact(t, codes) ? unmark(t, codes) : strip(t);
}
