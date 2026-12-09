import Compression
import Foundation

/// zip (exe 末尾への連結を含む、stored と deflate のみ) を展開せずに読む。オフセット未補正の連結 zip 用に `EOCD 位置 - CD サイズ - CD オフセット` を足す。
struct ZipFS: IndexedFileSystem {
    struct Entry: Sendable {
        let headerOffset: UInt64
        let compressedSize: UInt64
        let size: UInt64
        let method: UInt16
        let encrypted: Bool
    }

    private let file: ReadOnlyFile
    let index: PathIndex<Entry>

    /// zip でなければ `nil`、zip だが壊れていれば throw。
    init?(file url: URL) throws(GameFSError) {
        let f = try ReadOnlyFile(url)
        let tailLen = Int(min(f.size, 22 + 0xFFFF))
        let tailStart = f.size - UInt64(tailLen)
        let tail = try f.read(at: tailStart, count: tailLen)
        // 偶然の一致を避けるため、コメント長がファイル末尾と一致する EOCD だけを採る。
        // ponytail: zip の後ろに署名などが付いた exe は開けない。実物が出たら緩める。
        guard let i = stride(from: tailLen - 22, through: 0, by: -1).first(where: {
            tail.readLE(UInt32.self, at: $0) == 0x0605_4B50 && Int(tail.readLE(UInt16.self, at: $0 + 20)) == tailLen - $0 - 22
        }) else { return nil }
        let count = tail.readLE(UInt16.self, at: i + 10)
        let cdSize = UInt64(tail.readLE(UInt32.self, at: i + 12))
        let cdOffset = UInt64(tail.readLE(UInt32.self, at: i + 16))
        // ponytail: zip64 は未対応。実物が出たら EOCD64 と extra 0x0001 を読む。
        if count == 0xFFFF || cdSize == 0xFFFF_FFFF || cdOffset == 0xFFFF_FFFF { throw .unsupported("zip64: \(url.lastPathComponent)") }
        let eocd = tailStart + UInt64(i)
        guard eocd >= cdSize, eocd - cdSize >= cdOffset else { return nil }
        let cdStart = eocd - cdSize
        let bias = cdStart - cdOffset
        let cd = try f.read(at: cdStart, count: Int(cdSize))
        guard count == 0 || (cd.count >= 46 && cd.readLE(UInt32.self, at: 0) == 0x0201_4B50) else { return nil }

        var idx = PathIndex<Entry>()
        var p = 0
        for _ in 0..<count {
            guard p + 46 <= cd.count, cd.readLE(UInt32.self, at: p) == 0x0201_4B50 else { throw .corrupt("central directory: \(url.lastPathComponent)") }
            let flags = cd.readLE(UInt16.self, at: p + 8)
            let method = cd.readLE(UInt16.self, at: p + 10)
            let csize = UInt64(cd.readLE(UInt32.self, at: p + 20))
            let size = UInt64(cd.readLE(UInt32.self, at: p + 24))
            let nameLen = Int(cd.readLE(UInt16.self, at: p + 28))
            let extraLen = Int(cd.readLE(UInt16.self, at: p + 30))
            let commentLen = Int(cd.readLE(UInt16.self, at: p + 32))
            let lho = UInt64(cd.readLE(UInt32.self, at: p + 42))
            guard p + 46 + nameLen <= cd.count else { throw .corrupt("central directory: \(url.lastPathComponent)") }
            if csize == 0xFFFF_FFFF || size == 0xFFFF_FFFF || lho == 0xFFFF_FFFF { throw .unsupported("zip64: \(url.lastPathComponent)") }
            let name = Self.decodeName(cd.subdata(in: (p + 46)..<(p + 46 + nameLen)), utf8: flags & 0x800 != 0)
            p += 46 + nameLen + extraLen + commentLen
            // zip slip は VirtualPath が nil にする。
            guard let vp = VirtualPath(name), !vp.isRoot else { continue }
            if name.hasSuffix("/") || name.hasSuffix("\\") {
                idx.insertDirectory(vp)
            } else {
                idx.insertFile(vp, entry: Entry(headerOffset: bias + lho, compressedSize: csize, size: size,
                                                method: method, encrypted: flags & 1 != 0))
            }
        }
        self.file = f
        self.index = idx
    }

    static func decodeName(_ bytes: Data, utf8: Bool) -> String {
        if utf8 { return String(decoding: bytes, as: UTF8.self) }
        return String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .shiftJIS) ?? String(decoding: bytes, as: UTF8.self)
    }

    func size(of e: Entry, at _: VirtualPath) -> UInt64? { e.size }

    func read(_ path: VirtualPath, range: Range<UInt64>?) throws(GameFSError) -> Data {
        let e = try fileEntry(path).entry
        if e.encrypted { throw .unsupported("encrypted zip entry: \(path)") }
        let lh = try file.read(at: e.headerOffset, count: 30)
        guard lh.readLE(UInt32.self, at: 0) == 0x0403_4B50 else { throw .corrupt("local header: \(path)") }
        // extra 長は中央ディレクトリ側と違うことがあるのでローカルヘッダーで決める。
        let dataStart = e.headerOffset + 30 + UInt64(lh.readLE(UInt16.self, at: 26)) + UInt64(lh.readLE(UInt16.self, at: 28))
        // 壊れた・悪意ある zip で巨大な確保をしないよう、確保前に検査する。deflate の最大圧縮率は約 1032:1。
        let bad = GameFSError.corrupt("entry size: \(path)")
        guard dataStart + e.compressedSize <= file.size else { throw bad }
        switch e.method {
        case 0:
            guard e.size == e.compressedSize else { throw bad }
            return try file.read(base: dataStart, length: e.size, range: range)
        case 8:
            guard e.size <= e.compressedSize * 1032 + 64 else { throw bad }
            // ponytail: Range 読みでも毎回全体を展開する。大きな動画で重ければ直近 1 件をキャッシュする。
            let raw = try file.read(at: dataStart, count: Int(e.compressedSize))
            return try Self.inflate(raw, size: e.size, path: path).slice(range)
        default:
            throw .unsupported("zip compression method \(e.method): \(path)")
        }
    }

    /// Compression の `.zlib` は raw deflate (RFC 1951)。
    static func inflate(_ src: Data, size: UInt64, path: VirtualPath) throws(GameFSError) -> Data {
        guard size > 0 else { return Data() }
        guard !src.isEmpty else { throw .corrupt("deflate: \(path)") }
        // 宣言より 1 バイト多く読み、過不足があれば壊れているとみなす。
        let limit = Int(size)
        var fed = false
        var out = Data()
        out.reserveCapacity(limit)
        do {
            let f = try InputFilter(.decompress, using: .zlib) { _ in
                defer { fed = true }
                return fed ? nil : src
            }
            while out.count <= limit, let chunk = try f.readData(ofLength: limit + 1 - out.count), !chunk.isEmpty {
                out.append(chunk)
            }
        } catch {
            throw .corrupt("deflate: \(path)")
        }
        guard out.count == limit else { throw .corrupt("deflate: \(path)") }
        return out
    }
}

/// zip 連結 exe と `package.nw` の opener。SFX などを除くため根に `package.json` がある zip だけ返し、EVB の exe も除く。
struct ZipOpener: PackageOpener {
    var kind: PackageKind { .zip }

    func open(folder: URL) throws -> [OpenedPackage] {
        var out: [OpenedPackage] = []
        var firstError: (any Error)?
        for url in regularFiles(in: folder, { $0 == "package.nw" || $0.hasSuffix(".exe") }) {
            let isNW = url.lastPathComponent.lowercased() == "package.nw"
            do {
                if !isNW, (try? EnigmaVBFS.locateMagic(in: url)) != nil { continue }
                guard let fs = try ZipFS(file: url) else {
                    if isNW { throw GameFSError.corrupt("package.nw is not a zip") }
                    continue
                }
                guard fs.exists("/package.json") else { continue }
                out.append(OpenedPackage(kind: .zip, fs: fs, source: url, hostDirectory: folder))
            } catch {
                // 何も開けなかったときだけ報告する。
                firstError = firstError ?? error
            }
        }
        if out.isEmpty, let e = firstError { throw e }
        return out
    }
}
