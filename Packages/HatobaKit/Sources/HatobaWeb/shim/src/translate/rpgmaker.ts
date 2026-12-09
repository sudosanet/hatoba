// MV/MZ の文章は訳が出るまで止めて途中経過を描き、$gameMessage を訳文に差し替えてから元の処理に渡す。
import { g, waitFor } from '../bridge.ts';
import { target, translate, translateBatch, type Kind } from './client.ts';
import { actorNames, DATABASE, translateData } from './database.ts';
import { translatePictureImages } from './images.ts';
import { translateUI } from './ui.ts';
import { intact, mark, strip, unmark, visible } from './marks.ts';

const CJK = /[　-鿿豈-﫿＀-￯]/;

/** 手で折り返した行をつなぐ (日本語・中国語は空白なし)。 */
export function joinLines(lines: string[]): string {
  return lines.reduce((a, b) => !a ? b : !b ? a : a + (CJK.test(a.at(-1)!) || CJK.test(b[0]) ? '' : ' ') + b, '');
}

/** \V \N \P \G を展開する。 */
function expand(text: string): string {
  try { return g('Window_Base').prototype.convertEscapeCharacters.call(g('Window_Base').prototype, text); } catch { return text; }   // 展開できなければそのまま
}

/** \V \N \P \G を展開し、残りの制御文字 (色・アイコン・待ち・文字の大きさなど) を外す。 */
export function plain(text: string): string {
  return expand(text).replace(/\x1b([A-Z]+(\[[^\]]*\])?|[$.|!><^{}\\])/gi, '').trim();
}

/** 1 行の幅に収まるように折り返す。空白で区切れない語 (日本語・中国語など) は文字で切る。 */
export function wrap(text: string, width: number, measure: (s: string) => number): string[] {
  const out: string[] = [];
  for (const para of text.split('\n')) {
    let line = '';
    for (const token of para.split(/(\s+)/)) {
      if (!token) continue;
      if (measure(visible(line + token)) <= width) { line += token; continue; }
      if (line.trim()) out.push(line.trimEnd());
      line = '';
      for (const ch of token.trimStart().match(/<\/?[ci]\d+\/?>|[\s\S]/gu) ?? []) {   // 目印は 1 つとして切らない
        if (line && measure(visible(line + ch)) > width) { out.push(line); line = ''; }
        line += ch;
      }
    }
    out.push(line.trimEnd());
  }
  return out;
}

/** 話し手の書き方。`line` は名前だけの 1 行目 (【名前】や \\C[n]名前\\C[0]。前後を pre・post に残す)、`code` は名前の枠のプラグインの \\n<名前>。 */
type NameForm = { kind: 'speaker' } | { kind: 'line'; pre: string; post: string } | { kind: 'code'; letter: string };

/** 名前だけの行: 【名前】か、色を付けた短い語 (文の句読点を含まない)。 */
const NAME_LINE = /^(\s*【)([^】]+)(】\s*)$|^(\s*\\C\[\d+\])([^\\。、！？!?.,「」]{1,16}?)((?:\\C\[\d+\])?\s*)$/i;

/** 会話 1 つ分の原文。会話は手で折り返した行をつなぎ、スクロールの文章は行を保つ。 */
export function source(lines: string[], speaker: string, scroll = false): { name: string; body: string; codes: string[]; form: NameForm; autoClose: boolean } {
  let rest = lines, form: NameForm = { kind: 'speaker' };
  const code = !speaker ? lines.map(l => /\\(n)<([^>]*)>/i.exec(l)).find(Boolean) : null;
  const line = !speaker && !code && lines.length > 1 ? NAME_LINE.exec(lines[0]) : null;
  if (code) { speaker = code[2]; rest = lines.map(l => l.replace(code[0], '')); form = { kind: 'code', letter: code[1] }; }
  else if (line) {
    speaker = line[2] ?? line[5]; rest = lines.slice(1);
    form = { kind: 'line', pre: line[1] ?? line[4], post: line[3] ?? line[6] };
  }
  const autoClose = rest.some(l => /\\\^/.test(l));   // \^ (入力を待たずに閉じる) は流れが変わるので訳文にも付ける
  // \V \N \P \G を展開し、色・アイコンは目印 (marks.ts) にして訳し、訳文で戻す。残りの制御文字は外す
  const body = mark(expand(scroll ? rest.join('\n') : joinLines(rest)));
  return { name: speaker ? plain(speaker) : '', body: body.text, codes: body.codes, form, autoClose };
}

const contextOf = (name: string) => name ? 'Speaker: ' + name : undefined;

type Job = {
  key: string;
  done: boolean;
  shown: boolean;
  form: NameForm;
  autoClose: boolean;
  scroll: boolean;
  body: string | null;
  codes: string[];
  speaker: string;
  name: string | null;
  choices: (string | null)[];
};

let job: Job | null = null;

function messageKey(m: any): string {
  return JSON.stringify([m._texts, m._choices, m.speakerName?.() ?? '']);
}

function begin(m: any, key: string, win: any | null, scroll: boolean): Job {
  const s = source(m._texts ?? [], m.speakerName?.() ?? '', scroll);
  const again = !!m._hatoba;   // 本文だけ差し替えた (選択肢ヘルプ)。選択肢は訳してある
  const choices: string[] = again ? [] : (m._choices ?? []).map(plain);
  const j: Job = { key, done: false, shown: false, form: s.form, autoClose: s.autoClose, scroll, body: null, codes: s.codes, speaker: s.name, name: null, choices: [] };
  const label = (t: string) => t ? translate(t, undefined, undefined, 'label') : Promise.resolve(null);
  Promise.all([
    s.body ? translate(s.body, contextOf(s.name), win ? p => { if (job === j) drawPartial(win, j, p); } : undefined) : null,
    label(s.name),
    Promise.all(choices.map(label)),
  ]).then(([body, name, cs]) => {
    Object.assign(j, { body, name, choices: cs, done: true });
    // 選択肢を出している間は窓が startMessage を呼び直さないので、こちらで呼ぶ
    if (again && win && job === j && !win._textState) win.startMessage();
  });
  if (win && s.body) drawPartial(win, j, '');   // 前の文を残さず、待っていることが分かるように枠を空けて開く
  return j;
}

function newLineX(win: any): number {
  return typeof win.newLineX === 'function' ? win.newLineX({ rtl: false }) : 0;
}

/** 文字を描ける幅。描く位置を右へずらすプラグインの分を引く。 */
function textWidth(win: any, x: number): number {
  const s = win._contentsSprite ?? win._windowContentsSprite;   // MZ / MV
  const base = win._contentsSprite ? 0 : (win.padding ?? 0);
  return win.contents.width - x - Math.max(0, (s?.x ?? base) - base);
}

function measure(win: any): (s: string) => number {
  win.resetFontSettings();
  return (s: string) => win.textWidth(s);
}

/** 訳している途中の文を、収まる最後の行まで描く。 */
function drawPartial(win: any, j: Job, text: string): void {
  if (!win.contents) return;
  if (!j.shown) {
    j.shown = true;
    win.updatePlacement?.();
    win.updateBackground?.();
    win.open?.();
  }
  try {   // 描けなくても訳は止めない
    win.contents.clear();
    const x = newLineX(win), width = textWidth(win, x) - 4, lh = win.lineHeight();
    const lines = wrap(strip(text), width, measure(win));
    const rows = Math.max(1, Math.floor(win.contents.height / lh));
    lines.slice(-rows).forEach((l, i) => win.contents.drawText(l, x, i * lh, width, lh));
  } catch (e) {
    console.warn('[hatoba] translate: ' + e);
  }
}

const escape = (s: string) => s.replace(/\\/g, '\\\\');

/** 訳文を $gameMessage に入れる。訳せなかったものは原文のまま。 */
function apply(win: any, m: any, j: Job, scroll: boolean): void {
  if (j.body) {
    const x = scroll ? 0 : newLineX(win);
    const width = (scroll ? (win.innerWidth ?? win.contentsWidth()) : textWidth(win, x)) - 8;
    // 目印がそろっていれば色・アイコンに戻す (行に分けてから。閉じは次の行でもよい)。崩れていれば外す
    const body = intact(j.body, j.codes) ? j.body : strip(j.body);
    const lines = wrap(body, width, measure(win)).map(l => unmark(escape(l), j.codes));
    const name = escape(j.name ?? j.speaker);
    if (j.form.kind === 'line') lines.unshift(j.form.pre + name + j.form.post);
    if (j.form.kind === 'code') lines[0] = '\\' + j.form.letter + '<' + name + '>' + lines[0];
    if (j.autoClose) lines[lines.length - 1] += '\\^';
    m._texts = lines;
  }
  if (j.name && j.form.kind === 'speaker' && m._speakerName !== undefined) m._speakerName = escape(j.name);
  j.choices.forEach((c, i) => { if (c) m._choices[i] = escape(c); });
}

// スクロールかは窓でなく $gameMessage で決める (スクロール中に会話の窓を開くプラグインがある)
let shownPartial = false;
function ready(win: any): boolean {
  const m = g('$gameMessage');
  // 訳した後に本文だけ差し替えて startMessage を呼ぶプラグイン (選択肢ヘルプ) があるので、入れた本文と比べる
  if (!m || m._hatoba === JSON.stringify(m._texts)) return true;
  const scroll = !!m.scrollMode?.();
  const key = messageKey(m);
  if (job?.key !== key) job = begin(m, key, scroll ? null : win, scroll);
  if (!job.done) return false;
  apply(win, m, job, scroll);
  m._hatoba = JSON.stringify(m._texts);
  shownPartial = job.shown;
  job = null;
  return true;
}

/** イベントのコマンドの文章を先読みする (ゲームが読んだデータだけ。アセットは走査しない)。 */
const sent = new Set<string>();
function prefetch(list: any[] | undefined, kind: Kind): void {
  if (!Array.isArray(list)) return;
  const items: { text: string; context?: string }[] = [];
  const push = (text: string, context?: string) => {
    const k = kind + '\u001f' + (context ?? '') + '\u001f' + text;   // マップの先読みに入っていても、実行するイベントの分は先に回す
    if (text && !sent.has(k)) { sent.add(k); items.push({ text, context }); }
  };
  for (let i = 0; i < list.length; i++) {
    const c = list[i];
    if (c?.code === 101 || c?.code === 105) {
      const lines: string[] = [];
      const next = c.code === 101 ? 401 : 405;
      while (list[i + 1]?.code === next) lines.push(String(list[++i].parameters?.[0] ?? ''));
      const s = source(lines, c.code === 101 ? String(c.parameters?.[4] ?? '') : '', c.code === 105);
      push(s.body, contextOf(s.name));
      push(s.name);
    } else if (c?.code === 102) {
      for (const ch of c.parameters?.[0] ?? []) push(plain(String(ch)));
    }
  }
  if (items.length) void translateBatch(items, () => {}, kind);
}

function wrapMethod(obj: any, name: string, make: (orig: Function) => Function): void {
  const orig = obj?.[name];
  if (typeof orig === 'function') obj[name] = make(orig);
}

function install(): void {
  translateUI();
  translatePictureImages();
  const WM = g('Window_Message').prototype;
  wrapMethod(WM, 'updateWait', orig => function (this: any) {
    return (job && !job.done) || orig.call(this);
  });
  wrapMethod(WM, 'startMessage', orig => function (this: any) {
    if (!ready(this)) return;
    const fast = shownPartial;
    shownPartial = false;
    orig.call(this);
    if (fast) this._showFast = true;   // 途中経過を見せたので、もう 1 文字ずつ送らない
  });
  wrapMethod(WM, 'startInput', orig => function (this: any) {
    if (g('$gameMessage')?.isChoice() && !ready(this)) return true;
    return orig.call(this);
  });
  wrapMethod(g('Window_ScrollText')?.prototype, 'startMessage', orig => function (this: any) {
    if (!ready(this)) return;
    orig.call(this);
  });
  wrapMethod(g('Game_Message')?.prototype, 'clear', orig => function (this: any) {
    orig.call(this);
    this._hatoba = false;
  });
  wrapMethod(g('Game_Interpreter')?.prototype, 'setup', orig => function (this: any, list: any[], ...rest: unknown[]) {
    const r = orig.call(this, list, ...rest);
    prefetch(list, 'prefetch');
    return r;
  });
  const DM = g('DataManager');
  wrapMethod(DM, 'onLoad', orig => function (this: any, object: any) {
    const r = orig.call(this, object);
    const name = [...DATABASE, '$dataMap'].find(n => object && g(n) === object);
    if (name) translateData(name, object);
    if (name === '$dataMap') {
      for (const e of object.events ?? []) for (const p of e?.pages ?? []) prefetch(p.list, 'data');
    }
    return r;
  });
  for (const n of DATABASE) if (g(n)) translateData(n, g(n));   // フックする前に読んだもの
  // セーブから読んだ主人公は、元の名前を持っている
  const GA = g('Game_Actor')?.prototype;
  for (const f of ['name', 'nickname']) {
    wrapMethod(GA, f, orig => function (this: any) {
      const n = orig.call(this);
      return actorNames.get(n) ?? n;
    });
  }
  // 説明は訳文の長さが変わるので、ヘルプの窓の幅で折り返す
  wrapMethod(g('Window_Help')?.prototype, 'setText', orig => function (this: any, text: string) {
    // 色・アイコンは目印にして折り返し (切らず、幅に数えない)、戻す。ほかの制御文字のある文は折り返さない
    if (typeof text === 'string' && text && !/\\(?![CI]\[\d+\])/i.test(text) && this.contents) {
      const width = this.contents.width - 8;
      text = text.split('\n').flatMap(p => { const m = mark(p); return wrap(m.text, width, measure(this)).map(l => unmark(l, m.codes)); }).join('\n');
    }
    return orig.call(this, text);
  });
}

/** プラグインが差し替えた後に包む (起動の場面が始まってから)。 */
export function translateRPGMaker(): void {
  if (!target) return;
  waitFor(() => {
    if (!g('SceneManager')?._scene || typeof g('Window_Message') !== 'function') return false;
    install();
    return true;
  }, 50, 1200);
}
