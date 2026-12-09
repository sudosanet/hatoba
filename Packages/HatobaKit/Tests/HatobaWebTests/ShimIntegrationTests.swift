import Foundation
@testable import HatobaKit
import HatobaTestSupport
import Testing
import WebKit
@testable import HatobaWeb

/// Package.swift を変えずに HatobaKitTests のベクタを読む。
enum TestFiles {
    static let dir = URL(filePath: #filePath).deletingLastPathComponent()
    static let vectors = dir.appending(path: "../HatobaKitTests/Vectors").standardized
}

final class MessageLog: WebGameDelegate {
    var messages: [BridgeMessage] = []
    var external: [URL] = []
    var alerts: [String] = []
    func webGame(_ game: WebGame, didReceive message: BridgeMessage) { messages.append(message) }
    func webGame(_ game: WebGame, alert message: String) async { alerts.append(message) }
    func webGame(_ game: WebGame, openExternal url: URL) { external.append(url) }

    var uncaught: [String] {
        messages.compactMap { if case .console(let l, let t) = $0, l == "uncaught" || l == "unhandledrejection" { t } else { nil } }
    }
    var resolution: (Int, Int)? {
        for m in messages { if case .resolution(let w, let h) = m { return (w, h) } }
        return nil
    }
}

func encodeMessage(_ m: BridgeMessage) -> JSONValue {
    let o: [String: JSONValue] = switch m {
    case .console(let l, let t): ["type": .string("console"), "level": .string(l), "text": .string(t)]
    case .resolution(let w, let h): ["type": .string("resolution"), "width": .number(Double(w)), "height": .number(Double(h))]
    case .windowClose: ["type": .string("window.close")]
    case .windowResize(let w, let h): ["type": .string("window.resize"), "width": .number(Double(w)), "height": .number(Double(h))]
    case .unknown(let t): ["type": .string("unknown"), "name": .string(t)]
    }
    return .object(o)
}

func waitUntil(_ seconds: Double, _ cond: () async -> Bool) async -> Bool {
    let end = ContinuousClock.now + .seconds(seconds)
    while ContinuousClock.now < end {
        if await cond() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return await cond()
}

func makeGame(fs: any GameFileSystem, entry: String, saveVirtual: String, saveReal: URL, manifest: String?,
              env: [String: String] = [:], host: ShimHost = .nwjs, platform: String = "darwin",
              scope: WritePolicy.Scope = .subtree, translation: GameTranslation? = nil) throws -> (WebGame, MessageLog) {
    let profile = WebRuntimeProfile(
        entry: VirtualPath(entry)!, host: host,
        process: ProcessEmulation(mainModule: entry, execPath: "/Game.exe", platform: platform, env: env), manifestJSON: manifest,
        saveDirectory: VirtualPath(saveVirtual)!, initialSize: PixelSize(width: 816, height: 624))
    let plan = LaunchPlan(gameID: "0123456789abcdef", title: "test", fs: fs,
                          writePolicy: WritePolicy(rules: [.init(virtualPrefix: VirtualPath(saveVirtual)!, scope: scope, realDirectory: saveReal)]),
                          profile: profile, source: saveReal)
    let game = try WebGame(plan: plan, backup: NoSaveBackup(), dataStore: .nonPersistent(), translation: translation)
    let log = MessageLog()
    game.delegate = log
    game.load()
    return (game, log)
}

func pageLoaded(_ game: WebGame) async -> Bool {
    (try? await game.page.callJavaScript("return document.readyState === 'complete' && typeof window.require === 'function'")) as? Bool ?? false
}

@Suite(.serialized) struct ShimIntegrationTests {
    /// セーブを書かないテストのセーブの場所。
    let none = TempDir()

    /// 順に評価する (fs は前の結果に依存する)。
    static let apiCases: [(String, String)] = [
        // 起動時の値 (テストモードで起動させない)
        ("location.search", #""""#),
        ("[process.argv.length, process.mainModule.filename, process.cwd(), process.execPath, process.platform, process.env.HATOBA_TEST]",
         #"[0,"/www/index.html","/","/Game.exe","darwin","1"]"#),
        ("(a => a.argv.length + a.fullArgv.length + a.filteredArgv.length)(require('nw.gui').App)", "0"),
        ("[require('nw.gui').App.dataPath, require('nw.gui').App.manifest.main, require('os').homedir()]", #"["/www/save","www/index.html","/www/save"]"#),
        ("[typeof require, typeof process, typeof nw, global === window]", #"["function","object","object",true]"#),
        // Chrome と同じく getImageData の NaN は 0 として読む (MV の getPixel(NaN, y))
        ("document.createElement('canvas').getContext('2d').getImageData(NaN, Infinity, 1, 1).data.length", "4"),
        ("require('node:path') === require('path')", "true"),
        ("require(require('path').join(process.cwd(), 'www/js/libs/hasher.js'))(21)", #""42:hasher.js""#),
        ("require('./js/libs/hasher') === require('/www/js/libs/hasher.js')", "true"),
        ("require('zipper')", #"{"dir":"/node_modules/zipper/lib","data":7}"#),
        ("code(() => require('no-such-module'))", #""MODULE_NOT_FOUND""#),
        // child_process は常に無効
        ("(cp => [code(() => cp.execSync('true')) !== 'no error', typeof cp.spawn('ls').on, cp.spawnSync('ls').status])(require('child_process'))",
         #"[true,"function",null]"#),
        (#"[require('path').resolve('www/save'), require('path').resolve('www\\save\\f.rpgsave'), require('path').join('www\\save', 'x')]"#,
         #"["/www/save","/www/save/f.rpgsave","www/save/x"]"#),
        ("require('util').format('%s=%d', 'a', 3, 'x')", #""a=3 x""#),
        ("(E => { function Old() { E.call(this) } require('util').inherits(Old, E); return typeof new Old().on('x', () => {}).emit })(require('events'))", #""function""#),
        ("[fs.existsSync('/www/index.html'), fs.existsSync('/www/nope')]", "[true,false]"),
        ("fs.readFileSync('/www/data/System.json', 'utf8')", #""{}""#),
        ("(b => [b.length, b.toString(), Buffer.isBuffer(b), require('buffer').Buffer === Buffer])(fs.readFileSync('/www/index.html'))",
         #"[13,"<html></html>",true,true]"#),
        ("code(() => fs.readFileSync('/www/nope.txt'))", #""ENOENT""#),
        ("code(() => fs.writeFileSync('/www/js/evil.js', 'x'))", #""EROFS""#),
        ("""
         (() => { fs.mkdirSync('/www/save/api', { recursive: true }); fs.writeFileSync('/www/save/api/b.txt', 'b');
           fs.writeFileSync('/www/save/api/a.txt', 'こんにちは'); return [fs.readdirSync('/www/save/api'), fs.readFileSync('/www/save/api/a.txt', 'utf8')] })()
         """, #"[["a.txt","b.txt"],"こんにちは"]"#),
        // 日本語・空白・+・% の名前も URL を通って戻る。NFD で引いても同じファイル
        ("""
         (() => { const n = 'セーブ 1+2%が.txt'; fs.mkdirSync('/www/save/名前'); fs.writeFileSync('/www/save/名前/' + n, 'x');
           return [fs.readdirSync('/www/save/名前'), fs.readFileSync('/www/save/名前/' + n.normalize('NFD'), 'utf8')] })()
         """, #"[["セーブ 1+2%が.txt"],"x"]"#),
        ("(() => { fs.writeFileSync('/www/save/api/bin', Uint8Array.from({ length: 256 }, (_, i) => i)); return [...fs.readFileSync('/www/save/api/bin')].every((v, i) => v === i) })()", "true"),
        ("(() => { fs.writeFileSync('/www/save/api/b64', 'YWJj', 'base64'); return fs.readFileSync('/www/save/api/b64', 'utf8') })()", #""abc""#),
        ("(() => { fs.appendFileSync('/www/save/api/b.txt', '2'); return fs.readFileSync('/www/save/api/b.txt', 'utf8') })()", #""b2""#),
        ("(s => [fs.statSync('/www/save').isDirectory(), s.isFile(), s.size, s.mtime instanceof Date])(fs.statSync('/www/index.html'))", "[true,true,13,true]"),
        ("(() => { fs.renameSync('/www/save/api/b.txt', '/www/save/api/c.txt'); return fs.readdirSync('/www/save/api') })()", #"["a.txt","b64","bin","c.txt"]"#),
        ("(() => { const fd = fs.openSync('/www/save/api/log.txt', 'a'); fs.writeSync(fd, 'x'); fs.writeSync(fd, 'y'); fs.closeSync(fd); return [fs.readFileSync('/www/save/api/log.txt', 'utf8'), code(() => fs.closeSync(fd))] })()",
         #"["xy","EBADF"]"#),
        ("(() => { fs.cpSync('/www/save/api', '/www/save/cp', { recursive: true }); fs.rmSync('/www/save/cp/bin'); fs.rmSync('/www/save/nope', { force: true }); return fs.readdirSync('/www/save/cp') })()",
         #"["a.txt","b64","c.txt","log.txt"]"#),
        ("(() => { fs.rmSync('/www/save/cp', { recursive: true }); return fs.existsSync('/www/save/cp') })()", "false"),
        ("await new Promise(r => fs.createReadStream('/www/save/api/a.txt').pipe(fs.createWriteStream('/www/save/api/s.txt')).on('finish', () => r(fs.readFileSync('/www/save/api/s.txt', 'utf8'))))",
         #""こんにちは""#),
        ("await require('fs/promises').readFile('/www/save/api/c.txt', 'utf8')", #""b2""#),
        ("(u => [u.parse('http://127.0.0.1:8080/a?b=1').port, u.fileURLToPath('file:///www/a%20b')])(require('url'))", #"["8080","/www/a b"]"#),
        ("(() => { fs.unlinkSync('/www/save/api/c.txt'); return fs.existsSync('/www/save/api/c.txt') })()", "false"),
        ("code(() => fs.rmdirSync('/www/save/api'))", #""ENOTEMPTY""#),
        // ファイル名の % は Chrome と同じくそのまま (MV の loadBitmap は encodeURIComponent しない経路がある)
        ("await Promise.all(['img/a%(6).txt', 'img/あ%(6).txt', 'img/a%25(6).txt'].map(u => fetch(u).then(r => r.ok ? r.text() : r.status)))", #"["p","q","p"]"#),
        // WebKit に無い requestIdleCallback
        ("await new Promise(r => { cancelIdleCallback(undefined); cancelIdleCallback(requestIdleCallback(() => r('canceled'))); requestIdleCallback(d => r(typeof d.timeRemaining()), { timeout: 100 }) })", #""number""#),
        ("require('crypto').createHash('sha256').update('a').update('bc').digest('base64')", #""ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=""#),
        ("require('crypto').createHash('sha256').update('あ').digest('hex')", #""dc5a4d3d82f7e15792959dc661538ae0e541ce66494516f5c9cfd9cd3308494d""#),
        ("require('crypto').createHash('sha1').update(new Uint8Array([97, 98, 99])).digest('hex')", #""a9993e364706816aba3e25717850c26c9cd0d89d""#),
        ("require('crypto').createHash('md5').update('abc').digest().length", "16"),
        ("code(() => require('crypto').createHash('crc32').update('x').digest())", #""EINVAL""#),
        ("(b => [b.length, b.subarray(65536).some(v => v)])(require('crypto').randomBytes(100000))", "[100000,true]"),   // getRandomValues は 1 回 64KiB まで
        // nw.Window の最前面固定・移動は何もしない
        ("(w => { w.setAlwaysOnTop(true); w.moveTo(0, 0); w.title = 'shim-tests'; w.toggleFullscreen(); return typeof w.on })(require('nw.gui').Window.get())",
         #""function""#),
    ]

    @Test func shimAPI() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "hatoba-shim-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let manifest = #"{"main":"www/index.html"}"#
        let (game, log) = try makeGame(fs: InMemoryFileSystem(text: [
            "/package.json": manifest, "/www/index.html": "<html></html>", "/www/data/System.json": "{}",
            "/www/js/libs/hasher.js": "const sub = require('./sub'); module.exports = n => sub.twice(n) + ':' + require('path').basename(__filename);",
            "/www/js/libs/sub.js": "exports.twice = n => n * 2;",
            "/node_modules/zipper/package.json": #"{"main":"lib/main.js"}"#,
            "/node_modules/zipper/lib/main.js": "module.exports = { dir: __dirname, data: require('../data.json').v };",
            "/node_modules/zipper/data.json": #"{"v":7}"#,
            // 正しいエスケープでない % を含むファイル名
            "/www/img/a%(6).txt": "p", "/www/img/あ%(6).txt": "q",
        ]),
                                       entry: "/www/index.html", saveVirtual: "/www/save", saveReal: tmp, manifest: manifest,
                                       env: ["HATOBA_TEST": "1"])
        defer { game.stop() }
        #expect(await waitUntil(10) { await pageLoaded(game) }, "ページとシムが読み込まれる")

        // JS の例外は Swift に message しか届かないので、errno は値で返す
        _ = try await game.page.callJavaScript("""
            window.code = f => { try { f(); return 'no error' } catch (e) { return e.code } };
            window.fs = require('fs');
            """)
        for (js, expected) in Self.apiCases {
            let got = try? await game.page.callJavaScript("return JSON.stringify(\(js))") as? String
            #expect(got == expected, "\(js)")
        }

        _ = await waitUntil(2) { game.page.title == "shim-tests" }
        #expect(game.page.title == "shim-tests", "nw.Window.title は document.title になる")
        #expect(log.messages.contains { if case .console(_, let t) = $0 { t.contains("child_process.execSync blocked") } else { false } })

        // Graphics が後から class で定義されても解像度を通知する (コアを class に書き換えたゲームがある)
        _ = try await game.page.callJavaScript("""
            const s = document.createElement('script');
            s.textContent = 'class Graphics { static initialize(w, h) { this._width = w; this._height = h } static _updateAllElements() {} }; Graphics._width = 0; Graphics._height = 0;'
              + 'setTimeout(() => Graphics.initialize(1280, 720), 200);';
            document.head.append(s);
            """)
        #expect(await waitUntil(5) { log.resolution != nil })
        #expect(log.resolution.map { [$0.0, $0.1] } == [1280, 720])
        #expect(log.uncaught.isEmpty, "\(log.uncaught)")
    }

    @Test func controlSurvivesReload() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "hatoba-ctl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let (game, _) = try makeGame(fs: InMemoryFileSystem(text: ["/index.html": "<html><body><canvas></canvas></body></html>"]),
                                     entry: "/index.html", saveVirtual: "/save", saveReal: tmp, manifest: nil)
        defer { game.stop() }
        #expect(await waitUntil(10) { await pageLoaded(game) })
        let probe = """
            const c = new AudioContext(), g = c.createOscillator().connect(c.destination);   // connect は繋いだ先を返す
            const a = document.createElement('audio'); a.play().catch(() => {});
            return JSON.stringify([g.gain?.value, a.muted, getComputedStyle(document.querySelector('canvas')).imageRendering]);
            """
        try await game.setControl(muted: true, pixelated: true)
        #expect(try await game.page.callJavaScript(probe) as? String == #"[0,true,"pixelated"]"#)
        game.reload()
        #expect(await waitUntil(10) { (try? await game.page.callJavaScript("return window.__hatobaControl.get().muted") as? Bool) == true })
        #expect(await waitUntil(5) { (try? await game.page.callJavaScript(probe) as? String) == #"[0,true,"pixelated"]"# })
        try await game.setControl(muted: false, pixelated: false)
        #expect(try await game.page.callJavaScript(probe) as? String == #"[1,false,"auto"]"#)
        #expect(try await game.screenshot().starts(with: [0x89, 0x50, 0x4E, 0x47]), "スクリーンショットは PNG")
    }

    /// 止めたらページを捨てる (閉じたあとも音が鳴り続けないように)。
    @Test func stopUnloadsPage() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "hatoba-stop-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let (game, _) = try makeGame(fs: InMemoryFileSystem(text: ["/index.html": "<html><body></body></html>"]),
                                     entry: "/index.html", saveVirtual: "/save", saveReal: tmp, manifest: nil)
        #expect(await waitUntil(10) { await pageLoaded(game) })
        game.stop()
        #expect(await waitUntil(10) { game.page.url?.absoluteString == "about:blank" && !game.page.isLoading })
    }

    /// 不正 (nil) と `.unknown` は delegate へ渡らない。
    @Test func messageVectorsThroughPostMessage() async throws {
        let data = try Data(contentsOf: TestFiles.vectors.appending(path: "messages.json"))
        let cases = try #require(JSONValue.parse(data)?["cases"]?.array)
        let expected = cases.compactMap { c -> JSONValue? in
            guard let e = c["expect"], e != .null, e["type"] != .string("unknown") else { return nil }
            return e
        }
        let (game, _) = try makeGame(fs: InMemoryFileSystem(text: ["/index.html": "<html></html>"]), entry: "/index.html",
                                     saveVirtual: "/save", saveReal: none.url,
                                     manifest: nil)
        defer { game.stop() }
        #expect(await waitUntil(10) { await pageLoaded(game) })
        let log = MessageLog()
        game.delegate = log
        // 最後に目印を送り、それが届くまで待つ (届かないはずのものが来ていないかを見るため)
        _ = try await game.page.callJavaScript("""
            JSON.parse(vectors).cases.forEach(c => webkit.messageHandlers.hatoba.postMessage(JSON.stringify(c.body)));
            webkit.messageHandlers.hatoba.postMessage(JSON.stringify({ type: 'console', text: 'end' }));
            """, arguments: ["vectors": String(decoding: data, as: UTF8.self)])
        let end = BridgeMessage.console(level: "log", text: "end")
        #expect(await waitUntil(5) { log.messages.last == end })
        #expect(log.messages.dropLast().map(encodeMessage) == expected)
        print("messages.json via postMessage: \(log.messages.count)/\(expected.count) delivered")
    }

    @Test(arguments: [ShimHost.nwjs, .electron]) func domWindowCloseIsForwarded(host: ShimHost) async throws {
        let (game, log) = try makeGame(fs: InMemoryFileSystem(text: ["/index.html": "<html></html>"]), entry: "/index.html",
                                       saveVirtual: "/save", saveReal: none.url,
                                       manifest: nil, host: host)
        defer { game.stop() }
        #expect(await waitUntil(10) { await pageLoaded(game) })
        _ = try await game.page.callJavaScript("window.close()")
        #expect(await waitUntil(5) { log.messages.contains { if case .windowClose = $0 { true } else { false } } })
    }

    /// http / https / mailto だけデリゲートへ渡り、ページは移らない。
    @Test func externalNavigationGoesToDelegate() async throws {
        let (game, log) = try makeGame(fs: InMemoryFileSystem(text: ["/index.html": "<html><body><a id=a href='https://example.com/anchor'>a</a></body></html>"]),
                                       entry: "/index.html", saveVirtual: "/save",
                                       saveReal: none.url, manifest: nil)
        defer { game.stop() }
        #expect(await waitUntil(10) { await pageLoaded(game) })
        _ = try await game.page.callJavaScript("""
            window.marker = 'kept';
            const shell = require('nw.gui').Shell;
            const steps = [
              () => shell.openExternal('https://example.com/shell'),
              () => shell.openExternal('file:///etc/hosts'),
              () => shell.openExternal('hatoba://0123456789abcdef/index.html'),
              () => shell.openExternal('relative.html'),
              () => document.getElementById('a').click(),
              () => location.assign('mailto:a@example.com'),
              () => location.assign('ftp://example.com/x'),
              () => shell.openExternal('https://example.com/end'),   // 目印
            ];
            steps.forEach((f, i) => setTimeout(f, 300 * i));
            """)
        #expect(await waitUntil(10) { log.external.last?.absoluteString == "https://example.com/end" })
        #expect(log.external.dropLast().map(\.absoluteString) == ["https://example.com/shell", "https://example.com/anchor", "mailto:a@example.com"])
        #expect(try await game.page.callJavaScript("return window.marker") as? String == "kept", "ページは移らない")
    }

    @Test func bootstrapSurvivesBrokenManifest() throws {
        let profile = WebRuntimeProfile(entry: .root, host: .nwjs, process: ProcessEmulation(mainModule: "/index.html"),
                                        manifestJSON: "{broken</script>", saveDirectory: .root,
                                        initialSize: PixelSize(width: 1, height: 1))
        let s = try ShimLoader.bootstrap(profile)
        #expect(s.contains("\"manifest\":{}"))
        #expect(s.contains("\"host\":\"nwjs\""))
        #expect(try ShimLoader.source().contains("TyranoErectron"), "ビルドした shim.js がリソースにある")
    }
}
