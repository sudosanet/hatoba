import Foundation

/// 検出と起動前チェックの共通処理。名前を指定したファイルだけ読む (アセットを走査しない)。
enum EngineFiles {
    static let maxTextSize: UInt64 = 8 << 20

    /// UTF-8 (BOM は除く)。全体読みで `maxTextSize` を超えれば `nil`。
    static func text(_ fs: any GameFileSystem, _ path: VirtualPath, range: Range<UInt64>? = nil) -> String? {
        if range == nil, (fs.stat(path)?.size ?? 0) > maxTextSize { return nil }
        guard var d = try? fs.read(path, range: range) else { return nil }
        if d.starts(with: [0xEF, 0xBB, 0xBF]) { d = Data(d.dropFirst(3)) }
        return String(decoding: d, as: UTF8.self)
    }

    static func json(_ fs: any GameFileSystem, _ path: VirtualPath) -> JSONValue? {
        text(fs, path).flatMap(json)
    }

    static func json(_ text: String) -> JSONValue? {
        JSONValue.parse(Data(text.utf8))
    }

    static func join(_ base: VirtualPath, _ parts: String...) -> VirtualPath { VirtualPath(components: base.components + parts) }

    static func size(_ w: Int?, _ h: Int?) -> PixelSize? {
        guard let w, let h, (1...16384).contains(w), (1...16384).contains(h) else { return nil }
        return PixelSize(width: w, height: h)
    }

    static func appFS(_ package: OpenedPackage, _ appRoot: VirtualPath) -> any GameFileSystem {
        appRoot.isRoot ? package.fs : SubtreeFileSystem(base: package.fs, root: appRoot)
    }

    /// `process.execPath` 用。
    static func exeName(_ package: OpenedPackage) -> String? {
        if package.source.pathExtension.lowercased() == "exe" { return package.source.lastPathComponent }
        let names = package.kind == .directory
            ? (try? package.fs.list(.root)) ?? []
            : ((try? FileManager.default.contentsOfDirectory(at: package.hostDirectory, includingPropertiesForKeys: nil)) ?? []).map(\.lastPathComponent)
        let exes = names.filter { $0.lowercased().hasSuffix(".exe") }.sorted()
        let helpers = ["helper", "crash", "unins", "nwjc", "setup", "config"]
        return exes.first { $0.lowercased() == "game.exe" }
            ?? exes.first { n in !helpers.contains { n.lowercased().contains($0) } }
    }

    static func launchPlan(_ package: OpenedPackage, _ detection: Detection, fs: any GameFileSystem, writePolicy: WritePolicy,
                           entry: VirtualPath, host: ShimHost, platform: String = "darwin", manifestJSON: String?,
                           saveDirectory: VirtualPath, defaultSize: PixelSize) -> LaunchPlan {
        let process = ProcessEmulation(mainModule: entry.string, execPath: "/" + (exeName(package) ?? ""), platform: platform)
        let profile = WebRuntimeProfile(entry: entry, host: host, process: process, manifestJSON: manifestJSON,
                                        saveDirectory: saveDirectory, initialSize: detection.resolutionHint ?? defaultSize)
        return LaunchPlan(gameID: LaunchPlan.makeGameID(for: package.source),
                          title: detection.title ?? package.source.deletingPathExtension().lastPathComponent,
                          fs: fs, writePolicy: writePolicy, profile: profile, source: package.source)
    }

    /// 梱包形式なら exe のあるフォルダ基準。
    static func realDirectory(_ package: OpenedPackage, appRoot: VirtualPath, _ virtual: VirtualPath) -> URL {
        let base = package.kind == .directory ? appRoot.components : []
        return (base + virtual.components).reduce(package.hostDirectory) { $0.appending(path: $1, directoryHint: .isDirectory) }
    }

    /// 外部 URL・data:・コメントアウトされたものは除く。
    static func scriptSources(html: String) -> [String] {
        html.replacing(#/<!--[\s\S]*?-->/#, with: "").matches(of: #/<script\b[^>]*\bsrc\s*=\s*["']([^"']+)["']/#.ignoresCase()).compactMap { m in
            let src = String(m.output.1)
            if src.contains("://") || src.hasPrefix("//") || src.lowercased().hasPrefix("data:") { return nil }
            let bare = String(src.prefix { $0 != "?" && $0 != "#" })
            return bare.removingPercentEncoding ?? bare
        }
    }

    // MARK: - 起動前チェック

    static func missing(_ fs: any GameFileSystem, in dir: VirtualPath, _ paths: [String]) -> [String] {
        var seen = Set<String>()
        return paths.filter { rel in
            guard seen.insert(rel).inserted else { return false }
            guard let p = dir.appending(rel) else { return true }
            return !fs.exists(p)
        }.map { dir.appending($0)?.relativeString ?? $0 }
    }

    static func missingFiles(_ files: [String]) -> [PreflightIssue] {
        files.isEmpty ? [] : [PreflightIssue(id: "missing-file", severity: .blocking, details: files)]
    }

    /// P4: 無ければ最も近い既存の祖先で判定する。元のフォルダを変えないようプローブ用ファイルは作らない。
    static func writability(_ dir: URL) -> [PreflightIssue] {
        var u = dir.standardizedFileURL
        while (try? u.checkResourceIsReachable()) != true, u.pathComponents.count > 1 { u.deleteLastPathComponent() }
        // 祖先がリンクならその先で判定する
        if (try? u.resolvingSymlinksInPath().resourceValues(forKeys: [.isWritableKey]))?.isWritable == true { return [] }
        return [PreflightIssue(id: "save-not-writable", severity: .warning, details: [dir.path(percentEncoded: false)])]
    }
}
