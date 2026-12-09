// 本文は [r] で続く text タグをまとめて訳し、最初のタグで訳文を出して残りを飛ばす (折り返しはブラウザ)。
import { W, waitFor } from '../bridge.ts';
import { target, translate, translateBatch } from './client.ts';
import { translateTyranoImages } from './images.ts';
import { joinLines } from './rpgmaker.ts';

type Tag = { name: string; pm: any };

/** [r] と [ruby] をまたいで続く text タグ (ルビは付けない)。ponytail: [emb]・[font] で切れた文は別々に訳す、つなぐなら区切りも目印にする */
export function unitAt(tags: Tag[], i: number): { text: string; end: number } {
  const parts = [String(tags[i].pm?.val ?? '')];
  let end = i;
  for (let k = i + 1; k < tags.length; k++) {
    const t = tags[k];
    if (t.name === 'text') { parts.push(String(t.pm?.val ?? '')); end = k; }
    else if (t.name !== 'r' && t.name !== 'ruby') break;
  }
  return { text: joinLines(parts).trim(), end };
}

const contextOf = (name: string) => name ? 'Speaker: ' + name : undefined;
/** 訳せない・訳さなくてよい文字 (数字だけ、HTML を含むもの)。 */
const skip = (s: unknown): s is string => typeof s !== 'string' || !s.trim() || s.includes('<') || /^[\d\s.,:;%/+\-*()]*$/.test(s);
const escapeHTML = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');

function install(kag: any): void {
  translateTyranoImages(() => kag.stat?.font?.face || kag.config?.userFace || getComputedStyle(document.body).fontFamily);
  const master = kag.ftag.master_tag;
  const $ = W.$;
  let speaker = '';
  const display = (name: string) => {
    const key = kag.stat.jcharas?.[name] ?? name;
    return kag.stat.charas?.[key]?.jname || key;
  };

  /** シナリオの文を先読みする (読み込んだものだけ)。 */
  const scanned = new WeakSet<object>();
  const prefetch = (tags: Tag[]) => {
    if (scanned.has(tags)) return;
    scanned.add(tags);
    const items: { text: string; context?: string }[] = [];
    let who = '';
    for (let k = 0; k < tags.length; k++) {
      const t = tags[k];
      if (t.name === 'chara_ptext') who = t.pm?.name ? display(t.pm.name) : '';
      else if (t.name === 'text') { const u = unitAt(tags, k); if (u.text) items.push({ text: u.text, context: contextOf(who) }); k = u.end; }
      else if (t.name === 'glink' && !skip(t.pm?.text)) items.push({ text: t.pm.text });
    }
    if (items.length) void translateBatch(items, () => {}, 'prefetch');
  };

  const text = master.text, textStart = text.start;
  text.start = function (this: any, pm: any) {
    if (kag.stat.is_script || kag.stat.is_html) return textStart.call(this, pm);
    const ftag = kag.ftag, tags: Tag[] = ftag.array_tag, i = ftag.current_order_index;
    if (tags?.[i]?.name !== 'text') return textStart.call(this, pm);   // シナリオの外から呼ばれた
    prefetch(tags);
    const u = unitAt(tags, i);
    if (!u.text) return textStart.call(this, pm);
    kag.stat.is_adding_text = true;   // 訳が出るまで、クリックやオートで先に進ませない
    let partial: any = null;
    void translate(u.text, contextOf(speaker), p => {
      partial ??= $('<span class="hatoba-partial"></span>').appendTo(kag.getMessageInnerLayer());
      partial.text(p);
    }).then(t => {
      partial?.remove();
      kag.stat.is_adding_text = false;
      if (t) {
        ftag.current_order_index = u.end;
        textStart.call(this, { ...pm, val: t });
      } else {
        textStart.call(this, pm);
      }
    });
  };

  const name = master.chara_ptext, nameStart = name?.start;
  if (nameStart) {
    name.start = function (this: any, pm: any) {
      speaker = pm?.name ? display(pm.name) : '';
      const r = nameStart.call(this, pm);
      // 古い版 (v5 まで) は getCharaNameArea が無く、stat.chara_ptext のクラスで引く
      const area = kag.chara?.getCharaNameArea?.() ?? (kag.stat.chara_ptext ? $('.' + kag.stat.chara_ptext) : null);
      const shown = area?.text?.();
      if (shown && !skip(shown)) {
        void translate(shown, undefined, undefined, 'label').then(t => {
          if (!t || area.text() !== shown) return;
          if (typeof area.updatePText === 'function') area.updatePText(t); else area.html(escapeHTML(t));
        });
      }
      return r;
    };
  }

  // 選択肢と画面の文字は、訳してから出す
  for (const tagName of ['glink', 'ptext', 'mtext']) {
    const tag = master[tagName], start = tag?.start;
    if (!start) continue;
    tag.start = function (this: any, pm: any) {
      if (skip(pm?.text)) return start.call(this, pm);
      kag.stat.is_adding_text = true;
      void translate(pm.text, undefined, undefined, 'label').then(t => {
        kag.stat.is_adding_text = false;
        start.call(this, t ? { ...pm, text: escapeHTML(t) } : pm);
      });
    };
  }
}

export function translateTyrano(): void {
  if (!target) return;
  waitFor(() => {
    const kag = W.TYRANO?.kag;
    if (!kag?.ftag?.master_tag?.text || !W.$) return false;
    install(kag);
    return true;
  }, 50, 1200);
}
