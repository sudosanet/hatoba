import Foundation

package enum FileKind: Sendable {
    case file
    case directory
}

package struct FileStat: Sendable, Equatable {
    var kind: FileKind
    var size: UInt64
    var modified: Date?

    init(kind: FileKind, size: UInt64, modified: Date? = nil) {
        self.kind = kind
        self.size = size
        self.modified = modified
    }

    /// シンボリックリンクは辿らず `nil`。
    init?(disk url: URL) {
        guard let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .contentModificationDateKey])
        else { return nil }
        if v.isDirectory == true { self.init(kind: .directory, size: 0, modified: v.contentModificationDate) }
        else if v.isRegularFile == true { self.init(kind: .file, size: UInt64(v.fileSize ?? 0), modified: v.contentModificationDate) }
        else { return nil }
    }
}

/// `code` は Node の errno 名として JS へ渡す。
package enum GameFSError: Error, Sendable, Equatable {
    case notFound(VirtualPath)
    case notADirectory(VirtualPath)
    case isADirectory(VirtualPath)
    case outOfRoot(String)
    case io(String)
    case corrupt(String)
    case unsupported(String)

    var code: String {
        switch self {
        case .notFound: "ENOENT"
        case .notADirectory: "ENOTDIR"
        case .isADirectory: "EISDIR"
        case .outOfRoot: "EACCES"
        case .io, .corrupt: "EIO"
        case .unsupported: "ENOSYS"
        }
    }
}

/// 読み取り専用の仮想 FS。スキームハンドラーが複数スレッドから読むのでスレッドセーフにする。
package protocol GameFileSystem: Sendable {
    func stat(_ path: VirtualPath) -> FileStat?

    /// 名前順。
    func list(_ path: VirtualPath) throws(GameFSError) -> [String]

    /// `range` はバイト範囲。末尾超過は切り詰め、`nil` は全体。
    func read(_ path: VirtualPath, range: Range<UInt64>?) throws(GameFSError) -> Data
}

extension GameFileSystem {
    func exists(_ path: VirtualPath) -> Bool { stat(path) != nil }

    func isDirectory(_ path: VirtualPath) -> Bool { stat(path)?.kind == .directory }

    func contents(at path: VirtualPath) throws(GameFSError) -> Data {
        try read(path, range: nil)
    }

    func contents(at path: String) throws(GameFSError) -> Data {
        guard let p = VirtualPath(path) else { throw .outOfRoot(path) }
        return try read(p, range: nil)
    }

    func exists(_ path: String) -> Bool {
        guard let p = VirtualPath(path) else { return false }
        return exists(p)
    }
}

/// 別の FS の部分木をルートとして見せる。
struct SubtreeFileSystem: GameFileSystem {
    let base: any GameFileSystem
    let root: VirtualPath

    private func map(_ p: VirtualPath) -> VirtualPath { VirtualPath(components: root.components + p.components) }

    // 元の FS のパスを JS へ漏らさない
    private func unmap(_ e: GameFSError, _ p: VirtualPath) -> GameFSError {
        switch e {
        case .notFound: .notFound(p)
        case .notADirectory: .notADirectory(p)
        case .isADirectory: .isADirectory(p)
        default: e
        }
    }

    func stat(_ path: VirtualPath) -> FileStat? { base.stat(map(path)) }
    func list(_ path: VirtualPath) throws(GameFSError) -> [String] {
        do { return try base.list(map(path)) } catch { throw unmap(error, path) }
    }
    func read(_ path: VirtualPath, range: Range<UInt64>?) throws(GameFSError) -> Data {
        do { return try base.read(map(path), range: range) } catch { throw unmap(error, path) }
    }}
