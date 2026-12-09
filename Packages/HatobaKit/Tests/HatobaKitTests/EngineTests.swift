import Foundation
import Testing
@testable import HatobaKit
import HatobaTestSupport

extension ResolvedGame {
    /// 見つけたエンジン (mv・mz・tyrano)。
    var engineName: String {
        if let e = engine as? NWjsRPGMakerEngine { return e.flavor == .mv ? "mv" : "mz" }
        return engine is TyranoScriptEngine ? "tyrano" : "?"
    }
}

enum Fixture {
    static let mvCore = "//====\n// rpg_core.js v1.6.2\n//====\nUtils.RPGMAKER_VERSION = \"1.6.1\";\n"
    static let mzCore = "//====\n// rmmz_core.js v1.8.0\n//====\nUtils.RPGMAKER_VERSION = \"1.8.0\";\n"
    static let mvIndex = """
        <html><body>
        <!-- <script type="text/javascript" src="js/libs/fpsmeter.js"></script> -->
        <script type="text/javascript" src="js/libs/pixi.js"></script>
        <script type="text/javascript" src="js/rpg_core.js"></script>
        <script src='js/plugins.js?v=1'></script>
        <script src="https://example.com/x.js"></script>
        <script type="text/javascript" src="js/main.js"></script>
        </body></html>
        """
    static let mzIndex = #"<html><body><script type="text/javascript" src="js/main.js"></script></body></html>"#
    static let mzMain = """
        const scriptUrls = [
            "js/libs/pixi.js",
            // "js/libs/commented-out.js",
            "js/rmmz_core.js",
            "js/plugins.js"
        ];
        const effekseerWasmUrl = "js/libs/effekseer.wasm";
        """

    /// MV の Windows 配布形式 (www/)。
    static func mvWww(title: String = "冒険") -> [String: String] {
        [
            "/Game.exe": "MZ",
            "/package.json": #"{"name":"g","main":"www/index.html","window":{"title":"","width":1280,"height":720,"icon":"www/icon/icon.png"}}"#,
            "/www/index.html": mvIndex,
            "/www/js/libs/pixi.js": "",
            "/www/js/rpg_core.js": mvCore,
            "/www/js/main.js": "",
            "/www/js/plugins.js": "// Generated\nvar $plugins =\n[\n];\n",
            "/www/data/System.json": "\u{FEFF}" + #"{"gameTitle":"\#(title)","hasEncryptedImages":true,"hasEncryptedAudio":false}"#,
            "/www/icon/icon.png": "png",
        ]
    }

    /// MZ (プロジェクト直下)。
    static func mz() -> [String: String] {
        [
            "/package.json": #"{"name":"rmmz-game","main":"index.html","window":{"title":"Project1","width":816,"height":624}}"#,
            "/index.html": mzIndex,
            "/js/main.js": mzMain,
            "/js/libs/pixi.js": "",
            "/js/libs/effekseer.wasm": "",
            "/js/rmmz_core.js": mzCore,
            "/js/plugins.js": "var $plugins =\n[\n];\n",
            "/data/System.json": #"{"gameTitle":"MZ Game","advanced":{"screenWidth":1280,"screenHeight":720}}"#,
        ]
    }

    static func tyrano(under root: String = "") -> [String: String] {
        [
            root + "/package.json": #"{"name":"tyrano-game","main":"main.js"}"#,
            root + "/main.js": "",
            root + "/index.html": #"<script src="./tyrano/libs.js"></script>"#,
            root + "/tyrano/libs.js": "",
            root + "/data/scenario/first.ks": "",
            root + "/data/system/Config.tjs": ";System.title = ティラノ\r\n;scWidth = 1280\r\n;scHeight = 720\r\n",
        ]
    }

    static func package(_ files: [String: String], kind: PackageKind = .directory,
                        source: URL = URL(filePath: "/games/G"), host: URL? = nil) -> OpenedPackage {
        OpenedPackage(kind: kind, fs: InMemoryFileSystem(text: files), source: source, hostDirectory: host ?? source)
    }

    static func tempDir() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appending(path: "hatoba-a-" + UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u.realDirectory   // GameLocator が opener へ渡すのと同じ実パス
    }
}

@Suite struct EngineDetectionTests {
    let engines = EngineRegistry.standard

    func entry(_ g: ResolvedGame) throws -> String {
        try g.makeLaunchPlan(context: LaunchContext(appSupportDirectory: URL(filePath: "/tmp"))).profile.entry.relativeString
    }

    @Test func mvWindowsDistribution() throws {
        let g = try #require(engines.resolve([Fixture.package(Fixture.mvWww())]))
        #expect(g.engineName == "mv")
        #expect(g.detection.confidence == 90)
        #expect(g.detection.version == "1.6.2", "先頭コメントを RPGMAKER_VERSION より優先する")
        #expect(g.detection.title == "冒険", "BOM 付きの System.json")
        #expect(g.detection.appRoot == .root)
        #expect(g.detection.resolutionHint == PixelSize(width: 1280, height: 720))
        #expect(try entry(g) == "www/index.html")
    }

    @Test func mvProjectFormAndVersionFallback() throws {
        let files = [
            "/package.json": #"{"main":"index.html","window":{"title":"From Manifest"}}"#,
            "/index.html": Fixture.mvIndex,
            "/js/rpg_core.js": "/* no header */\nUtils.RPGMAKER_VERSION = \"1.5.2\";",
        ]
        let g = try #require(engines.resolve([Fixture.package(files)]))
        #expect(g.engineName == "mv")
        #expect(g.detection.version == "1.5.2")
        #expect(g.detection.title == "From Manifest")
        #expect(try entry(g) == "index.html")
    }

    @Test func mvWithoutPackageJsonAndWwwAsRoot() throws {
        var files = Fixture.mvWww()
        files["/package.json"] = nil
        #expect(try entry(#require(engines.resolve([Fixture.package(files)]))) == "www/index.html")

        // www そのものがパッケージのルート (親の package.json が読めない場合)
        let www = Dictionary(uniqueKeysWithValues: Fixture.mvWww().compactMap { k, v in
            k.hasPrefix("/www/") ? (String(k.dropFirst(4)), v) : nil
        })
        let g = try #require(engines.resolve([Fixture.package(www)]))
        #expect(g.engineName == "mv")
        #expect(try entry(g) == "index.html")
    }

    @Test func mz() throws {
        let g = try #require(engines.resolve([Fixture.package(Fixture.mz())]))
        #expect(g.engineName == "mz")
        #expect(g.detection.version == "1.8.0")
        #expect(g.detection.title == "MZ Game")
        #expect(g.detection.resolutionHint == PixelSize(width: 1280, height: 720), "System.json の advanced を優先")
    }

    /// クエリ付き・ディレクトリ・存在しない main は採用しない (テストモードの混入を防ぐ)。
    @Test(arguments: ["www/index.html?test", "www/index.html#test", "www", ".", "/", "js", "www/js/main.js", "missing.html"])
    func badMainFallsBack(main: String) throws {
        var files = Fixture.mvWww()
        files["/package.json"] = #"{"main":"\#(main)"}"#
        files["/js/x.js"] = ""
        let g = try #require(engines.resolve([Fixture.package(files)]))
        #expect(try entry(g) == "www/index.html")
        let plan = try g.makeLaunchPlan(context: LaunchContext(appSupportDirectory: URL(filePath: "/tmp")))
        #expect(plan.profile.process.mainModule == "/www/index.html")
    }

    @Test func htmMainIsAccepted() throws {
        var files = Fixture.mvWww()
        files["/package.json"] = #"{"main":"www/start.htm"}"#
        files["/www/start.htm"] = Fixture.mvIndex
        #expect(try entry(#require(engines.resolve([Fixture.package(files)]))) == "www/start.htm")
    }

    /// 上限は 8MB。
    @Test func oversizedMarkerFileIsIgnored() throws {
        var files = Fixture.mvWww()
        files["/package.json"] = #"{"window":{"title":"Manifest"}}"#
        files["/www/data/System.json"] = #"{"gameTitle":"Big","pad":""# + String(repeating: "x", count: Int(EngineFiles.maxTextSize)) + #""}"#
        #expect(try #require(engines.resolve([Fixture.package(files)])).detection.title == "Manifest")
    }

    @Test(arguments: [(0, 720), (-1, 720), (1280, 16385), (99999, 99999)])
    func resolutionOutOfRangeIsIgnored(w: Int, h: Int) throws {
        var files = Fixture.mz()
        files["/data/System.json"] = #"{"gameTitle":"MZ","advanced":{"screenWidth":\#(w),"screenHeight":\#(h)}}"#
        files["/package.json"] = #"{"main":"index.html","window":{"width":"0","height":624}}"#
        #expect(try #require(engines.resolve([Fixture.package(files)])).detection.resolutionHint == nil)
        #expect(EngineFiles.size(16384, 1) == PixelSize(width: 16384, height: 1))
    }

    @Test func versionParsing() {
        #expect(NWjsRPGMakerEngine.coreVersion("// rmmz_core.js v1.10.0\n") == "1.10.0")
        #expect(NWjsRPGMakerEngine.coreVersion("// rpg_core.js v1.6.2\nUtils.RPGMAKER_VERSION = \"1.6.1\";") == "1.6.2")
        #expect(NWjsRPGMakerEngine.coreVersion("Utils.RPGMAKER_VERSION = '1.3.3';") == "1.3.3")
        #expect(NWjsRPGMakerEngine.coreVersion("nothing") == nil)
    }

    /// コアが欠けても低い信頼度で検出し、P1 で欠損を知らせる。
    @Test func missingCoreIsDetectedWithLowConfidence() throws {
        var mv = Fixture.mvWww()
        mv["/www/js/rpg_core.js"] = nil
        let g = try #require(engines.resolve([Fixture.package(mv)]))
        #expect(g.engineName == "mv")
        #expect(g.detection.confidence == 50)
        #expect(g.detection.version == nil)
        let p1 = try #require(g.preflight().first { $0.id == "missing-file" })
        #expect(p1.severity == .blocking)
        #expect(p1.details == ["www/js/rpg_core.js"])

        var mz = Fixture.mz()
        mz["/js/rmmz_core.js"] = nil
        mz["/js/main.js"] = nil
        let z = try #require(engines.resolve([Fixture.package(mz)]))
        #expect(z.engineName == "mz", "System.json の advanced で MZ と判断")
        #expect(z.preflight().first { $0.id == "missing-file" }?.details == ["js/main.js"])
    }

    @Test func tyrano() throws {
        let g = try #require(engines.resolve([Fixture.package(Fixture.tyrano(), kind: .asar)]))
        #expect(g.engineName == "tyrano")
        #expect(g.detection.title == "ティラノ")
        #expect(g.detection.resolutionHint == PixelSize(width: 1280, height: 720))
        #expect(g.detection.appRoot == .root)

        // 展開済みの resources/app
        let d = try #require(engines.resolve([Fixture.package(Fixture.tyrano(under: "/resources/app"))]))
        #expect(d.engineName == "tyrano")
        #expect(d.detection.appRoot == VirtualPath("/resources/app"))

        // TyraNode (ゲームは html/ の下)
        let t = try #require(engines.resolve([Fixture.package(Fixture.tyrano(under: "/html").merging(["/index.html": "<iframe src='html/index.html'>"]) { $1 })]))
        #expect(t.detection.appRoot == VirtualPath("/html"))

        // NW.js 版 (main が html) も見つける
        var nw = Fixture.tyrano()
        nw["/package.json"] = #"{"main":"index.html"}"#
        #expect(TyranoScriptEngine().detect(Fixture.package(nw))?.title == "ティラノ")
    }

    @Test func nothingDetectedForUnrelatedFolders() {
        for files in [["/readme.txt": ""], ["/Game.exe": "", "/Game.ini": "", "/System/x": ""], ["/index.html": "<html></html>"],
                      ["/Game.exe": "", "/Game.rgss3a": "", "/Game.ini": ""], ["/Game.exe": "", "/RGSS202J.dll": ""],
                      ["/Game.exe": "", "/Data/System.rxdata": ""], ["/RPG_RT.exe": "", "/RPG_RT.ldb": ""],
                      ["/Game.exe": "", "/Data.wolf": ""], ["/Game.exe": "", "/Data/BasicData/x": ""],
                      ["/G.exe": "", "/UnityPlayer.dll": ""], ["/G.exe": "", "/G.pck": ""], ["/G.exe": "", "/data.win": ""]] {
            #expect(engines.resolve([Fixture.package(files)]) == nil, "\(files.keys)")
        }
    }
}

@Suite struct EngineLaunchPlanTests {
    let ctx = LaunchContext(appSupportDirectory: URL(filePath: "/tmp/support"))

    @Test func mvDirectory() throws {
        let host = URL(filePath: "/games/MV")
        let pkg = Fixture.package(Fixture.mvWww(), source: host)
        let g = try #require(EngineRegistry.standard.resolve([pkg]))
        let plan = try g.makeLaunchPlan(context: ctx)
        let p = plan.profile
        #expect(plan.title == "冒険")
        #expect(plan.gameID == LaunchPlan.makeGameID(for: host))
        #expect(p.entry == VirtualPath("/www/index.html"))
        #expect(p.host == .nwjs)
        #expect(p.process == ProcessEmulation(mainModule: "/www/index.html", cwd: "/", execPath: "/Game.exe"))
        #expect(p.saveDirectory == VirtualPath("/www/save"))
        #expect(p.manifestJSON == Fixture.mvWww()["/package.json"])
        #expect(p.initialSize == PixelSize(width: 1280, height: 720))
        #expect(plan.writePolicy.resolve(VirtualPath("/www/save/file1.rpgsave")!)?.url.path(percentEncoded: false) == "/games/MV/www/save/file1.rpgsave")
        // セーブの外はコンテナ内の上書き領域へ (元のフォルダは変えない)
        let overlay = ctx.appSupportDirectory.appending(path: "Overlays/\(plan.gameID)").path(percentEncoded: false)
        #expect(plan.writePolicy.resolve(VirtualPath("/www/js/main.js")!)?.url.path(percentEncoded: false) == overlay + "/www/js/main.js")
        #expect(plan.writePolicy.resolve(VirtualPath("/save/file1.rpgsave")!)?.url.path(percentEncoded: false) == overlay + "/save/file1.rpgsave")
        #expect(plan.fs.exists("/www/js/rpg_core.js"))
    }

    /// exe 末尾 zip の MZ: 書き込み先は exe のあるフォルダ基準。
    @Test func mzInsideExe() throws {
        let exe = URL(filePath: "/games/MZ/Evening.exe")
        let pkg = Fixture.package(Fixture.mz(), kind: .zip, source: exe, host: exe.deletingLastPathComponent())
        let plan = try #require(EngineRegistry.standard.resolve([pkg])).makeLaunchPlan(context: ctx)
        let p = plan.profile
        #expect(p.entry == VirtualPath("/index.html"))
        #expect(p.process.mainModule == "/index.html")
        #expect(p.process.execPath == "/Evening.exe")
        #expect(p.saveDirectory == VirtualPath("/save"))
        #expect(plan.writePolicy.resolve(VirtualPath("/save/file1.rmmzsave")!)?.url.path(percentEncoded: false) == "/games/MZ/save/file1.rmmzsave")
        #expect(plan.gameID == LaunchPlan.makeGameID(for: exe))
    }

    @Test func tyranoAsar() throws {
        let host = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: host) }
        try Data().write(to: host.appending(path: "MyTyrano.exe"))
        let asar = host.appending(path: "resources/app.asar")
        let pkg = Fixture.package(Fixture.tyrano(), kind: .asar, source: asar, host: host)
        let plan = try #require(EngineRegistry.standard.resolve([pkg])).makeLaunchPlan(context: ctx)
        let p = plan.profile
        #expect(p.entry == VirtualPath("/index.html"))
        #expect(p.host == .electron)
        #expect(p.process == ProcessEmulation(mainModule: "/index.html", cwd: "/", execPath: "/MyTyrano.exe", platform: "win32"))
        #expect(p.saveDirectory == .root)
        #expect(plan.writePolicy.resolve(VirtualPath("/game_tyrano_data.sav")!)?.url == host.appending(path: "game_tyrano_data.sav"))
        let overlay = ctx.appSupportDirectory.appending(path: "Overlays/\(plan.gameID)").path(percentEncoded: false)
        #expect(plan.writePolicy.resolve(VirtualPath("/data/x.sav")!)?.url.path(percentEncoded: false) == overlay + "/data/x.sav")
        #expect(plan.writePolicy.resolve(VirtualPath("/index.html")!)?.url.path(percentEncoded: false) == overlay + "/index.html")
    }

    /// NW.js 版: main の HTML を entry にし、セーブは exe の隣。
    @Test func tyranoNWjs() throws {
        let host = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: host) }
        let exe = host.appending(path: "Novel.exe")
        try Data().write(to: exe)
        var files = Fixture.tyrano()
        files["/package.json"] = #"{"main":"app://./index.html","window":{"title":"ティラノ"}}"#
        let plan = try #require(EngineRegistry.standard.resolve([Fixture.package(files, kind: .zip, source: exe, host: host)])).makeLaunchPlan(context: ctx)
        let p = plan.profile
        #expect(p.entry == VirtualPath("/index.html"))
        #expect(p.host == .nwjs)
        #expect(p.process == ProcessEmulation(mainModule: "/index.html", cwd: "/", execPath: "/Novel.exe", platform: "win32"))
        #expect(plan.writePolicy.resolve(VirtualPath("/game_tyrano_data.sav")!)?.url == host.appending(path: "game_tyrano_data.sav"))

        // main が .html でも studio_api を使うエンジンなら Electron で動かす
        files["/tyrano/libs.js"] = "let path = window.studio_api.ipcRenderer.sendSync('getAppPath', {});"
        let studio = try #require(EngineRegistry.standard.resolve([Fixture.package(files, kind: .zip, source: exe, host: host)])).makeLaunchPlan(context: ctx)
        #expect(studio.profile.host == .electron && studio.profile.entry == VirtualPath("/index.html"))
    }

    /// 展開済みの resources/app: 仮想 FS のルートはアプリルート、セーブは exe のあるフォルダ。
    @Test func tyranoUnpackedDirectory() throws {
        let host = URL(filePath: "/games/T")
        var files = Fixture.tyrano(under: "/resources/app")
        files["/Game.exe"] = ""
        let plan = try #require(EngineRegistry.standard.resolve([Fixture.package(files, source: host)])).makeLaunchPlan(context: ctx)
        #expect(plan.fs.exists("/tyrano/libs.js"))
        #expect(!plan.fs.exists("/resources"))
        #expect(plan.profile.process.execPath == "/Game.exe")
        #expect(plan.writePolicy.resolve(VirtualPath("/a.sav")!)?.url.path(percentEncoded: false) == "/games/T/a.sav")
    }
}

@Suite struct PreflightTests {
    @Test func mvPluginsAndScripts() throws {
        let host = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: host) }
        var files = Fixture.mvWww()
        files["/www/js/libs/pixi.js"] = nil
        files["/www/js/plugins.js"] = """
            // Generated by RPG Maker.
            var $plugins =
            [
            {"name":"Present","status":true,"description":"[x]","parameters":{"a":"]"}},
            {"name":"Missing","status":true,"description":"","parameters":{}},
            {"name":"Disabled","status":false,"description":"","parameters":{}},
            {"name":"AudioStreaming","status":true,"description":"","parameters":{}}
            ];
            """
        files["/www/js/plugins/Present.js"] = ""
        files["/www/js/plugins/AudioStreaming.js"] = ""
        let g = try #require(EngineRegistry.standard.resolve([Fixture.package(files, source: host)]))
        let issues = Dictionary(uniqueKeysWithValues: g.preflight().map { ($0.id, $0) })
        #expect(issues["missing-file"]?.details == ["www/js/libs/pixi.js"], "コメントアウトされた fpsmeter.js は数えない")
        #expect(issues["missing-plugin"]?.details == ["Missing"])
        #expect(issues["missing-plugin"]?.severity == .warning)
        #expect(issues["child-process"]?.details == ["AudioStreaming"])
        #expect(issues["child-process"]?.severity == .info)
        #expect(issues["save-not-writable"] == nil, "www/save が無くても祖先が書き込めれば良い")
        #expect(issues["unknown-core-version"] == nil)
        #expect(issues.count == 3)
    }

    @Test func mzMainScriptsAndCleanGame() throws {
        let host = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: host) }
        let clean = try #require(EngineRegistry.standard.resolve([Fixture.package(Fixture.mz(), source: host)]))
        #expect(clean.preflight().isEmpty, "main.js のコメント行の js/libs/commented-out.js は数えない")

        var files = Fixture.mz()
        files["/js/libs/effekseer.wasm"] = nil
        let g = try #require(EngineRegistry.standard.resolve([Fixture.package(files, source: host)]))
        #expect(g.preflight().map(\.id) == ["missing-file"])
        #expect(g.preflight().first?.details == ["js/libs/effekseer.wasm"])
    }

    @Test func mzMainJsCommentsAreIgnored() throws {
        var files = Fixture.mz()
        files["/js/main.js"] = """
            /* "js/libs/block.js",
               "js/libs/block2.js" */
            const scriptUrls = [
                "js/libs/pixi.js", // "js/libs/trailing.js"
                "js/rmmz_core.js", /* "js/libs/inline.js" */
                "js/plugins.js"
            ];
            """
        let g = try #require(EngineRegistry.standard.resolve([Fixture.package(files, source: FileManager.default.temporaryDirectory)]))
        #expect(g.preflight().isEmpty)
        files["/js/plugins.js"] = nil
        let g2 = try #require(EngineRegistry.standard.resolve([Fixture.package(files, source: FileManager.default.temporaryDirectory)]))
        #expect(g2.preflight().first { $0.id == "missing-file" }?.details == ["js/plugins.js"])
    }

    @Test func unknownCoreVersion() throws {
        var files = Fixture.mz()
        files["/js/rmmz_core.js"] = "// unknown"
        let g = try #require(EngineRegistry.standard.resolve([Fixture.package(files, source: FileManager.default.temporaryDirectory)]))
        #expect(g.preflight().first { $0.id == "unknown-core-version" }?.severity == .warning)
    }

    @Test func saveNotWritable() throws {
        let host = try Fixture.tempDir()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: host.path(percentEncoded: false))
            try? FileManager.default.removeItem(at: host)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: host.path(percentEncoded: false))
        let mv = try #require(EngineRegistry.standard.resolve([Fixture.package(Fixture.mvWww(), source: host)]))
        #expect(mv.preflight().first { $0.id == "save-not-writable" }?.details == [host.appending(path: "www/save", directoryHint: .isDirectory).path(percentEncoded: false)])
        let ty = try #require(EngineRegistry.standard.resolve([Fixture.package(Fixture.tyrano(), kind: .asar, source: host)]))
        #expect(ty.preflight().map(\.id) == ["save-not-writable"])
    }

    @Test func tyranoMissingScript() throws {
        var files = Fixture.tyrano()
        files["/tyrano/libs.js"] = nil
        files["/tyrano/other.js"] = ""
        let g = try #require(EngineRegistry.standard.resolve([Fixture.package(files, kind: .asar, source: FileManager.default.temporaryDirectory)]))
        #expect(g.preflight().first?.details == ["tyrano/libs.js"])
    }
}
