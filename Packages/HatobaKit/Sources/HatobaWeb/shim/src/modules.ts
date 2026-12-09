import { W } from './bridge.ts';
import * as buffer from 'buffer';
import { crypto } from './node/crypto.ts';
import { EventEmitter } from 'events';
import { fs } from './node/fs.ts';
import { child_process, os, util } from './node/misc.ts';
import { path } from './node/path.ts';
import { process } from './node/process.ts';
import { makeRequire, pageDirectory } from './node/loader.ts';

const url = {
  URL, URLSearchParams,
  parse(u: string) {
    const x = new URL(u, 'file:///');
    return { href: x.href, protocol: x.protocol, host: x.host, hostname: x.hostname, port: x.port, pathname: x.pathname,
      search: x.search, query: x.search.slice(1), hash: x.hash, path: x.pathname + x.search };
  },
  format: (u: URL | { href?: string }) => (u instanceof URL ? u.href : u.href ?? ''),
  fileURLToPath: (u: string | URL) => decodeURIComponent(new URL(String(u)).pathname),
  pathToFileURL: (p: string) => new URL('file://' + encodeURI(path.resolve(p))),
};

/** Electron 版と NW.js 版の Tyrano が使う分だけ。ゲームに入っている本物は Node の組み込みに頼るので使わない。 */
const mkdirs = (p: string) => fs.mkdirSync(p, { recursive: true });
const fse = {
  ...fs,
  pathExistsSync: fs.existsSync,
  ensureDirSync: mkdirs,
  mkdirsSync: mkdirs,
  outputFileSync: (p: string, d: unknown, o?: unknown) => {
    if (!fs.existsSync(path.dirname(p))) mkdirs(path.dirname(p));   // "/" は書き込み範囲外なので mkdir しない
    fs.writeFileSync(p, d, o);
  },
  readJsonSync: (p: string) => JSON.parse(fs.readFileSync(p, 'utf8')),
  writeJsonSync: (p: string, o: unknown) => fs.writeFileSync(p, JSON.stringify(o)),
  removeSync: (p: string) => fs.rmSync(p, { recursive: true, force: true }),
  copySync: (a: string, b: string) => fs.cpSync(a, b, { recursive: true }),
};

export const modules: Record<string, unknown> = {
  'fs-extra': fse, fs, 'fs/promises': fs.promises, path, os, child_process, events: EventEmitter, util, process, crypto, buffer, url,
};

const builtin = (name: string): unknown => {
  name = String(name).replace(/^node:/, '');
  return Object.hasOwn(modules, name) ? modules[name] : undefined;
};

export const require = makeRequire(pageDirectory(), builtin);

export function installModules(): void {
  W.require = require;
  W.process = process;
  W.global = window;
  W.Buffer = buffer.Buffer;
}
