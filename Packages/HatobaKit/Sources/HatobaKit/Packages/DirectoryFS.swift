import Foundation

/// 素のフォルダを読み取り専用で見せる FS。ネットワークドライブで遅いので木を先に走査せず要求のたびに照合し、ルートより先のリンクは見せない。
struct DirectoryFS: GameFileSystem {
    let root: URL

    /// 途中にリンクがあれば `nil`。
    private func resolve(_ path: VirtualPath) -> (url: URL, stat: FileStat)? {
        var cur = root
        guard var st = FileStat(disk: cur) else { return nil }
        for c in path.components {
            guard st.kind == .directory else { return nil }
            if let s = FileStat(disk: cur.appending(path: c)) {
                cur = cur.appending(path: c)
                st = s
                continue
            }
            // 大小区別のボリュームや正規化を吸収しないネットワークドライブ向けに、別の綴りを探す
            guard let items = try? FileManager.default.contentsOfDirectory(at: cur, includingPropertiesForKeys: nil),
                  let hit = NameMatching.match(c, in: items.map(\.lastPathComponent)), hit != c,
                  let s = FileStat(disk: cur.appending(path: hit)) else { return nil }
            cur = cur.appending(path: hit)
            st = s
        }
        return (cur, st)
    }

    func stat(_ path: VirtualPath) -> FileStat? {
        resolve(path)?.stat
    }

    func list(_ path: VirtualPath) throws(GameFSError) -> [String] {
        guard let (dir, st) = resolve(path) else { throw .notFound(path) }
        guard st.kind == .directory else { throw .notADirectory(path) }
        let items: [URL]
        do {
            items = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isSymbolicLinkKey])
        } catch { throw .io(error.localizedDescription) }
        let names = items.filter { (try? $0.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true }
            .map(\.lastPathComponent)
        return Set(names.filter { $0 != ".DS_Store" }.map(NameMatching.normalize)).sorted()
    }

    func read(_ path: VirtualPath, range: Range<UInt64>?) throws(GameFSError) -> Data {
        guard let (url, st) = resolve(path) else { throw .notFound(path) }
        guard st.kind == .file else { throw .isADirectory(path) }
        let f = try ReadOnlyFile(url)
        return try f.read(base: 0, length: f.size, range: range)
    }
}

/// どのフォルダでも返す。`www` を指定され親に package.json があれば親をルートにする。
struct DirectoryOpener: PackageOpener {
    var kind: PackageKind { .directory }

    func open(folder: URL) throws -> [OpenedPackage] {
        guard FileStat(disk: folder)?.kind == .directory else { return [] }
        var root = folder
        let parent = folder.deletingLastPathComponent()
        if folder.lastPathComponent.lowercased() == "www", FileStat(disk: parent.appending(path: "package.json"))?.kind == .file {
            root = parent
        }
        return [OpenedPackage(kind: .directory, fs: DirectoryFS(root: root), source: root, hostDirectory: root)]
    }
}
