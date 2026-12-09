import Foundation

/// 元の FS に `WritePolicy` の書き込み先を重ねる。`directChildren` は拡張子が一致するファイルだけ見せる (exe のフォルダを丸見えにしない)。
package struct OverlayFileSystem: GameFileSystem {
    let base: any GameFileSystem
    let policy: WritePolicy

    // シンボリックリンクを通るものは見せない
    private func disk(_ path: VirtualPath) -> (URL, FileStat)? {
        guard let rule = policy.rule(for: path), let url = rule.realURL(for: path), WritePolicy.isContained(url, in: rule.realDirectory),
              rule.shadowsBase || base.stat(path) == nil,
              let st = FileStat(disk: url) else { return nil }
        return (url, st)
    }

    package func stat(_ path: VirtualPath) -> FileStat? {
        disk(path)?.1 ?? base.stat(path)
    }

    package func list(_ path: VirtualPath) throws(GameFSError) -> [String] {
        var names = Set<String>()
        var found = false
        if let st = base.stat(path) {
            guard st.kind == .directory else { throw .notADirectory(path) }
            names.formUnion(try base.list(path))
            found = true
        }
        for rule in policy.rules {
            // 梱包形式では save は実ディスクにしかないので、親の一覧に出す
            if rule.virtualPrefix.components.count > path.components.count, rule.virtualPrefix.hasPrefix(path) {
                if FileStat(disk: rule.realDirectory.resolvingSymlinksInPath())?.kind == .directory {
                    names.insert(rule.virtualPrefix.components[path.components.count])
                }
                continue
            }
            let dir: URL
            var filter: ((String) -> Bool)?
            switch rule.scope {
            case .subtree:
                guard path.hasPrefix(rule.virtualPrefix), let u = rule.realURL(for: path),
                      WritePolicy.isContained(u, in: rule.realDirectory) else { continue }
                dir = u
            case .directChildren(let exts):
                guard path == rule.virtualPrefix else { continue }
                dir = rule.realDirectory
                filter = { exts.contains(VirtualPath(components: [$0]).pathExtension) }
            }
            // 書き込み先自体はリンクでもよい (中のリンクは isContained で弾き済み)
            guard let st = FileStat(disk: dir.resolvingSymlinksInPath()) else { continue }
            guard st.kind == .directory else { if !found { throw .notADirectory(path) }; continue }
            found = true
            let items = (try? FileManager.default.contentsOfDirectory(at: dir.resolvingSymlinksInPath(), includingPropertiesForKeys: nil)) ?? []
            for item in items where item.lastPathComponent != ".DS_Store" {
                let n = NameMatching.normalize(item.lastPathComponent)
                // シンボリックリンクは見せない。directChildren ではファイルだけ
                guard let st = FileStat(disk: item), filter.map({ $0(n) && st.kind == .file }) ?? true else { continue }
                names.insert(n)
            }
        }
        guard found else { throw .notFound(path) }
        return names.sorted()
    }

    package func read(_ path: VirtualPath, range: Range<UInt64>?) throws(GameFSError) -> Data {
        guard let (url, st) = disk(path) else { return try base.read(path, range: range) }
        guard st.kind == .file else { throw .isADirectory(path) }
        let f = try ReadOnlyFile(url)
        return try f.read(base: 0, length: f.size, range: range)
    }
}

extension WritePolicy {
    /// エンジンは最初にセーブの規則を置く (上書き領域や書き換えの規則は後ろに付く)。
    package var saveDirectory: URL? { rules.first?.realDirectory }

    func resolve(_ path: VirtualPath) -> (url: URL, root: URL)? {
        rule(for: path).flatMap { r in r.realURL(for: path).map { ($0, r.realDirectory) } }
    }

    func rule(for path: VirtualPath) -> Rule? { rules.first { $0.realURL(for: path) != nil } }

    /// `root` より下にシンボリックリンクが無いか (行き先を問わず拒否。存在しない要素から先は調べない)。
    static func isContained(_ url: URL, in root: URL) -> Bool {
        // standardizedFileURL は実在するパスだけ /private/var を /var に縮めるので、まだ無いファイルと比べられない
        let u = url.standardized.pathComponents, r = root.standardized.pathComponents
        guard u.count >= r.count, Array(u.prefix(r.count)) == r else { return false }
        var cur = root
        for c in u.dropFirst(r.count) {
            cur = cur.appending(path: c)
            do {
                if try cur.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true { return false }
            } catch {
                return (error as? CocoaError)?.code == .fileReadNoSuchFile
            }
        }
        return true
    }
}
