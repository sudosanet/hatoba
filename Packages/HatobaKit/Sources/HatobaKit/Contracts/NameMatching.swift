import Foundation

/// 完全一致 → NFC 一致 (macOS の NFD 名) → 大文字小文字無視 (Windows 由来) の順。複数一致は名前順で最初。
enum NameMatching {
    static func normalize(_ s: String) -> String {
        s.precomposedStringWithCanonicalMapping
    }

    static func fold(_ s: String) -> String {
        normalize(s).lowercased()
    }

    static func match(_ name: String, in candidates: some Collection<String>) -> String? {
        if candidates.contains(name) { return name }
        let n = normalize(name)
        if let hit = candidates.filter({ normalize($0) == n }).min() { return hit }
        let f = n.lowercased()
        return candidates.filter { fold($0) == f }.min()
    }
}

/// アーカイブ系 FS の名前の木。`Entry` はアーカイブ内の位置など。
package struct PathIndex<Entry: Sendable>: Sendable {
    struct Node: Sendable {
        fileprivate(set) var children: [String: Node] = [:]
        fileprivate(set) var foldedChildren: [String: [String]] = [:]
        fileprivate(set) var entry: Entry?
        fileprivate(set) var isDirectory: Bool
    }

    private(set) var root = Node(isDirectory: true)

    package init() {}

    package mutating func insertFile(_ path: VirtualPath, entry: Entry) {
        Self.insert(&root, path.components[...], isDirectory: false, entry: entry)
    }

    mutating func insertDirectory(_ path: VirtualPath) {
        Self.insert(&root, path.components[...], isDirectory: true, entry: nil)
    }

    /// `mark` があれば `node` の種別をそれにする。
    private static func insert(_ node: inout Node, _ rest: ArraySlice<String>, isDirectory: Bool, entry: Entry?, mark: Bool? = nil) {
        if let mark { node.isDirectory = mark }
        guard let c = rest.first else {
            if let entry { node.entry = entry }
            return
        }
        let isNew = node.children[c] == nil
        if isNew { node.foldedChildren[NameMatching.fold(c), default: []].append(c) }
        let rest = rest.dropFirst()
        // 途中の要素はディレクトリ。最後の要素は、新しく作るときだけ種別を決める
        insert(&node.children[c, default: Node(isDirectory: true)], rest, isDirectory: isDirectory, entry: entry,
               mark: !rest.isEmpty ? true : isNew ? isDirectory : nil)
    }

    func lookup(_ path: VirtualPath) -> (node: Node, canonical: VirtualPath)? {
        var cur = root
        var canon: [String] = []
        for c in path.components {
            guard cur.isDirectory else { return nil }
            let key: String
            if cur.children[c] != nil {
                key = c
            } else if let cands = cur.foldedChildren[NameMatching.fold(c)],
                      let hit = NameMatching.match(c, in: cands) {
                key = hit
            } else {
                return nil
            }
            cur = cur.children[key]!
            canon.append(key)
        }
        return (cur, VirtualPath(components: canon))
    }
}
