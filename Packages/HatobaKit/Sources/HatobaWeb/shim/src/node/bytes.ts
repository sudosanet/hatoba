import { Buffer } from 'buffer';

export { Buffer };

/** x-user-defined の応答は 1 文字 = 1 バイト (上位バイトは捨てる)。 */
export const fromBinaryString = (s: string) => Buffer.from(s, 'latin1');

export function toBuffer(data: unknown, enc?: string | null): Buffer {
  if (typeof data === 'string') return Buffer.from(data, (enc || 'utf8'));
  if (ArrayBuffer.isView(data)) return Buffer.from(data.buffer as ArrayBuffer, data.byteOffset, data.byteLength);
  if (data instanceof ArrayBuffer) return Buffer.from(data);
  return Buffer.from(String(data));
}
