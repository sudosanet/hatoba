import Foundation

/// TyranoScript。`tyrano/libs.js` が `studio_api` を使えば Electron、使わなければ NW.js として再現し、platform は "win32" にする。
struct TyranoScriptEngine: GameEngine {
    static let entry = VirtualPath(components: ["index.html"])
    static let config = VirtualPath(components: ["data", "system", "Config.tjs"])
    static let manifest = VirtualPath(components: ["package.json"])
    /// 解像度の通知が来るまでの仮のサイズ。
    static let defaultSize = PixelSize(width: 1280, height: 720)

    func detect(_ package: OpenedPackage) -> Detection? {
        // html/ は TyraNode (NW.js 版を包むもの)
        for root in [VirtualPath.root, VirtualPath(components: ["resources", "app"]), VirtualPath(components: ["html"])] {
            let fs = EngineFiles.appFS(package, root)
            guard fs.isDirectory(VirtualPath(components: ["tyrano"])),
                  fs.isDirectory(VirtualPath(components: ["data", "scenario"])) else { continue }
            let manifest = EngineFiles.json(fs, Self.manifest)
            let cfg = EngineFiles.text(fs, Self.config).map(Self.configValues) ?? [:]
            let title = cfg["System.title"].flatMap { $0.isEmpty ? nil : $0 }
                ?? manifest?["productName"]?.string ?? manifest?["name"]?.string
            return Detection(confidence: 90, title: title, appRoot: root, resolutionHint: EngineFiles.size(cfg["scWidth"].flatMap { Int($0) }, cfg["scHeight"].flatMap { Int($0) }))
        }
        return nil
    }

    /// main が .html ならそれ (無ければ `/index.html`)。
    static func entry(_ fs: any GameFileSystem) -> VirtualPath {
        guard var main = EngineFiles.json(fs, manifest)?["main"]?.string, main.lowercased().hasSuffix(".html") else { return entry }
        if main.hasPrefix("app://./") { main.removeFirst(8) }
        if main.hasPrefix("./") { main.removeFirst(2) }
        if let p = VirtualPath("/" + main), fs.stat(p)?.kind == .file { return p }
        return entry
    }

    static func host(_ fs: any GameFileSystem) -> ShimHost {
        let main = EngineFiles.json(fs, manifest)?["main"]?.string ?? ""
        guard main.lowercased().hasSuffix(".html") else { return .electron }
        let libs = EngineFiles.text(fs, VirtualPath(components: ["tyrano", "libs.js"])) ?? ""
        return libs.contains("studio_api") ? .electron : .nwjs
    }

    func preflight(_ package: OpenedPackage, _ detection: Detection) -> [PreflightIssue] {
        let fs = EngineFiles.appFS(package, detection.appRoot)
        let entry = Self.entry(fs)
        let missing = EngineFiles.text(fs, entry).map { EngineFiles.missing(fs, in: entry.parent, EngineFiles.scriptSources(html: $0)) }
            ?? [entry.relativeString]
        return EngineFiles.missingFiles(missing) + EngineFiles.writability(package.hostDirectory)
    }

    func makeLaunchPlan(_ package: OpenedPackage, _ detection: Detection, context: LaunchContext) throws -> LaunchPlan {
        let appFS = EngineFiles.appFS(package, detection.appRoot)
        let policy = WritePolicy(rules: [
            .init(virtualPrefix: .root, scope: .directChildren(extensions: ["sav"]), realDirectory: package.hostDirectory),
        ])
        return EngineFiles.launchPlan(package, detection, fs: appFS, writePolicy: policy, entry: Self.entry(appFS), host: Self.host(appFS),
                                      platform: "win32", manifestJSON: EngineFiles.text(appFS, Self.manifest),
                                      saveDirectory: .root, defaultSize: Self.defaultSize)
    }

    /// `;key = value` 行。
    static func configValues(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            guard let m = line.firstMatch(of: #/^\s*;\s*([\w.]+)\s*=\s*(.*?)\s*$/#) else { continue }
            out[String(m.output.1)] = String(m.output.2)
        }
        return out
    }
}
