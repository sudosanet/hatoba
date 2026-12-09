// アプリのメニューから変える表示と音 (bridge.md §7)。ゲームの F5 で読み直しても保つよう sessionStorage に置く。
import { W } from './bridge.ts';

interface State { muted: boolean; pixelated: boolean }
const KEY = '__hatoba.control';

export function installControl(): void {
  let state: State = { muted: false, pixelated: false };
  try { state = { ...state, ...JSON.parse(sessionStorage.getItem(KEY) ?? '{}') }; } catch { /* 既定のまま */ }

  // 消音: 各 AudioContext の出口に音量 0 の GainNode を挟む。メディアを止めると MV の動画が終わらず進まなくなるので止めない
  const masters = new Map<BaseAudioContext, GainNode>();
  const proto = AudioNode.prototype as any;
  const connect = proto.connect, disconnect = proto.disconnect;
  const route = (self: AudioNode, d: unknown) => {
    if (!(d instanceof AudioDestinationNode)) return d;
    let g = masters.get(d.context);
    if (!g) {
      g = d.context.createGain();
      g.gain.value = state.muted ? 0 : 1;
      masters.set(d.context, g);
      connect.call(g, d);
    }
    return self === g ? d : g;
  };
  proto.connect = function (this: AudioNode, d: unknown, ...rest: unknown[]) { return connect.call(this, route(this, d), ...rest); };
  proto.disconnect = function (this: AudioNode, ...args: unknown[]) {
    if (args.length) args[0] = route(this, args[0]);
    return disconnect.apply(this, args);
  };
  // <audio>・<video> は再生のたびに合わせる。ゲームが自分で消音したものは触らない
  const silenced = new WeakSet<HTMLMediaElement>();
  const applyMedia = (m: HTMLMediaElement) => {
    if (state.muted && !m.muted) { m.muted = true; silenced.add(m); }
    else if (!state.muted && silenced.has(m)) { m.muted = false; silenced.delete(m); }
  };
  const play = HTMLMediaElement.prototype.play;
  HTMLMediaElement.prototype.play = function (this: HTMLMediaElement) { applyMedia(this); return play.call(this); };

  // ドット優先: 拡大を最近傍にする
  let style: HTMLStyleElement | undefined;
  const applyStyle = () => {
    if (!state.pixelated) { style?.remove(); return; }
    const root = document.documentElement;
    if (!root) { document.addEventListener('DOMContentLoaded', applyStyle, { once: true }); return; }
    style ??= Object.assign(document.createElement('style'), { textContent: 'canvas,img,video{image-rendering:pixelated}' });
    if (!style.isConnected) root.appendChild(style);
  };

  const apply = () => {
    for (const g of masters.values()) g.gain.value = state.muted ? 0 : 1;
    document.querySelectorAll('audio,video').forEach(m => applyMedia(m as HTMLMediaElement));
    applyStyle();
  };
  W.__hatobaControl = {
    set(next: Partial<State>) {
      state = { ...state, ...next };
      try { sessionStorage.setItem(KEY, JSON.stringify(state)); } catch { /* 読み直すと戻る */ }
      apply();
    },
    get: () => ({ ...state }),
  };
  applyStyle();
}
