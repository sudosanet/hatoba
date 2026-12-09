import Foundation
@testable import HatobaKit
import HatobaTestSupport
import Testing
@testable import HatobaWeb

/// `HATOBA_UPSCALE_GAMES`: MV/MZ のゲームフォルダの**コピー**と、その `img/pictures` の画像の名前 (幅か高さが 200 以上)。
/// `フォルダ#名前` を `;` で区切って並べる。
nonisolated private let upscaleGames: [(folder: URL, picture: String)] =
    (ProcessInfo.processInfo.environment["HATOBA_UPSCALE_GAMES"] ?? "").split(separator: ";").compactMap {
        let p = $0.split(separator: "#", maxSplits: 1)
        return p.count == 2 ? (URL(filePath: String(p[0])), String(p[1])) : nil
    }

/// `HATOBA_UPSCALE_TYRANO`: ティラノのゲームフォルダの**コピー** (公式のサンプルのように data/bgimage/room.jpg と data/fgimage/chara/yamato/happy.png がある)。
nonisolated private let upscaleTyrano = ProcessInfo.processInfo.environment["HATOBA_UPSCALE_TYRANO"].map { URL(filePath: $0) }

@Suite(.serialized) struct RealUpscaleTests {
    enum Mode: String, CaseIterable { case off, on, wait }

    /// オンなら描く解像度が上がり、ピクチャのテクスチャが 2 倍の画素になる (大きさは同じ)。オフなら何も変わらない。
    /// 待つ設定でも、拡大が遅ければ元の画像で出て止まらない。
    @Test(.enabled(if: !upscaleGames.isEmpty), .timeLimit(.minutes(10)), arguments: Mode.allCases)
    func picturesAreUpscaled(mode: Mode) async throws {
        let on = mode != .off
        for (folder, picture) in upscaleGames {
            let tmp = FileManager.default.temporaryDirectory.appending(path: "hatoba-rut-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: tmp) }
            let launcher = GameLauncher(locator: GameLocator(openers: .standard), engines: .standard)
            var plan = try launcher.resolve(folder: folder).makeLaunchPlan(context: LaunchContext(appSupportDirectory: tmp))
            plan.writePolicy.rules = plan.writePolicy.rules.map { var r = $0; r.realDirectory = tmp.appending(path: UUID().uuidString); return r }
            let game = try WebGame(plan: plan, backup: NoSaveBackup(), dataStore: .nonPersistent(),
                                   upscale: on ? GameUpscale(upscaler: ImageUpscaler(directory: tmp.appending(path: "Upscale")), wait: mode == .wait) : nil)
            let log = MessageLog()
            game.delegate = log
            game.load()
            defer { game.stop() }
            func js(_ body: String) async -> String { ((try? await game.page.callJavaScript(body)) as? String) ?? "nil" }
            // 画面外のページは requestAnimationFrame が止まるので、ゲームの時計はテストが進める
            func until(_ expr: String, _ seconds: Double) async -> Bool {
                await waitUntil(seconds) {
                    (try? await game.page.callJavaScript("""
                        if (typeof Graphics !== 'undefined' && Graphics._app) for (let i = 0; i < 10; i++) Graphics._app.ticker.update(performance.now() + i * 17);
                        else if (typeof SceneManager !== 'undefined' && SceneManager._scene !== undefined) SceneManager.updateMain();
                        return !!(\(expr))
                        """)) as? Bool ?? false
                }
            }
            try #require(await until("typeof SceneManager !== 'undefined' && SceneManager._scene && !(SceneManager._scene instanceof Scene_Boot) && SceneManager._scene.isReady()", 60),
                         "\(folder.lastPathComponent) が始まらない: \(log.uncaught.prefix(3))")
            let name = String(data: try JSONEncoder().encode(picture), encoding: .utf8)!
            _ = await js("window.__b = ImageManager.loadPicture(\(name)); window.__s = new Sprite(window.__b); SceneManager._scene.addChild(window.__s); return ''")
            try #require(await until("window.__b.isReady()", 20), "\(picture) が読めない")
            // Debug ビルドの waifu2x は Release の 30 倍ほど遅く、タイトルで読んだ画像から順に 1 枚ずつ作るので長めに待つ
            if on { _ = await until("window.__b._hatobaUpscale === 2", 240) }
            let state = await js("""
                const G = Graphics, rd = G._app ? G._app.renderer : G._renderer, b = window.__b, bt = b._baseTexture, s = window.__s;
                return JSON.stringify({ canvas: G._canvas.width / G._width, resolution: rd.resolution, screen: rd.screen.width === G._width,
                    size: [b.width, b.height, s.width, s.height, bt.width], real: bt.realWidth / b.width, frame: s.texture.frame.width === b.width,
                    mark: b._hatobaUpscale ?? null })
                """)
            struct State: Decodable { var canvas, resolution, real: Double; var screen, frame: Bool; var size: [Double]; var mark: Int? }
            let s = try JSONDecoder().decode(State.self, from: Data(state.utf8))
            let where_ = "\(folder.lastPathComponent) \(state) \(log.uncaught.prefix(3))"
            #expect(s.screen && s.frame && Set(s.size[0...1]) == Set(s.size[2...3]) && s.size[0] == s.size[4], "大きさが変わった: \(where_)")
            if on {
                #expect(s.resolution > 1 && s.canvas == s.resolution, "描く解像度が上がらない: \(where_)")
                #expect(s.real == 2 && s.mark == 2, "テクスチャが 2 倍にならない: \(where_)")
                let cached = try FileManager.default.subpathsOfDirectory(atPath: tmp.appending(path: "Upscale").path).filter { $0.hasSuffix(".png") }
                #expect(cached.count >= 1, "キャッシュがない")
            } else {
                #expect(s.resolution == 1 && s.canvas == 1 && s.real == 1 && s.mark == nil, "オフなのに変わった: \(where_)")
            }
        }
    }

    /// ティラノの背景と立ち絵が CSS で 2 倍の画像になり、見た目の大きさは変わらず、セーブに入るレイヤーの HTML も変わらない。
    @Test(.enabled(if: upscaleTyrano != nil), .timeLimit(.minutes(5)))
    func tyranoImagesAreUpscaled() async throws {
        let folder = try #require(upscaleTyrano)
        let tmp = FileManager.default.temporaryDirectory.appending(path: "hatoba-rut-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let launcher = GameLauncher(locator: GameLocator(openers: .standard), engines: .standard)
        var plan = try launcher.resolve(folder: folder).makeLaunchPlan(context: LaunchContext(appSupportDirectory: tmp))
        plan.writePolicy.rules = plan.writePolicy.rules.map { var r = $0; r.realDirectory = tmp.appending(path: UUID().uuidString); return r }
        let game = try WebGame(plan: plan, backup: NoSaveBackup(), dataStore: .nonPersistent(),
                               upscale: GameUpscale(upscaler: ImageUpscaler(directory: tmp.appending(path: "Upscale"))))
        let log = MessageLog()
        game.delegate = log
        game.load()
        defer { game.stop() }
        func js(_ body: String) async -> String { ((try? await game.page.callJavaScript(body)) as? String) ?? "nil" }
        func until(_ expr: String, _ seconds: Double) async -> Bool {
            await waitUntil(seconds) { (try? await game.page.callJavaScript("return !!(\(expr))")) as? Bool ?? false }
        }
        try #require(await until("window.TYRANO?.kag?.ftag?.array_tag?.length > 0", 60), "ティラノが始まらない: \(log.uncaught.prefix(3))")
        // 背景と立ち絵を、ゲームと同じ要素の作りで出す (シナリオは進めない)
        _ = await js("""
            // ゲームのシナリオが base レイヤーを書き換えるので、背景もテスト用の要素に置く
            const bg = $('<div class="hatoba-test-bg" style="width:100px;height:100px">').css('background-image', 'url(./data/bgimage/room.jpg)');
            const img = $('<img src="./data/fgimage/chara/yamato/happy.png" class="hatoba-test">');
            TYRANO.kag.layer.getLayer('0', 'fore').append(bg).append(img).show();
            return '';
            """)
        try #require(await until("document.querySelector('.hatoba-test').complete && document.querySelector('.hatoba-test').naturalWidth > 0", 20))
        let before = await js("const r = document.querySelector('.hatoba-test').getBoundingClientRect(); return r.width + 'x' + r.height")
        let done = await until("""
            getComputedStyle(document.querySelector('.hatoba-test')).content.includes('blob:')
              && getComputedStyle(document.querySelector('.hatoba-test-bg')).backgroundImage.includes('blob:')
            """, 240)
        let after = await js("const r = document.querySelector('.hatoba-test').getBoundingClientRect(); return r.width + 'x' + r.height")
        let html = await js("return TYRANO.kag.layer.getLayer('0', 'fore')[0].outerHTML")
        #expect(done, "2 倍の画像にならない: \(log.uncaught.prefix(3))")
        #expect(before == after, "大きさが変わった: \(before) → \(after)")
        #expect(!html.contains("blob:") && html.contains("room.jpg"), "レイヤーの HTML が変わった: \(html.prefix(600))")
        let cached = try FileManager.default.subpathsOfDirectory(atPath: tmp.appending(path: "Upscale").path).filter { $0.hasSuffix(".png") }
        #expect(cached.count >= 2, "キャッシュが \(cached.count) 枚")
    }
}
