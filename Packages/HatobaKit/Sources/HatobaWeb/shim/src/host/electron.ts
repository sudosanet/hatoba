// 仮想 FS の "/" は app.asar の中身。exe のフォルダも "/" に見せる (セーブは WritePolicy で exe の隣へ書く)。
import { W, noop, openExternal, post, setFullscreen } from '../bridge.ts';
import { modules } from '../modules.ts';
import { EventEmitter } from 'events';
import { fs } from '../node/fs.ts';
import { path } from '../node/path.ts';
import { process } from '../node/process.ts';

/** Tyrano はここから exe のフォルダを求める ($.getExePath)。どちらも "/" になる。 */
const appPath = () => (process.platform === 'win32' ? '\\resources\\app.asar' : '/Game.app/Contents/Resources/app.asar');

export function installElectron(): void {
  Object.assign(process, { type: 'renderer', __dirname: '/', resourcesPath: '/resources' });
  process.versions.electron = '22.0.0';

  const fse = modules['fs-extra'] as typeof fs;

  const ipcRenderer: any = new EventEmitter();
  ipcRenderer.sendSync = (channel: string) => {
    switch (channel) {
      case 'getProcess': return process;   // argv は空のまま
      case 'getAppPath': return appPath();
      case 'doubleCheck': return true;     // ウィンドウ単位で分かれているので二重起動は常に可
      default:
        console.warn('[hatoba] ipcRenderer.sendSync not supported: ' + channel);
        return null;
    }
  };
  ipcRenderer.send = (channel: string) => console.warn('[hatoba] ipcRenderer.send ignored: ' + channel);
  ipcRenderer.invoke = async (...args: [string]) => ipcRenderer.sendSync(...args);

  const shell = {
    openExternal: async (url: unknown) => openExternal(url),
    openPath: async () => '',
    showItemInFolder: noop,
  };
  const resize = (width: number, height: number) => post({ type: 'window.resize', width, height });
  const currentWindow = {
    setFullScreen: (v: unknown) => setFullscreen(!!v),
    isFullScreen: () => !!document.fullscreenElement,
    setSize: resize, setContentSize: resize,
    setTitle: (t: unknown) => { document.title = String(t); },   // ネイティブは WebPage.title を見る
    minimize: noop,   // しまう操作は SwiftUI に API が無い
    close: () => post({ type: 'window.close' }),
    setAlwaysOnTop: noop,   // 最前面固定はしない
    setPosition: noop, center: noop, focus: noop, setMenu: noop, setMenuBarVisibility: noop,
  };
  modules.electron = {
    ipcRenderer, shell,
    webFrame: { setZoomFactor: noop, setVisualZoomLevelLimits: noop },
    remote: {
      app: { getAppPath: appPath, getPath: () => '/', quit: () => post({ type: 'window.close' }), requestSingleInstanceLock: () => true },
      getCurrentWindow: () => currentWindow,
    },
  };
  W.studio_api = { fs: fse, path, shell, ipcRenderer };
}
