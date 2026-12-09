// 展開手順は Jørgen Ibsen の depack.c (aPLib) と同じ。コードは独自に書いた。

import Foundation

enum APLib {
    /// `out` 全体が `limit` を超えたら壊れているとみなす。"AP32" ヘッダーは読み飛ばす。
    static func decompress(_ src: Data, into out: inout [UInt8], limit: Int) throws(GameFSError) {
        let s = [UInt8](src)
        var i = 0
        if s.count >= 8, s.starts(with: Array("AP32".utf8)) {
            i = Int(s[4]) | Int(s[5]) << 8 | Int(s[6]) << 16 | Int(s[7]) << 24
        }
        let base = out.count
        var tag = 0, bits = 0
        func byte() throws(GameFSError) -> Int {
            guard i < s.count else { throw .corrupt("aplib: truncated") }
            defer { i += 1 }
            return Int(s[i])
        }
        func bit() throws(GameFSError) -> Int {
            if bits == 0 { tag = try byte(); bits = 8 }
            bits -= 1
            return (tag >> bits) & 1
        }
        func gamma() throws(GameFSError) -> Int {
            var v = 1
            repeat {
                v = (v << 1) + (try bit())
                guard v < 1 << 30 else { throw .corrupt("aplib: bad gamma") }
            } while try bit() == 1
            return v
        }
        func copy(_ offs: Int, _ len: Int) throws(GameFSError) {
            guard offs > 0, offs <= out.count - base, out.count + len <= limit else { throw .corrupt("aplib: bad match") }
            for _ in 0..<len { out.append(out[out.count - offs]) }
        }
        func literal(_ b: UInt8) throws(GameFSError) {
            guard out.count < limit else { throw .corrupt("aplib: output too large") }
            out.append(b)
        }

        try literal(UInt8(try byte()))
        var lastWasMatch = false
        var r0 = 0
        while true {
            if try bit() == 0 {                       // 0: リテラル
                try literal(UInt8(try byte()))
                lastWasMatch = false
            } else if try bit() == 0 {                // 10: 長い一致 (または直前のオフセットの再利用)
                var offs = try gamma()
                if !lastWasMatch && offs == 2 {
                    try copy(r0, try gamma())
                } else {
                    offs -= lastWasMatch ? 2 : 3
                    offs = (offs << 8) + (try byte())
                    var len = try gamma()
                    if offs >= 32000 { len += 1 }
                    if offs >= 1280 { len += 1 }
                    if offs < 128 { len += 2 }
                    try copy(offs, len)
                    r0 = offs
                }
                lastWasMatch = true
            } else if try bit() == 0 {                // 110: 短い一致 (offs 0 で終端)
                let b = try byte()
                let offs = b >> 1
                if offs == 0 { return }
                try copy(offs, 2 + (b & 1))
                r0 = offs
                lastWasMatch = true
            } else {                                  // 111: 4 ビットのオフセットから 1 バイト (0 なら 0x00)
                var offs = 0
                for _ in 0..<4 { offs = (offs << 1) + (try bit()) }
                if offs == 0 { try literal(0) } else { try copy(offs, 1) }
                lastWasMatch = false
            }
        }
    }
}
