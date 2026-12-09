import { W, boot, noop, openExternal, post, saveDirectory, setFullscreen } from '../bridge.ts';
import { modules } from '../modules.ts';
import { EventEmitter } from 'events';

function makeWindow() {
  const win: any = new EventEmitter();
  const resizeTo = (width: number, height: number) => post({ type: 'window.resize', width, height });
  Object.defineProperties(win, {
    title: { get: () => document.title, set(t) { document.title = String(t); } },   // ネイティブは WebPage.title を見る
    x: { get: () => screenX, set: noop },
    y: { get: () => screenY, set: noop },
    width: { get: () => outerWidth, set: (w: number) => resizeTo(w, outerHeight) },
    height: { get: () => outerHeight, set: (h: number) => resizeTo(outerWidth, h) },
    isFullscreen: { get: () => !!document.fullscreenElement },
  });
  return Object.assign(win, {
    menu: null, window, zoomLevel: 0,
    close: () => post({ type: 'window.close' }),
    reload: () => location.reload(), reloadIgnoringCache: () => location.reload(), reloadDev: () => location.reload(),
    resizeTo, resizeBy: (w: number, h: number) => resizeTo(outerWidth + w, outerHeight + h),
    enterFullscreen: () => setFullscreen(true), leaveFullscreen: () => setFullscreen(false),
    toggleFullscreen: () => setFullscreen(!document.fullscreenElement),
    isDevToolsOpen: () => false,
    capturePage: (cb: unknown) => { if (typeof cb === 'function') setTimeout(() => cb(''), 0); },
    get: () => win,
    // 移動と最前面固定はユーザーの作業を妨げるので受け付けない。しまう操作は SwiftUI に API が無い
    ...Object.fromEntries(['focus', 'blur', 'show', 'hide', 'showDevTools', 'closeDevTools', 'moveTo', 'moveBy', 'setPosition',
      'toggleKioskMode', 'enterKioskMode', 'leaveKioskMode', 'setAlwaysOnTop', 'setVisibleOnAllWorkspaces', 'setResizable',
      'setMinimumSize', 'setMaximumSize', 'setShowInTaskbar', 'requestAttention', 'setProgressBar', 'setBadgeLabel',
      'maximize', 'unmaximize', 'restore', 'minimize'].map(n => [n, noop])),
  });
}

class Menu {
  type?: string; items: unknown[] = [];
  constructor(opts?: { type?: string }) { this.type = opts?.type; }
  append(i: unknown) { this.items.push(i); }
  insert(i: unknown, idx: number) { this.items.splice(idx, 0, i); }
  remove = noop; removeAt = noop; popup = noop; createMacBuiltin = noop;
}
class MenuItem { constructor(opts: object) { Object.assign(this, opts); } }
class Shortcut extends EventEmitter { key?: string; constructor(opts?: { key?: string }) { super(); this.key = opts?.key; } }

export function installNwjs(): void {
  const win = makeWindow();
  let clipText = '';
  const clipboard = {
    get: () => clipText,
    set(t: unknown) { clipText = String(t); navigator.clipboard?.writeText(clipText).catch(() => { /* 権限がなければ内部だけ */ }); },
    clear() { clipText = ''; },
  };
  const app = Object.assign(new EventEmitter(), {
    argv: [], fullArgv: [], filteredArgv: [],   // 常に空 (テストモードでの起動を防ぐ)
    dataPath: saveDirectory,
    manifest: boot.manifest ?? {},
    quit: () => post({ type: 'window.close' }),   // このゲームのウィンドウだけ閉じる
    closeAllWindows: () => post({ type: 'window.close' }),
    clearCache: noop, crashBrowser: noop, crashRenderer: noop, registerGlobalHotKey: noop, unregisterGlobalHotKey: noop, setProxyConfig: noop,
    getProxyForURL: () => 'DIRECT',
  });
  const nw = {
    App: app,
    Window: { get: () => win, open: () => win },
    Menu, MenuItem, Shortcut,
    Clipboard: { get: () => clipboard },
    Shell: { openExternal, openItem: noop, showItemInFolder: noop },
    Screen: { Init: noop, screens: [], on: noop, removeListener: noop },
  };
  modules['nw.gui'] = nw;
  W.nw = nw;
}
