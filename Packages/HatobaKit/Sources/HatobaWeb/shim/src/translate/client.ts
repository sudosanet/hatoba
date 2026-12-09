// /__translate の呼び出し (bridge.md §8)。訳せなければ null を返し、呼び出し側は原文のままにする。
import { boot, hostURL } from '../bridge.ts';

export const target = boot.translate?.target ?? null;

export type Kind = 'message' | 'label' | 'prefetch' | 'data';

/** 1 行 1 JSON の応答を読む。 */
async function lines(path: string, body: object, each: (o: any) => void): Promise<void> {
  const r = await fetch(hostURL(path), { method: 'POST', body: JSON.stringify(body) });
  if (!r.ok || !r.body) throw new Error('translate ' + r.status);
  const reader = r.body.pipeThrough(new TextDecoderStream()).getReader();
  let rest = '';
  for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    rest += value;
    let i: number;
    while ((i = rest.indexOf('\n')) >= 0) {
      const line = rest.slice(0, i);
      rest = rest.slice(i + 1);
      if (line) each(JSON.parse(line));
    }
  }
}

/** 訳を返す。`onPartial` には途中経過 (それまでの全文) が届く。 */
export async function translate(text: string, context?: string, onPartial?: (text: string) => void, kind: Kind = 'message'): Promise<string | null> {
  if (!target || !text.trim()) return null;
  let result: string | null = null;
  try {
    await lines('/__translate', { text, context, kind }, o => {
      if (o.error) console.warn('[hatoba] translate: ' + o.error);
      else if (o.done) result = o.text;
      else onPartial?.(o.text);
    });
  } catch (e) {
    console.warn('[hatoba] translate: ' + e);
  }
  return result;
}

/** まとめて訳す。訳せた順に `onItem(番号, 訳)` が届く。 */
export async function translateBatch(items: { text: string; context?: string }[], onItem: (i: number, text: string) => void, kind: Kind = 'data'): Promise<void> {
  if (!target || !items.length) return;
  try {
    await lines('/__translate/batch', { items, kind }, o => onItem(o.i, o.text));
  } catch (e) {
    console.warn('[hatoba] translate: ' + e);
  }
}
