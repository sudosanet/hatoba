// ゲームに同梱された JS (例: www/js/libs/*.js、node_modules) を Node と同じ CommonJS の形で読む。
import { fs } from './fs.ts';
import { path } from './path.ts';
import { process } from './process.ts';

type Module = { id: string; filename: string; loaded: boolean; exports: any; paths: string[] };
type Require = ((name: string) => unknown) & { cache: Record<string, Module>; resolve: (name: string) => string };

const cache: Record<string, Module> = {};

const isFile = (p: string) => { try { return fs.statSync(p).isFile(); } catch { return false; } };
const isDir = (p: string) => { try { return fs.statSync(p).isDirectory(); } catch { return false; } };

function asFile(p: string): string | null {
  for (const c of [p, p + '.js', p + '.json']) if (isFile(c)) return c;
  if (!isDir(p)) return null;
  try {
    const main = JSON.parse(fs.readFileSync(path.join(p, 'package.json'), 'utf8')).main;
    if (main) { const m = asFile(path.join(p, main)); if (m) return m; }
  } catch { /* package.json なし */ }
  return isFile(path.join(p, 'index.js')) ? path.join(p, 'index.js') : null;
}

export function resolveFile(name: string, fromDir: string): string | null {
  name = name.replace(/\\/g, '/');
  if (/^(\/|\.\.?(\/|$))/.test(name)) return asFile(path.resolve(fromDir, name));
  if (/^[a-zA-Z]:\//.test(name)) return null;   // Windows の絶対パスはゲームの外
  for (let dir = fromDir; ; dir = path.dirname(dir)) {
    const hit = asFile(path.join(dir, 'node_modules', name));
    if (hit) return hit;
    if (dir === '/') return null;
  }
}

export function makeRequire(fromDir: string, builtin: (name: string) => unknown): Require {
  const req = ((name: string) => {
    const b = builtin(name);
    if (b !== undefined) return b;
    const file = resolveFile(String(name), fromDir);
    if (!file) {
      const e: any = new Error(`Cannot find module '${name}'`);
      e.code = 'MODULE_NOT_FOUND';
      throw e;
    }
    return load(file, builtin);
  }) as Require;
  req.cache = cache;
  req.resolve = (name: string) => (builtin(name) !== undefined ? name : resolveFile(name, fromDir) ?? name);
  return req;
}

function load(file: string, builtin: (name: string) => unknown): unknown {
  const hit = cache[file];
  if (hit) return hit.exports;
  const dir = path.dirname(file);
  const m: Module = { id: file, filename: file, loaded: false, exports: {}, paths: [] };
  cache[file] = m;   // 循環参照は途中の exports を返す (Node と同じ)
  try {
    const text: string = fs.readFileSync(file, 'utf8');
    if (file.endsWith('.json')) {
      m.exports = JSON.parse(text);
    } else {
      const src = text.replace(/^#!.*/, '');
      const fn = new Function('exports', 'require', 'module', '__filename', '__dirname',
        `${src}\n//# sourceURL=${location.origin}${encodeURI(file)}`);
      fn.call(m.exports, m.exports, makeRequire(dir, builtin), m, file, dir);
    }
  } catch (e) {
    delete cache[file];
    throw e;
  }
  m.loaded = true;
  return m.exports;
}

/** ページの require の基準。NW.js と同じく main の HTML の場所。 */
export const pageDirectory = () => path.dirname(process.mainModule.filename);
