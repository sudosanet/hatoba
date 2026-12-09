// シムの入口。document start でページより先に注入される。
import { W, boot, post } from './bridge.ts';
import { hookRPGMaker, hookTyrano, markElectron } from './hooks.ts';
import { installControl } from './control.ts';
import { installElectron } from './host/electron.ts';
import { installNwjs } from './host/nwjs.ts';
import { installModules } from './modules.ts';
import { translateRPGMaker } from './translate/rpgmaker.ts';
import { translateTyrano } from './translate/tyrano.ts';
import { upscaleRPGMaker, upscaleTyrano } from './upscale.ts';
import { allowAutoplay, forwardConsole, idleCallback, lenientGetImageData } from './page.ts';

forwardConsole();
// NW.js・Electron と違い WebPage は window.close() で閉じないので送る
W.close = () => post({ type: 'window.close' });
installModules();
allowAutoplay();
installControl();
lenientGetImageData();
idleCallback();
if (boot.host === 'electron') {
  installElectron();
  markElectron();
  hookTyrano();
  translateTyrano();
  upscaleTyrano();
} else {
  // NW.js は MV/MZ と古い Tyrano。どれもエンジンが出てくるのを待つので、出てきた方だけが動く
  installNwjs();
  hookRPGMaker();
  hookTyrano();
  translateRPGMaker();
  translateTyrano();
  upscaleRPGMaker();
  upscaleTyrano();
}
