import Foundation
import HatobaKit

/// テスト用。照合は本番と同じ `PathIndex`。
package struct InMemoryFileSystem: IndexedFileSystem {
    package let index: PathIndex<Data>

    package init(_ files: [String: Data]) {
        var idx = PathIndex<Data>()
        for (p, d) in files {
            guard let vp = VirtualPath(p) else { preconditionFailure("bad fixture path \(p)") }
            idx.insertFile(vp, entry: d)
        }
        self.index = idx
    }

    package init(text files: [String: String]) {
        self.init(files.mapValues { Data($0.utf8) })
    }

    package func size(of entry: Data, at _: VirtualPath) -> UInt64? { UInt64(entry.count) }

    package func read(_ path: VirtualPath, range: Range<UInt64>?) throws(GameFSError) -> Data {
        try fileEntry(path).entry.slice(range)
    }
}

package struct NoSaveBackup: SaveBackup {
    package init() {}
    package func backup(_ file: URL, gameID: String, virtualPath: VirtualPath) throws {}
}

/// 空の一時フォルダ。捨てると消す (テストの間はプロパティなどで持っておく)。
package final class TempDir {
    package let url: URL
    package init(in base: URL = FileManager.default.temporaryDirectory) {
        let u = base.appending(path: "hatoba-" + UUID().uuidString)
        try! FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        // 実パスにそろえる (/var と /private/var)
        url = (try? u.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath).map { URL(filePath: $0, directoryHint: .isDirectory) } ?? u
    }
    deinit { try? FileManager.default.removeItem(at: url) }

    @discardableResult
    package func write(_ rel: String, _ data: Data) -> URL {
        let u = url.appending(path: rel)
        try! FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! data.write(to: u)
        return u
    }

    package func write(_ files: [String: Data], under sub: String = "") {
        for (p, d) in files { write(sub + p, d) }
    }
}
