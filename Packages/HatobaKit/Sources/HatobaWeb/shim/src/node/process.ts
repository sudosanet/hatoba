// argv は常に空 (テストモードでの起動を防ぐ)。
import { boot, post } from '../bridge.ts';
import { EventEmitter } from 'events';

const HP = boot.process ?? {};

export const process: any = Object.assign(new EventEmitter(), {
  platform: HP.platform || 'darwin', arch: 'arm64', env: { ...HP.env },
  argv: [], execArgv: [],
  pid: 1, title: 'hatoba',
  version: 'v20.0.0', versions: { node: '20.0.0', nw: '0.121.0', chromium: '158.0.0.0', 'nw-flavor': 'normal' } as Record<string, string>,
  release: { name: 'node' },
  mainModule: { filename: HP.mainModule || boot.entry || '/index.html' },
  execPath: HP.execPath || '/',
  cwd: () => HP.cwd || '/', chdir() {},
  nextTick(fn: Function, ...a: unknown[]) { queueMicrotask(() => fn(...a)); },
  memoryUsage: () => ({ rss: 0, heapTotal: 0, heapUsed: 0, external: 0 }),
  hrtime(prev?: [number, number]) {
    const t = performance.now();
    let s = Math.floor(t / 1000), ns = Math.floor((t % 1000) * 1e6);
    if (prev) { s -= prev[0]; ns -= prev[1]; if (ns < 0) { s--; ns += 1e9; } }
    return [s, ns];
  },
  uptime: () => performance.now() / 1000,
  exit() { post({ type: 'window.close' }); },
  stdout: { write(s: string) { console.log(s); } },
  stderr: { write(s: string) { console.error(s); } },
});
