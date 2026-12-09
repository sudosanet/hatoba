// createHash は /__native/hash (CryptoKit)、乱数は Web Crypto。
import { request } from '../bridge.ts';
import { Buffer, fromBinaryString, toBuffer } from './bytes.ts';

const webCrypto = globalThis.crypto;

class Hash {
  private chunks: Buffer[] = [];
  private readonly alg: string;
  constructor(alg: string) { this.alg = alg; }
  update(data: unknown, enc?: string) { this.chunks.push(toBuffer(data, enc)); return this; }
  digest(enc?: string) {
    const x = request('POST', '/__native/hash?alg=' + encodeURIComponent(this.alg), Buffer.concat(this.chunks), true, this.alg, 'digest');
    const out = fromBinaryString(x.responseText);
    return enc ? out.toString(enc) : out;
  }
  copy() { const h = new Hash(this.alg); h.chunks = this.chunks.slice(); return h; }
}

function randomBytes(n: number, cb?: (e: null, b: Buffer) => void) {
  const b = Buffer.alloc(n);
  // getRandomValues は 1 回 64KiB まで
  for (let i = 0; i < n; i += 65536) webCrypto.getRandomValues(b.subarray(i, Math.min(n, i + 65536)));
  if (typeof cb === 'function') { setTimeout(() => cb(null, b), 0); return undefined; }
  return b;
}

export const crypto = {
  createHash: (alg: string) => new Hash(String(alg).toLowerCase().replace(/-/g, '')),
  getHashes: () => ['md5', 'sha1', 'sha256', 'sha384', 'sha512'],
  randomBytes,
  randomUUID: () => webCrypto.randomUUID(),   // hatoba:// は安全なコンテキスト
  randomInt(a: number, b?: number) {
    const [lo, hi] = b === undefined ? [0, a] : [a, b];
    return lo + (webCrypto.getRandomValues(new Uint32Array(1))[0] % (hi - lo));
  },
  getRandomValues: <T extends ArrayBufferView | null>(arr: T) => webCrypto.getRandomValues(arr as any) as T,
  webcrypto: webCrypto,
};
