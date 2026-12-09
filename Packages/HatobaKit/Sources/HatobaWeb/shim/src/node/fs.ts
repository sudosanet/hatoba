// 同期版は /__fs/<op> への同期 XHR。コールバック版と promises 版は同期版を後で呼ぶ。
import { makeError, request } from '../bridge.ts';
import { Buffer, fromBinaryString, toBuffer } from './bytes.ts';
import { EventEmitter } from 'events';
import { path } from './path.ts';

type Opts = string | { encoding?: string | null; recursive?: boolean } | undefined;
const encodingOf = (opts: Opts) => (typeof opts === 'string' ? opts : opts?.encoding) || null;

function call(method: string, op: string, p: unknown, body: XMLHttpRequestBodyInit | null = null, binary = false, extra = ''): XMLHttpRequest {
  const vp = path.resolve(String(p));
  return request(method, `/__fs/${op}?p=${encodeURIComponent(vp)}${extra ? '&' + extra : ''}`, body, binary, String(p), op);
}

function statObj(j: { size: number; mtime: number; dir?: boolean }) {
  const d = new Date(j.mtime);
  return {
    size: j.size, mtime: d, mtimeMs: j.mtime, ctime: d, ctimeMs: j.mtime, atime: d, atimeMs: j.mtime, birthtime: d, birthtimeMs: j.mtime,
    mode: j.dir ? 0o40755 : 0o100644,
    isFile: () => !j.dir, isDirectory: () => !!j.dir, isSymbolicLink: () => false,
  };
}

export const fs: Record<string, any> = {
  existsSync(p: string) { try { return call('GET', 'exists', p).responseText === '1'; } catch { return false; } },
  readFileSync(p: string, opts?: Opts) {
    const b = fromBinaryString(call('GET', 'read', p, null, true).responseText);
    const enc = encodingOf(opts);
    return enc ? b.toString(enc) : b;
  },
  writeFileSync(p: string, data: unknown, opts?: Opts) { call('POST', 'write', p, toBuffer(data, encodingOf(opts))); },
  appendFileSync(p: string, data: unknown, opts?: Opts) {
    const prev: Buffer = fs.existsSync(p) ? fs.readFileSync(p) : Buffer.alloc(0);
    fs.writeFileSync(p, Buffer.concat([prev, toBuffer(data, encodingOf(opts))]));
  },
  mkdirSync(p: string, opts?: Opts) { call('POST', 'mkdir', p, null, false, typeof opts === 'object' && opts?.recursive ? 'recursive=1' : ''); },
  unlinkSync(p: string) { call('POST', 'unlink', p); },
  rmdirSync(p: string) { call('POST', 'unlink', p); },
  renameSync(a: string, b: string) { call('POST', 'rename', a, null, false, 'to=' + encodeURIComponent(path.resolve(String(b)))); },
  copyFileSync(a: string, b: string) { fs.writeFileSync(b, fs.readFileSync(a)); },
  readdirSync(p: string) { return JSON.parse(call('GET', 'readdir', p).responseText); },
  statSync(p: string) { return statObj(JSON.parse(call('GET', 'stat', p).responseText)); },
  lstatSync(p: string) { return fs.statSync(p); },
  accessSync(p: string) { if (!fs.existsSync(p)) throw makeError('ENOENT', p, 'access'); },
  constants: { F_OK: 0, R_OK: 4, W_OK: 2, X_OK: 1 },
};

// ファイル記述子は書き込み用だけ (エラーログを追記するプラグインがある)。書くたびにブリッジを通す
const fds = new Map<number, string>();
let nextFd = 3;
Object.assign(fs, {
  openSync(p: string, flags: string = 'r') {
    const f = String(flags);
    if (f.startsWith('w')) fs.writeFileSync(p, '');
    else if (f.startsWith('a')) { if (!fs.existsSync(p)) fs.writeFileSync(p, ''); }
    else fs.accessSync(p);
    fds.set(nextFd, p);
    return nextFd++;
  },
  // ponytail: 書くたびにファイル全体を読んで書き直す (n 回で O(n²))。ログなら足りる、大きくなるなら追記の op を足す
  writeSync(fd: number, data: unknown, ...rest: unknown[]) {
    const p = fds.get(fd);
    if (p === undefined) throw makeError('EBADF', String(fd), 'write');
    let b: Uint8Array = toBuffer(data, typeof rest[1] === 'string' ? rest[1] : null);
    if (typeof data !== 'string') {   // (fd, buffer, offset, length)
      const off = Number(rest[0]) || 0;
      b = b.subarray(off, typeof rest[1] === 'number' ? off + rest[1] : undefined);
    }
    fs.appendFileSync(p, b);
    return b.length;
  },
  closeSync(fd: number) { if (!fds.delete(fd)) throw makeError('EBADF', String(fd), 'close'); },
  rmSync(p: string, opts?: { recursive?: boolean; force?: boolean }) {
    if (!fs.existsSync(p)) { if (opts?.force) return; throw makeError('ENOENT', p, 'rm'); }
    if (fs.statSync(p).isDirectory()) {
      if (!opts?.recursive) throw makeError('EISDIR', p, 'rm');
      for (const n of fs.readdirSync(p)) fs.rmSync(path.join(p, n), opts);
    }
    fs.unlinkSync(p);
  },
  cpSync(a: string, b: string, opts?: { recursive?: boolean }) {
    if (!fs.statSync(a).isDirectory()) return fs.copyFileSync(a, b);
    if (!opts?.recursive) throw makeError('EISDIR', a, 'cp');
    fs.mkdirSync(b, { recursive: true });
    for (const n of fs.readdirSync(a)) fs.cpSync(path.join(a, n), path.join(b, n), opts);
  },
  // ストリームは 1 回で全部読み書きする (ゲームはファイルのコピーにしか使っていない)
  createReadStream(p: string, opts?: Opts) {
    const s: any = new EventEmitter();
    s.path = p;
    s.pipe = (dest: any) => { s.on('data', (c: unknown) => dest.write(c)); s.on('end', () => dest.end()); return dest; };
    setTimeout(() => {
      let data;
      try { data = fs.readFileSync(p, opts); } catch (e) { s.emit('error', e); return; }
      s.emit('open'); s.emit('ready'); s.emit('data', data); s.emit('end'); s.emit('close');
    }, 0);
    return s;
  },
  createWriteStream(p: string, opts?: { flags?: string }) {
    const s: any = new EventEmitter();
    const chunks: Buffer[] = [];
    s.path = p;
    s.write = (c: unknown, enc?: unknown) => { chunks.push(toBuffer(c, typeof enc === 'string' ? enc : null)); return true; };
    s.end = (c?: unknown) => {
      if (c != null && typeof c !== 'function') s.write(c);
      setTimeout(() => {
        try { (opts?.flags?.startsWith('a') ? fs.appendFileSync : fs.writeFileSync)(p, Buffer.concat(chunks)); }
        catch (e) { s.emit('error', e); return; }
        s.emit('finish'); s.emit('close');
      }, 0);
      return s;
    };
    return s;
  },
});

const ASYNC = ['readFile', 'writeFile', 'appendFile', 'mkdir', 'unlink', 'rmdir', 'rename', 'copyFile', 'readdir', 'stat', 'lstat', 'access',
  'open', 'write', 'close', 'rm', 'cp'];
fs.promises = {};
for (const name of ASYNC) {
  const sync = (args: unknown[]) => fs[name + 'Sync'](...args);
  fs[name] = (...args: unknown[]) => {
    const cb = typeof args[args.length - 1] === 'function' ? args.pop() as Function : () => {};
    setTimeout(() => {
      let r;
      try { r = sync(args); } catch (e) { cb(e); return; }
      cb(null, r);
    }, 0);
  };
  fs.promises[name] = (...args: unknown[]) => new Promise((res, rej) => { try { res(sync(args)); } catch (e) { rej(e); } });
}
fs.exists = (p: string, cb: (v: boolean) => void) => { setTimeout(() => cb(fs.existsSync(p)), 0); };
