// MV/MZ のデータベースとマップの表示名を裏でまとめて訳し、届いたものから書き換える (ゲームは待たない)。
import { translateBatch } from './client.ts';
import { mark, restore, strip } from './marks.ts';

type Entry = { set: (t: string) => void; text: string; codes: string[]; context: string; escape: boolean; subject: boolean };

/** 置き換え記号の意味を教えると、語順と「の」を取り違えにくい。 */
const MESSAGE = 'RPG battle message. %0 is who acts, %1 %2 %3 are names or numbers';

/** [グローバル, 欄, 何か]。名前は drawText、それ以外は drawTextEx で描かれる (制御文字が効く)。 */
const TABLES: [string, string[], string][] = [
  ['$dataActors', ['name', 'nickname', 'profile'], 'Character'],
  ['$dataClasses', ['name'], 'Class'],
  ['$dataSkills', ['name', 'description', 'message1', 'message2'], 'Skill'],
  ['$dataItems', ['name', 'description'], 'Item'],
  ['$dataWeapons', ['name', 'description'], 'Weapon'],
  ['$dataArmors', ['name', 'description'], 'Armor'],
  ['$dataEnemies', ['name'], 'Enemy'],
  ['$dataStates', ['name', 'message1', 'message2', 'message3', 'message4'], 'State'],
];

/** \V \N \P (遊ぶ間に変わる値) を含むものは訳さない。色・アイコンは keep のときだけ目印にする。 */
function clean(text: unknown, keep: boolean): { text: string; codes: string[] } | null {
  if (typeof text !== 'string' || !text.trim() || /\\[VNP]\[/i.test(text)) return null;
  const m = mark(text);
  if (!keep) { m.text = strip(m.text).trim(); m.codes = []; }
  return m.text ? m : null;
}

const placeholders = (s: string) => (s.match(/%\d/g) ?? []).sort().join();

/** 名前の原文 → 訳 (セーブにある主人公の名前を引き直す)。 */
export const actorNames = new Map<string, string>();

function collect(name: string, object: any, out: Entry[]): void {
  const add = (obj: any, key: string, context: string, escape: boolean, after?: (src: string, t: string) => void) => {
    const src = obj?.[key];
    const m = clean(src, escape);
    if (!m) return;
    let text = m.text;
    // MV のスキル・ステートのメッセージは前に使った者の名前が付く (「は%1を唱えた！」)。主語を %0 にして訳し、外す
    const subject = context === MESSAGE && /^message\d$/.test(key) && !text.startsWith('%');
    if (subject) text = '%0' + text;
    out.push({ text, codes: m.codes, context, escape, subject, set: t => { obj[key] = t; after?.(src, t); } });
  };
  const table = TABLES.find(t => t[0] === name);
  if (table) {
    for (const row of Array.isArray(object) ? object : []) {
      if (!row) continue;
      for (const f of table[1]) {
        add(row, f, f.startsWith('message') ? MESSAGE : `${table[2]} ${f}`, f !== 'name', name === '$dataActors' ? (src, t) => actorNames.set(src, t) : undefined);
      }
    }
  } else if (name === '$dataSystem') {
    const terms = object?.terms ?? {};
    for (const group of ['basic', 'commands', 'params']) (terms[group] ?? []).forEach((_: unknown, i: number) => add(terms[group], String(i), 'Game menu term', false));
    for (const k of Object.keys(terms.messages ?? {})) add(terms.messages, k, /%\d/.test(terms.messages[k]) ? MESSAGE : 'Game system message', true);
    for (const group of ['elements', 'skillTypes', 'weaponTypes', 'armorTypes', 'equipTypes'])
      (object[group] ?? []).forEach((_: unknown, i: number) => add(object[group], String(i), 'Game menu term', false));
    add(object, 'currencyUnit', 'Currency unit', false);
  } else if (name === '$dataMap') {
    add(object, 'displayName', 'Map name', false);
  }
}

export function translateData(name: string, object: any): void {
  const entries: Entry[] = [];
  collect(name, object, entries);
  if (!entries.length) return;
  // 同じ (文, context) はまとめて 1 回だけ頼む
  const groups = new Map<string, Entry[]>();
  for (const e of entries) {
    const k = e.context + '\u001f' + e.text;
    const g = groups.get(k);
    if (g) g.push(e); else groups.set(k, [e]);
  }
  const list = [...groups.values()];
  void translateBatch(list.map(g => ({ text: g[0].text, context: g[0].context })), (i, t) => {
    const g = list[i];
    if (!g || !t || placeholders(t) !== placeholders(g[0].text)) return;   // %1 などが消えたら原文のまま
    if (g[0].subject) {
      if (!/^\s*%0/.test(t)) return;   // 主語が先頭に来ない言い方は、前に名前を付けると崩れる
      t = t.replace(/^\s*%0/, '');
    }
    for (const e of g) e.set(e.escape ? restore(t.replace(/\\/g, '\\\\'), e.codes) : t);
  });
}

/** データベースのグローバルの名前。 */
export const DATABASE = ['$dataSystem', ...TABLES.map(t => t[0])];
