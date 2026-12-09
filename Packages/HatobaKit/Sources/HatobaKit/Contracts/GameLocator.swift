import Foundation

/// `Game/` などの下も `maxDepth` 段まで幅優先で探す (浅い段優先)。一覧と目印ファイルだけ読み、隠しフォルダと `.app` には入らない。
public struct GameLocator: Sendable {
    var openers: PackageOpenerRegistry
    static let maxDepth = 2

    public init(openers: PackageOpenerRegistry) { self.openers = openers }

    /// `accept` が受けた段で止める。開けなかったものを返す。
    func locate(_ folder: URL, accept: ([OpenedPackage]) -> Bool) -> [String] {
        // 実パスにそろえる (gameID もこの形から作る)
        var level = [folder.realDirectory]
        var failures: [String] = []
        for depth in 0...Self.maxDepth {
            var next: [URL] = []
            var found: [OpenedPackage] = []
            for dir in level {
                let r = openers.open(folder: dir)
                found += r.packages
                failures += r.failures.map { "\(dir.lastPathComponent): \($0.0): \($0.1)" }
                if depth < Self.maxDepth { next += Self.subdirectories(of: dir) }
            }
            if accept(found) { return failures }
            level = next
        }
        return failures
    }

    static func subdirectories(of dir: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isPackageKey]
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return items.filter {
            let v = try? $0.resourceValues(forKeys: Set(keys))
            return v?.isDirectory == true && v?.isPackage != true
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}

extension URL {
    /// `canonicalPathKey` は末尾のリンクを辿らないので、先に `resolvingSymlinksInPath` を通す。
    var realDirectory: URL {
        let r = resolvingSymlinksInPath()
        return (try? r.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath).map { URL(filePath: $0, directoryHint: .isDirectory) } ?? r
    }
}

public struct GameLauncher: Sendable {
    var locator: GameLocator
    var engines: EngineRegistry

    public init(locator: GameLocator, engines: EngineRegistry) {
        self.locator = locator
        self.engines = engines
    }

    public func resolve(folder: URL) throws(LaunchError) -> ResolvedGame {
        var game: ResolvedGame?   // ネットワークドライブでは検出が遅いので 1 回だけ
        let failures = locator.locate(folder) { game = engines.resolve($0); return game != nil }
        guard let g = game else {
            if let f = failures.first { throw .invalidPackage(f) }
            throw .noGameFound
        }
        return g
    }
}

public extension ResolvedGame {
    func preflight() -> [PreflightIssue] { engine.preflight(package, detection) }

    /// 元のフォルダの実パスから作る。ゲームごとの設定のキー。
    var gameID: String { LaunchPlan.makeGameID(for: package.source) }

    func makeLaunchPlan(context: LaunchContext) throws -> LaunchPlan {
        var plan = try engine.makeLaunchPlan(package, detection, context: context)
        if context.allowsFileRewrite, package.kind == .directory {
            // 元のフォルダへ書き、上書き前に退避する (元の FS が同じ場所を読むので書いた内容はそのまま見える)
            plan.writePolicy.rules.append(.init(virtualPrefix: .root, scope: .subtree,
                                                realDirectory: EngineFiles.realDirectory(package, appRoot: detection.appRoot, .root),
                                                shadowsBase: false))
            return plan
        }
        if context.allowsFileRewrite, let rel = packageFilePath {
            // パッケージのファイル (exe・asar) は遊んでいる間は読んでいるので、待機場所に置いて次の起動の前に入れ替える
            plan.writePolicy.rules.append(.init(virtualPrefix: rel, scope: .subtree,
                                                realDirectory: pendingFile(context.appSupportDirectory), backsUp: false))
        }
        plan.writePolicy.rules.append(WritePolicy.overlayRule(appSupportDirectory: context.appSupportDirectory, gameID: plan.gameID))
        return plan
    }

    /// 待機中のパッケージのファイルがあれば元を退避して入れ替える (入れ替えたら true。失敗したら待機中のものを残して throw)。
    func applyPendingReplacement(context: LaunchContext) throws -> Bool {
        let fm = FileManager.default
        let pending = pendingFile(context.appSupportDirectory)
        guard context.allowsFileRewrite, let rel = packageFilePath, FileStat(disk: pending)?.kind == .file else { return false }
        try FileSaveBackup(appSupportDirectory: context.appSupportDirectory, generations: 2)   // 大きいので 2 世代だけ
            .backup(package.source, gameID: gameID, virtualPath: rel)
        // コンテナと元のフォルダは別のボリューム (ネットワークドライブ) のことがあるので、隣に写してから入れ替える
        let tmp = package.source.deletingLastPathComponent().appending(path: ".hatoba-new-" + package.source.lastPathComponent)
        try? fm.removeItem(at: tmp)
        do {
            try fm.copyItem(at: pending, to: tmp)
            _ = try fm.replaceItemAt(package.source, withItemAt: tmp)
        } catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
        try? fm.removeItem(at: pending)
        return true
    }
}

extension ResolvedGame {
    /// 梱包形式のパッケージのファイルの仮想パス (exe のあるフォルダ基準。`process.execPath` と `resourcesPath` に合う)。
    var packageFilePath: VirtualPath? {
        let s = package.source.standardizedFileURL.pathComponents, h = package.hostDirectory.standardizedFileURL.pathComponents
        guard package.kind != .directory, s.count > h.count, Array(s.prefix(h.count)) == h else { return nil }
        return VirtualPath(components: Array(s.dropFirst(h.count)))
    }

    func pendingFile(_ appSupportDirectory: URL) -> URL {
        appSupportDirectory.appending(path: "Pending/\(gameID)/\(package.source.lastPathComponent)", directoryHint: .notDirectory)
    }
}
