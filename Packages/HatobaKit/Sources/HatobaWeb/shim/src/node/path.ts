// Windows 向けのプラグイン用にバックスラッシュも区切りとして扱う。
import posix from 'path-browserify';
import { boot } from '../bridge.ts';

const slashes = (a: unknown) => (typeof a === 'string' ? a.replace(/\\/g, '/') : a);

export const path: Record<string, any> = { ...posix };
for (const [k, f] of Object.entries(posix)) {
  if (typeof f === 'function') path[k] = (...a: unknown[]) => (f as Function)(...a.map(slashes));
}
path.resolve = (...a: unknown[]) => posix.resolve(boot.process?.cwd || '/', ...(a.map(slashes) as string[]));
path.posix = path;
