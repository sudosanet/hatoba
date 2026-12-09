// evbunpack v0.2.6 (mos9527, Apache-2.0, https://github.com/mos9527/evbunpack) の移植。変更点: pread + 境界検査で exe 内から直接読む。

import Foundation

/// EVB 梱包 exe の中を読む FS。ルートは `%DEFAULT FOLDER%` の中身、他の最上位ノードは名前のまま置く。
struct EnigmaVBFS: IndexedFileSystem {
    struct Entry: Sendable {
        var offset: UInt64
        var size: UInt64
        var stored: UInt64
        /// 元サイズ ≠ 格納サイズなら aPLib のチャンク列 (evbunpack と同じ)。
        var compressed: Bool { size != stored }
    }

    static let magic = Data("EVB\0".utf8)
    static let defaultFolder = "%DEFAULT FOLDER%"
    /// 壊れた値で巨大な確保をしないための上限。
    static let maxTableSize = 64 << 20

    let index: PathIndex<Entry>
    private let file: ReadOnlyFile

    init(url: URL, magicOffset: UInt64) throws(GameFSError) {
        let file = try ReadOnlyFile(url)
        guard magicOffset < file.size else { throw .corrupt("evb: magic offset out of file") }
        self.file = file
        do {
            index = try Self.parseStandard(file, magicOffset)
        } catch {
            // 標準形式が読めなければ旧形式を試す。
            guard let legacy = try? Self.parseLegacy(file, magicOffset) else { throw error }
            index = legacy
        }
    }

    func size(of e: Entry, at _: VirtualPath) -> UInt64? { e.size }

    func read(_ path: VirtualPath, range: Range<UInt64>?) throws(GameFSError) -> Data {
        let e = try fileEntry(path).entry
        if e.compressed {
            // ponytail: 範囲読みでも毎回全体を展開する。圧縮ありで重ければチャンク単位展開かキャッシュを足す。
            return try decompress(e).slice(range)
        }
        return try file.read(base: e.offset, length: e.size, range: range)
    }

    // MARK: 圧縮

    /// 壊れた / 悪意のあるエントリで巨大な確保をしないための上限。
    static let maxExpandedSize = 512 << 20
    static let maxChunkSize = 64 << 20

    /// [ブロック長 u32][u32][表][aPLib チャンク…]。表は 12 バイトごとに [チャンク長][元の長さ][u32] (最後だけ 4 バイト)。
    private func decompress(_ e: Entry) throws(GameFSError) -> Data {
        guard e.size <= UInt64(Self.maxExpandedSize), e.stored <= 2 * UInt64(Self.maxExpandedSize) else {
            throw .corrupt("evb: compressed entry too large")
        }
        let blockSize = Int(try file.read(at: e.offset, count: 8).readLE(UInt32.self, at: 0))
        guard blockSize >= 12, UInt64(blockSize) <= e.stored else { throw .corrupt("evb: bad chunk block size") }
        let starts = Array(stride(from: 8, to: blockSize - 3, by: 12))
        guard e.size <= UInt64(starts.count) * UInt64(Self.maxChunkSize) else { throw .corrupt("evb: declared size exceeds chunks") }

        let raw = try file.read(at: e.offset, count: Int(e.stored))
        let size = Int(e.size)
        var out = [UInt8]()
        out.reserveCapacity(size)
        var pos = blockSize
        for t in starts where pos < raw.count {
            let len = Int(raw.readLE(UInt32.self, at: t))
            guard len > 0 else { throw .corrupt("evb: bad chunk length") }
            let declared = t + 8 <= blockSize ? Int(raw.readLE(UInt32.self, at: t + 4)) : Self.maxChunkSize
            let limit = out.count + min(declared, Self.maxChunkSize, size - out.count)
            let end = min(pos + len, raw.count)
            try APLib.decompress(raw[(raw.startIndex + pos)..<(raw.startIndex + end)], into: &out, limit: limit)
            pos = end
        }
        guard pos >= raw.count else { throw .corrupt("evb: chunk table exhausted") }
        guard out.count == size else { throw .corrupt("evb: decompressed size mismatch") }
        return Data(out)
    }

    // MARK: ファイル表

    static let typeFile: UInt8 = 2
    static let typeFolder: UInt8 = 3

    /// フォルダは `entry` が nil で、`count` が子の数。
    typealias Item = (count: Int, name: String, entry: Entry?)

    /// 標準形式 (EVB 9.x 以降)。[EVB\0 + 60][main: size u32, 8, count u32]、ノードは magic+79 から、データは magic+68+size から木の順に連結。
    private static func parseStandard(_ f: ReadOnlyFile, _ m: UInt64) throws(GameFSError) -> PathIndex<Entry> {
        let head = try f.read(at: m, count: 80)
        guard head.prefix(4) == magic else { throw .corrupt("evb: bad pack header") }
        let mainSize = Int(head.readLE(UInt32.self, at: 64))
        guard mainSize >= 11, mainSize <= maxTableSize else { throw .corrupt("evb: bad table size") }
        let table = try f.read(at: m + 79, count: mainSize - 11)
        var p = 0
        var data = m + 68 + UInt64(mainSize)
        return try buildIndex(top: Int(head.readLE(UInt32.self, at: 76)), fileSize: f.size) { () throws(GameFSError) -> Item in
            let (count, name, type, end) = try parseNamed(table, at: p)
            switch type {
            case typeFolder:
                p = end + 25
                guard p <= table.count else { throw .corrupt("evb: truncated folder node") }
                return (count, name, nil)
            case typeFile:
                p = end + 53
                guard p <= table.count else { throw .corrupt("evb: truncated file node") }
                let e = Entry(offset: data, size: UInt64(table.readLE(UInt32.self, at: end + 2)),
                              stored: UInt64(table.readLE(UInt32.self, at: end + 49)))
                data += e.stored
                return (0, name, e)
            default:
                throw .corrupt("evb: unknown node type \(type)")
            }
        }
    }

    /// 旧形式 (EVB 7.80 など)。magic+64 からノード (長さ size+4) が並び、データはノードの直後。
    /// ponytail: ノードごとに pread 2 回。ネットワークドライブで遅ければ先読みバッファを足す。
    private static func parseLegacy(_ f: ReadOnlyFile, _ m: UInt64) throws(GameFSError) -> PathIndex<Entry> {
        guard try f.read(at: m, count: 4) == magic else { throw .corrupt("evb: bad pack header") }
        var pos = m + 64
        func next() throws(GameFSError) -> (count: Int, name: String, type: UInt8, body: Data) {
            let len = Int(try f.read(at: pos, count: 4).readLE(UInt32.self, at: 0)) + 4
            guard len >= 19, len <= 1 << 16 else { throw .corrupt("evb: bad legacy node size") }
            let body = try f.read(at: pos, count: len)
            let (count, name, type, _) = try parseNamed(body, at: 0)
            pos += UInt64(len)
            return (count, name, type, body)
        }
        let main = try next()
        guard main.type == 0 else { throw .corrupt("evb: legacy main node missing") }
        return try buildIndex(top: main.count, fileSize: f.size) { () throws(GameFSError) -> Item in
            let n = try next()
            switch n.type {
            case typeFolder:
                return (n.count, n.name, nil)
            case typeFile:
                guard n.body.count >= 19 + 49 else { throw .corrupt("evb: short legacy file node") }
                let o = n.body.count - 49
                let e = Entry(offset: pos, size: UInt64(n.body.readLE(UInt32.self, at: o + 2)),
                              stored: UInt64(n.body.readLE(UInt32.self, at: o + 41)))
                pos += e.stored
                return (0, n.name, e)
            default:
                throw .corrupt("evb: unknown legacy node type \(n.type)")
            }
        }
    }

    /// [u32][8][objects_count u32][UTF-16LE 名][00 00][type] を読む。`end` は type の次の位置。
    static func parseNamed(_ d: Data, at p: Int) throws(GameFSError) -> (count: Int, name: String, type: UInt8, end: Int) {
        guard p + 16 <= d.count else { throw .corrupt("evb: truncated node header") }
        let count = Int(d.readLE(UInt32.self, at: p + 12))
        var q = p + 16
        var units: [UInt16] = []
        while true {
            guard q + 2 <= d.count, units.count < 1024 else { throw .corrupt("evb: bad node name") }
            let u = d.readLE(UInt16.self, at: q)
            q += 2
            if u == 0 { break }
            units.append(u)
        }
        guard q < d.count, let name = String(validating: units, as: UTF16.self) else { throw .corrupt("evb: bad node name") }
        return (count, name, d[d.startIndex + q], q + 1)
    }

    /// 前順に並んだノードを子の数に従って PathIndex に入れる。
    static func buildIndex(top: Int, fileSize: UInt64,
                           next: () throws(GameFSError) -> Item) throws(GameFSError) -> PathIndex<Entry> {
        var idx = PathIndex<Entry>()
        func walk(_ n: Int, under parent: [String], depth: Int) throws(GameFSError) {
            for _ in 0..<n {
                guard depth < 256 else { throw .corrupt("evb: tree too deep") }
                let (count, name, entry) = try next()
                var comps: [String] = []
                if depth > 0 || entry != nil || name != defaultFolder {
                    // ルート外への脱出を防ぐ。
                    guard !name.isEmpty, name != ".", name != "..",
                          !name.contains(where: { $0 == "/" || $0 == "\\" || $0 == ":" }) else {
                        throw .corrupt("evb: invalid node name \(name)")
                    }
                    comps = parent + [name]
                }
                if let e = entry {
                    guard e.offset <= fileSize, e.stored <= fileSize - e.offset else { throw .corrupt("evb: entry out of file: \(name)") }
                    idx.insertFile(VirtualPath(components: comps), entry: e)
                } else {
                    idx.insertDirectory(VirtualPath(components: comps))
                    try walk(count, under: comps, depth: depth + 1)
                }
            }
        }
        try walk(top, under: [], depth: 0)
        return idx
    }
}

extension EnigmaVBFS {
    /// EVB 7.80〜11.00 では `.enigma1` の先頭から 0xa0〜0x16a にある。
    private static let magicSearchWindow = 64 << 10

    /// `.enigma1` セクション先頭付近の `EVB\0` の位置。EVB でなければ `nil`。ファイル全体は探さない。
    static func locateMagic(in url: URL) throws(GameFSError) -> UInt64? {
        let f = try ReadOnlyFile(url)
        func read(_ at: UInt64, _ n: Int) throws(GameFSError) -> Data? {
            at <= f.size && UInt64(n) <= f.size - at ? try f.read(at: at, count: n) : nil
        }
        guard let dos = try read(0, 64), dos.prefix(2) == Data("MZ".utf8) else { return nil }
        let pe = UInt64(dos.readLE(UInt32.self, at: 0x3c))
        guard let coff = try read(pe, 24), coff.prefix(4) == Data("PE\0\0".utf8) else { return nil }
        let nsec = Int(coff.readLE(UInt16.self, at: 6))
        guard nsec <= 96, let sections = try read(pe + 24 + UInt64(coff.readLE(UInt16.self, at: 20)), nsec * 40) else { return nil }
        for i in 0..<nsec where sections.subdata(in: (i * 40)..<(i * 40 + 8)) == Data(".enigma1".utf8) {
            let raw = UInt64(sections.readLE(UInt32.self, at: i * 40 + 20))
            guard raw < f.size else { return nil }
            let len = min(magicSearchWindow, Int(sections.readLE(UInt32.self, at: i * 40 + 16)), Int(f.size - raw))
            let window = try f.read(at: raw, count: len)
            guard let r = window.firstRange(of: magic) else { return nil }
            return raw + UInt64(r.lowerBound - window.startIndex)
        }
        return nil
    }
}
