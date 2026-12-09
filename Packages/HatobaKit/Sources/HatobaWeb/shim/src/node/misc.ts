import { saveDirectory } from '../bridge.ts';
import { EventEmitter } from 'events';
import { process } from './process.ts';

// child_process は常に無効 (テストモード専用処理の暴発防止。find -delete を実行するプラグインがある)
function blocked(kind: string, cmd: unknown): Error {
  console.warn(`[hatoba] child_process.${kind} blocked: ${cmd}`);
  return new Error('child_process is not available');
}
function failLater(err: Error, args: unknown[]) {
  const cb = args.findLast(a => typeof a === 'function') as Function | undefined;
  if (cb) setTimeout(() => cb(err, '', ''), 0);
  return new EventEmitter();
}
export const child_process = {
  exec: (cmd: string, ...rest: unknown[]) => failLater(blocked('exec', cmd), rest),
  execFile: (cmd: string, ...rest: unknown[]) => failLater(blocked('execFile', cmd), rest),
  execSync(cmd: string): never { throw blocked('execSync', cmd); },
  execFileSync(cmd: string): never { throw blocked('execFileSync', cmd); },
  spawn(cmd: string) { blocked('spawn', cmd); return new EventEmitter(); },
  spawnSync: (cmd: string) => ({ error: blocked('spawnSync', cmd), status: null, stdout: '', stderr: '' }),
  fork(cmd: string) { blocked('fork', cmd); return new EventEmitter(); },
};

export const os = {
  platform: () => process.platform, type: () => 'Darwin', arch: () => process.arch,
  homedir: () => saveDirectory, tmpdir: () => saveDirectory, hostname: () => 'localhost',
  EOL: '\n', release: () => '', cpus: () => [], totalmem: () => 0, freemem: () => 0,
  networkInterfaces: () => ({}), userInfo: () => ({ username: 'player', homedir: saveDirectory }),
};

export const util = {
  inherits(c: any, p: any) { Object.setPrototypeOf(c.prototype, p.prototype); c.super_ = p; },
  format(f: unknown, ...args: unknown[]): string {
    const s = String(f).replace(/%[sdifjo%]/g, m => {
      if (m === '%%') return '%';
      if (!args.length) return m;
      const a = args.shift();
      if (m === '%j' || m === '%o') return JSON.stringify(a);
      if (m === '%d' || m === '%i') return String(parseInt(String(a), 10));
      if (m === '%f') return String(parseFloat(String(a)));
      return String(a);
    });
    return args.length ? s + ' ' + args.map(String).join(' ') : s;
  },
  promisify: (fn: Function) => function (this: unknown, ...args: unknown[]) {
    return new Promise((res, rej) => fn.apply(this, [...args, (e: unknown, v: unknown) => (e ? rej(e) : res(v))]));
  },
  isArray: Array.isArray,
  inspect(o: unknown) { try { return JSON.stringify(o); } catch { return String(o); } },
};
