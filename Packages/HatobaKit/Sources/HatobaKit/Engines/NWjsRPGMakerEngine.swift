import Foundation

/// RPG ツクール MV / MZ (NW.js 版)。コアが欠けていても状況証拠があれば信頼度 50 で返し、P1 で欠損を知らせる。
struct NWjsRPGMakerEngine: GameEngine {
    enum Flavor: Sendable { case mv, mz }

    let flavor: Flavor

    static let mv = NWjsRPGMakerEngine(flavor: .mv)
    static let mz = NWjsRPGMakerEngine(flavor: .mz)

    private var coreName: String { flavor == .mv ? "rpg_core.js" : "rmmz_core.js" }

    static let defaultSize = PixelSize(width: 816, height: 624)
    /// テストモードで child_process を使う既知のプラグイン。
    static let childProcessPlugins: Set<String> = ["AudioStreaming", "OggOnly"]

    struct Layout {
        var manifestText: String?
        var manifest: JSONValue?
        var main: String
        var base: VirtualPath
        var entry: VirtualPath { VirtualPath("/" + main) ?? .root }
        var save: VirtualPath { EngineFiles.join(base, "save") }

        init(_ fs: any GameFileSystem) {
            manifestText = EngineFiles.text(fs, VirtualPath(components: ["package.json"]))
            manifest = manifestText.flatMap(EngineFiles.json)
            var main = manifest?["main"]?.string ?? ""
            if main.hasPrefix("./") { main.removeFirst(2) }
            if !Self.isEntry(main, fs) {
                main = Self.isEntry("www/index.html", fs) ? "www/index.html" : "index.html"
            }
            let entry = VirtualPath("/" + main) ?? VirtualPath(components: ["index.html"])
            self.main = entry.relativeString
            base = entry.parent
        }

        var window: JSONValue? { manifest?["window"] }

        /// `?test` などのクエリ付きは採らない (テストモードで起動しない)。
        static func isEntry(_ main: String, _ fs: any GameFileSystem) -> Bool {
            guard !main.contains("?"), !main.contains("#"), let p = VirtualPath(main), !p.isRoot,
                  ["html", "htm"].contains(p.pathExtension) else { return false }
            return fs.stat(p)?.kind == .file
        }
    }

    func detect(_ package: OpenedPackage) -> Detection? {
        let fs = package.fs
        let l = Layout(fs)
        let core = EngineFiles.join(l.base, "js", coreName)
        let system = EngineFiles.json(fs, EngineFiles.join(l.base, "data", "System.json"))
        var confidence = 90
        var version: String?
        if fs.exists(core) {
            version = Self.coreVersion(EngineFiles.text(fs, core, range: 0..<16384) ?? "")
        } else {
            // コアが欠けたコピーは index.html / main.js / System.json で判断する
            guard let html = EngineFiles.text(fs, l.entry) else { return nil }
            let mvLike = html.contains("rpg_core.js")
            let mzLike = !mvLike && ((EngineFiles.text(fs, EngineFiles.join(l.base, "js", "main.js"))?.contains("rmmz_core.js") ?? false)
                || system?["advanced"] != nil)
            guard flavor == .mv ? mvLike : mzLike else { return nil }
            confidence = 50
        }

        let title = system?["gameTitle"]?.string.flatMap { $0.isEmpty ? nil : $0 }
            ?? l.window?["title"]?.string.flatMap { $0.isEmpty ? nil : $0 }
        let advanced = system?["advanced"]
        let resolution = EngineFiles.size(advanced?["screenWidth"]?.int, advanced?["screenHeight"]?.int)
            ?? EngineFiles.size(l.window?["width"]?.int, l.window?["height"]?.int)
        return Detection(confidence: confidence, version: version, title: title, appRoot: .root, resolutionHint: resolution)
    }

    func preflight(_ package: OpenedPackage, _ detection: Detection) -> [PreflightIssue] {
        let fs = EngineFiles.appFS(package, detection.appRoot)
        let l = Layout(fs)
        var issues: [PreflightIssue] = []

        // P1: 読み込むスクリプトの欠損
        if let html = EngineFiles.text(fs, l.entry) {
            var scripts = EngineFiles.scriptSources(html: html)
            if flavor == .mz, let mainJS = EngineFiles.text(fs, EngineFiles.join(l.base, "js", "main.js")) {
                let code = mainJS.replacing(#/\/\*[\s\S]*?\*\//#, with: "").replacing(#/\/\/[^\n]*/#, with: "")
                scripts += code.matches(of: #/["'](js/[^"']+\.(?:js|wasm))["']/#).map { String($0.output.1) }
            }
            issues += EngineFiles.missingFiles(EngineFiles.missing(fs, in: l.base, scripts))
        } else {
            issues += EngineFiles.missingFiles([l.main])
        }

        // P2 / P5: $plugins
        let plugins = Self.enabledPlugins(EngineFiles.text(fs, EngineFiles.join(l.base, "js", "plugins.js")) ?? "")
        let pluginDir = EngineFiles.join(l.base, "js", "plugins")
        let missingPlugins = plugins.filter { name in pluginDir.appending(name + ".js").map { !fs.exists($0) } ?? true }
        if !missingPlugins.isEmpty {
            issues.append(PreflightIssue(id: "missing-plugin", severity: .warning, details: missingPlugins))
        }

        // P3: 未知のコア
        if detection.confidence >= 90, detection.version?.hasPrefix("1.") != true {
            issues.append(PreflightIssue(id: "unknown-core-version", severity: .warning,
                                         details: [detection.version ?? coreName]))
        }

        // P4
        issues += EngineFiles.writability(EngineFiles.realDirectory(package, appRoot: detection.appRoot, l.save))

        // P5: child_process はシムで常に無効
        let dangerous = plugins.filter(Self.childProcessPlugins.contains)
        if !dangerous.isEmpty {
            issues.append(PreflightIssue(id: "child-process", severity: .info, details: dangerous))
        }
        return issues
    }

    func makeLaunchPlan(_ package: OpenedPackage, _ detection: Detection, context: LaunchContext) throws -> LaunchPlan {
        let appFS = EngineFiles.appFS(package, detection.appRoot)
        let l = Layout(appFS)
        let policy = WritePolicy(rules: [
            .init(virtualPrefix: l.save, scope: .subtree,
                  realDirectory: EngineFiles.realDirectory(package, appRoot: detection.appRoot, l.save)),
        ])
        return EngineFiles.launchPlan(package, detection, fs: appFS, writePolicy: policy, entry: l.entry, host: .nwjs,
                                      manifestJSON: l.manifestText, saveDirectory: l.save, defaultSize: Self.defaultSize)
    }

    // MARK: - 解析

    /// MV 1.6.2 のコアは `RPGMAKER_VERSION` が "1.6.1" のままなので、先頭コメントを優先する。
    static func coreVersion(_ head: String) -> String? {
        if let m = head.firstMatch(of: #/(?:rpg_core|rmmz_core)\.js\s+v(\d+(?:\.\d+)+)/#) { return String(m.output.1) }
        if let m = head.firstMatch(of: #/RPGMAKER_VERSION\s*=\s*["']([^"']+)["']/#) { return String(m.output.1) }
        return nil
    }

    static func enabledPlugins(_ js: String) -> [String] {
        guard let start = js.range(of: "$plugins").flatMap({ js[$0.upperBound...].firstIndex(of: "[") }),
              let end = js.lastIndex(of: "]"), start < end,
              let list = JSONValue.parse(Data(js[start...end].utf8))?.array
        else { return [] }
        return list.compactMap { $0["status"]?.bool == true ? $0["name"]?.string : nil }
    }
}
