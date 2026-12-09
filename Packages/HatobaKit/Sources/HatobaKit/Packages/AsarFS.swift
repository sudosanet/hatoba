import Foundation

/// `app.asar` を読む FS。`[u32 4][u32 headerSize][u32][u32 jsonLen][JSON][詰め物][中身…]` (中身の基点は `8 + headerSize`、`unpacked` は `app.asar.unpacked/`)。
struct AsarFS: IndexedFileSystem {
    enum Entry: Sendable {
        case packed(offset: UInt64, size: UInt64)
        case unpacked
    }

    /// 再帰でスタックを溢れさせないための上限。
    static let maxDepth = 64

    private let file: ReadOnlyFile
    let index: PathIndex<Entry>
    /// リンクを通るなら `nil` (DirectoryFS はルートのリンクを確かめない)。
    private let unpacked: DirectoryFS?

    init(asar url: URL, confinedTo host: URL) throws(GameFSError) {
        let f = try ReadOnlyFile(url)
        let bad = GameFSError.corrupt("asar header: \(url.lastPathComponent)")
        guard f.size >= 16 else { throw bad }
        let head = try f.read(at: 0, count: 16)
        let headerSize = UInt64(head.readLE(UInt32.self, at: 4))
        let jsonLen = UInt64(head.readLE(UInt32.self, at: 12))
        guard head.readLE(UInt32.self, at: 0) == 4, jsonLen + 8 <= headerSize, 8 + headerSize <= f.size else { throw bad }
        let json = try f.read(at: 16, count: Int(jsonLen))
        guard Self.nestingDepth(json) <= Self.maxDepth,
              let root = JSONValue.parse(json) else { throw bad }
        var idx = PathIndex<Entry>()
        try Self.walk(root, .root, base: 8 + headerSize, limit: f.size, into: &idx, error: bad)
        self.file = f
        self.index = idx
        let u = url.deletingLastPathComponent().appending(path: url.lastPathComponent + ".unpacked")
        self.unpacked = WritePolicy.isContained(u, in: host) ? DirectoryFS(root: u) : nil
    }

    static func nestingDepth(_ json: Data) -> Int {
        var depth = 0, maxDepth = 0, inString = false, escaped = false
        for b in json {
            if inString {
                if escaped { escaped = false } else if b == 0x5C { escaped = true } else if b == 0x22 { inString = false }
                continue
            }
            switch b {
            case 0x22: inString = true
            case 0x7B, 0x5B: depth += 1; maxDepth = max(maxDepth, depth)
            case 0x7D, 0x5D: depth -= 1
            default: break
            }
        }
        return maxDepth
    }

    private static func count(_ v: JSONValue?) -> UInt64? {
        guard case .number(let d)? = v, d >= 0, d == d.rounded(), d < 0x1p63 else { return nil }
        return UInt64(d)
    }

    private static func walk(_ node: JSONValue, _ dir: VirtualPath, base: UInt64, limit: UInt64,
                             into idx: inout PathIndex<Entry>, error bad: GameFSError) throws(GameFSError) {
        guard let files = node["files"]?.object else { return }
        if !dir.isRoot { idx.insertDirectory(dir) }
        for (name, value) in files {
            // ルート外へ出る名前があれば asar 全体を壊れているとみなす。
            guard !name.isEmpty, name != ".", name != "..",
                  !name.contains("/"), !name.contains("\\"), !name.contains("\0") else { throw bad }
            // 形のおかしいエントリは捨てて続ける。
            guard case .object = value else { continue }
            let e = value
            let p = dir.appending(component: name)
            if e["files"] != nil {
                try walk(e, p, base: base, limit: limit, into: &idx, error: bad)
                continue
            }
            // ponytail: シンボリックリンク ({"link": ...}) は捨てる。使う asar が出たら辿る。
            if e["link"] != nil { continue }
            if e["unpacked"]?.bool == true {
                idx.insertFile(p, entry: .unpacked)
                continue
            }
            guard let size = count(e["size"]), let s = e["offset"]?.string, let off = UInt64(s),
                  off <= limit, size <= limit, base + off + size <= limit else { continue }
            idx.insertFile(p, entry: .packed(offset: base + off, size: size))
        }
    }

    func size(of e: Entry, at canonical: VirtualPath) -> UInt64? {
        switch e {
        case .packed(_, let size): size
        case .unpacked: unpacked?.stat(canonical).flatMap { $0.kind == .file ? $0.size : nil }
        }
    }

    func read(_ path: VirtualPath, range: Range<UInt64>?) throws(GameFSError) -> Data {
        let (e, canonical) = try fileEntry(path)
        switch e {
        case .packed(let offset, let size):
            return try file.read(base: offset, length: size, range: range)
        case .unpacked:
            guard let unpacked else { throw .notFound(path) }
            do { return try unpacked.read(canonical, range: range) } catch {
                if case .notFound = error { throw .notFound(path) }
                throw error
            }
        }
    }
}

/// `resources/app.asar` の opener。リンクを通るなら開かない。
struct AsarOpener: PackageOpener {
    var kind: PackageKind { .asar }

    func open(folder: URL) throws -> [OpenedPackage] {
        let asar = folder.appending(path: "resources").appending(path: "app.asar")
        guard (try? asar.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
              WritePolicy.isContained(asar, in: folder) else { return [] }
        return [OpenedPackage(kind: .asar, fs: try AsarFS(asar: asar, confinedTo: folder), source: asar, hostDirectory: folder)]
    }
}
