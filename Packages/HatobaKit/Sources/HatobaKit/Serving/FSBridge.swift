import Foundation
import OSLog

private let log = Logger(subsystem: "net.sudosan.hatoba", category: "fs")

/// `/__fs/<op>` の処理 (`docs/contracts/bridge.md` §3)。退避はディレクトリを扱わないので中身のあるディレクトリは消さない。
package struct FSBridge: Sendable {
    package let overlay: OverlayFileSystem
    let backup: any SaveBackup
    package let gameID: String

    var policy: WritePolicy { overlay.policy }

    package init(fs: any GameFileSystem, policy: WritePolicy, backup: any SaveBackup, gameID: String) {
        self.overlay = OverlayFileSystem(base: fs, policy: policy)
        self.backup = backup
        self.gameID = gameID
    }

    package func handle(op: String, query: [String: String], body: Data) -> ServedResponse {
        guard let wire = FSWireOp(rawValue: op) else { return .error("ENOSYS") }
        guard let raw = query["p"] else { return .error("EINVAL") }
        guard let p = VirtualPath(raw) else { return .error("EACCES") }
        return wire.isMutating ? mutate(wire, p, query: query, body: body) : read(wire, p)
    }

    // MARK: 読み取り

    private func read(_ op: FSWireOp, _ p: VirtualPath) -> ServedResponse {
        switch op {
        case .exists:
            return .ok(Data((overlay.exists(p) ? "1" : "0").utf8))
        case .read:
            do { return .ok(try overlay.read(p, range: nil), type: "application/octet-stream") } catch { return .error(error) }
        case .stat:
            guard let st = overlay.stat(p) else { return .error("ENOENT") }
            let j = Stat(size: st.size, dir: st.kind == .directory,
                         mtime: Int64(((st.modified?.timeIntervalSince1970 ?? 0) * 1000).rounded()))
            return .ok(Self.json(j), type: "application/json")
        case .readdir:
            do {
                return .ok(Self.json(try overlay.list(p)), type: "application/json")
            } catch { return .error(error) }
        default:
            return .error("ENOSYS")
        }
    }

    // MARK: 書き込み

    /// 判定の順: 規則の外 (`EROFS`) → リンクを通る (`EACCES`) → 存在・種別 → 退避 → 実行。
    private func mutate(_ op: FSWireOp, _ p: VirtualPath, query: [String: String], body: Data) -> ServedResponse {
        guard let (target, root) = policy.resolve(p) else { return .error("EROFS") }
        var dst: (path: VirtualPath, url: URL)?
        if op == .rename {
            guard let to = query["to"].flatMap(VirtualPath.init) else { return .error("EACCES") }
            guard let (u, r) = policy.resolve(to) else { return .error("EROFS") }
            guard WritePolicy.isContained(u, in: r) else { return .error("EACCES") }
            dst = (to, u)
        }
        guard WritePolicy.isContained(target, in: root) else { return .error("EACCES") }
        let fm = FileManager.default
        do {
            switch op {
            case .write:
                if body.count > Self.maxWrite { return .error("EINVAL") }
                if isDirectory(target) == true { return .error("EISDIR") }
                try backupIfFile(target, p)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try body.write(to: target, options: .atomic)
            case .mkdir:
                if isDirectory(target) == false { return .error("ENOTDIR") }
                try fm.createDirectory(at: target, withIntermediateDirectories: true)
            case .unlink:
                switch isDirectory(target) {
                case nil:
                    // 元のフォルダにしかないものは消せないが成功とする。
                    // ponytail: 消したあとも見えたまま。困るゲームが出たら上書き領域に削除の印を置く
                    return overlay.base.exists(p) ? .ok() : .error("ENOENT")
                case true?:
                    guard try fm.contentsOfDirectory(at: target, includingPropertiesForKeys: nil).isEmpty else { return .error("ENOTEMPTY") }
                    try fm.removeItem(at: target)
                case false?:
                    try backupIfFile(target, p)
                    try fm.removeItem(at: target)
                }
            case .rename:
                guard let (to, dst) = dst else { return .error("EACCES") }
                guard let srcIsDir = isDirectory(target) else {
                    // 元のフォルダにしかないファイルは移動先へ写す (移動元は元のフォルダにあるので消せない)
                    guard let st = overlay.base.stat(p) else { return .error("ENOENT") }
                    guard st.kind == .file else { return .ok() }
                    if isDirectory(dst) == true { return .error("EISDIR") }
                    try backupIfFile(dst, to)
                    try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try overlay.base.read(p, range: nil).write(to: dst, options: .atomic)
                    return .ok()
                }
                switch isDirectory(dst) {
                case true?: return .error("EISDIR")
                case false? where srcIsDir: return .error("ENOTDIR")
                default: break
                }
                // 移動元は失われないので、上書きされる移動先だけ退避する
                try backupIfFile(dst, to)
                try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
                _ = try fm.replaceItemAt(dst, withItemAt: target)
            default:
                return .error("ENOSYS")
            }
            return .ok()
        } catch {
            log.error("fs \(op.rawValue, privacy: .public) failed: \(error, privacy: .public)")
            return .error("EIO")
        }
    }

    /// 存在しなければ `nil`。
    private func isDirectory(_ url: URL) -> Bool? {
        FileStat(disk: url).map { $0.kind == .directory }
    }

    private func backupIfFile(_ url: URL, _ vp: VirtualPath) throws {
        guard isDirectory(url) == false, policy.rule(for: vp)?.backsUp == true else { return }
        try backup.backup(url, gameID: gameID, virtualPath: vp)
    }

    /// 1 回に書ける大きさ。
    static let maxWrite = 64 << 20

    private struct Stat: Encodable { var size: UInt64; var dir: Bool; var mtime: Int64 }

    private static func json(_ v: some Encodable) -> Data {
        (try? JSONEncoder().encode(v)) ?? Data("null".utf8)
    }
}
