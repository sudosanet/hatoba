import Foundation
@testable import HatobaKit
import HatobaTestSupport
import Synchronization
import Testing
@testable import HatobaWeb

/// 1 文字を 1 語にして途中経過を返す。画面外のページは 1 秒ごとにしか進まないので、会話はゆっくり訳す。
final class WordsTranslator: GameTranslating {
    let requests = Mutex<[TranslationRequest]>([])

    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, any Error> {
        requests.withLock { $0.append(request) }
        let words = ["EN:"] + request.text.indices.enumerated().map { "word\($0.offset)" }
        let fast = request.kind != .message
        return AsyncThrowingStream { c in
            Task {
                for n in 1...words.count where !fast || n == words.count {
                    try? await Task.sleep(for: .milliseconds(fast ? 5 : 60))
                    c.yield(words.prefix(n).joined(separator: " "))
                }
                c.finish()
            }
        }
    }
}

/// `HATOBA_TRANSLATE_TYRANO`: ティラノのゲームフォルダ (公式のサンプルなど) の**コピー**。
nonisolated private let translateTyrano = ProcessInfo.processInfo.environment["HATOBA_TRANSLATE_TYRANO"].map { URL(filePath: $0) }

/// `HATOBA_TRANSLATE_RPG`: サンプル (Samples/HatobaSample を `ja` で組み立てたもの) の**コピー**。
nonisolated private let translateRPG = ProcessInfo.processInfo.environment["HATOBA_TRANSLATE_RPG"].map { URL(filePath: $0) }

@Suite(.serialized) struct RealTranslationTests {
    /// 色を付けた名前だけの 1 行目 (\\C[6]ミオ\\C[0]) は名前として訳し、本文とつなげない。
    @Test(.enabled(if: translateRPG != nil), .timeLimit(.minutes(3)))
    func rpgNameLineStaysOnItsOwnLine() async throws {
        let folder = try #require(translateRPG)
        let tmp = FileManager.default.temporaryDirectory.appending(path: "hatoba-rtt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let launcher = GameLauncher(locator: GameLocator(openers: .standard), engines: .standard)
        var plan = try launcher.resolve(folder: folder).makeLaunchPlan(context: LaunchContext(appSupportDirectory: tmp))
        plan.writePolicy.rules = plan.writePolicy.rules.map { var r = $0; r.realDirectory = tmp.appending(path: UUID().uuidString); return r }
        let words = WordsTranslator()
        let game = try WebGame(plan: plan, backup: NoSaveBackup(), dataStore: .nonPersistent(),
                               translation: GameTranslation(translator: words, target: "en", images: false))
        let log = MessageLog()
        game.delegate = log
        game.load()
        defer { game.stop() }
        // 始めるとすぐミオが話しかける (自動実行)。画面外のページは requestAnimationFrame が止まるので、ゲームの時計はテストが進める
        let shown = await waitUntil(90) {
            (try? await game.page.callJavaScript("""
                if (typeof SceneManager !== 'undefined' && SceneManager._scene !== undefined) for (let i = 0; i < 5; i++) SceneManager.updateMain();
                return !!$gameMessage?._texts?.[1]?.startsWith('EN:')
                """)) as? Bool ?? false
        }
        let texts = (try? await game.page.callJavaScript("return JSON.stringify($gameMessage._texts)")) as? String ?? "nil"
        #expect(shown, "訳文にならない: \(texts) uncaught: \(log.uncaught.prefix(3))")
        #expect(texts.hasPrefix(#"["\\C[6]EN: "#) && texts.contains(#"\\C[0]","EN: "#), "名前の行: \(texts)")
        let msg = words.requests.withLock { $0 }.first { $0.kind == .message }
        #expect(msg?.text == "おはよう、レン！島へ行く船は、お昼に出るよ。" && msg?.context == "Speaker: ミオ", "\(String(describing: msg))")
    }

    /// 本文 ([r] をまたいでまとめる)・名前・glink が訳文に置き換わり、待つ間に途中経過を出すこと。
    @Test(.enabled(if: translateTyrano != nil), .timeLimit(.minutes(3)))
    func tyranoIsReplaced() async throws {
        let folder = try #require(translateTyrano)
        let tmp = FileManager.default.temporaryDirectory.appending(path: "hatoba-rtt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let launcher = GameLauncher(locator: GameLocator(openers: .standard), engines: .standard)
        var plan = try launcher.resolve(folder: folder).makeLaunchPlan(context: LaunchContext(appSupportDirectory: tmp))
        plan.writePolicy.rules = plan.writePolicy.rules.map { var r = $0; r.realDirectory = tmp.appending(path: UUID().uuidString); return r }
        let words = WordsTranslator()
        let game = try WebGame(plan: plan, backup: NoSaveBackup(), dataStore: .nonPersistent(),
                               translation: GameTranslation(translator: words, target: "en", images: true))
        let log = MessageLog()
        game.delegate = log
        game.load()
        defer { game.stop() }
        func js(_ body: String) async -> String { ((try? await game.page.callJavaScript(body)) as? String) ?? "nil" }
        func until(_ expr: String, _ seconds: Double) async -> Bool {
            await waitUntil(seconds) { (try? await game.page.callJavaScript("return !!(\(expr))")) as? Bool ?? false }
        }
        try #require(await until("window.TYRANO?.kag?.ftag?.array_tag?.length > 0", 60), "ティラノが始まらない: \(log.uncaught.prefix(3))")

        // テストのシナリオを流す (ゲームの進行は止める)
        func play(_ scenario: String) async {
            _ = await js("""
                const kag = TYRANO.kag;
                kag.stat.is_strong_stop = false; kag.stat.is_adding_text = false; kag.stat.is_stop = false;
                kag.getMessageInnerLayer().html('');
                kag.ftag.buildTag(kag.parser.parseScenario(\(String(data: try! JSONEncoder().encode(scenario), encoding: .utf8)!)).array_s);
                return '';
                """)
        }
        // 名前の欄はゲームによって無いので、テストで作る
        await play("[ptext name=\"chara_name_area\" layer=\"message0\" x=100 y=100 size=26][chara_config ptext=\"chara_name_area\"]\n#テスト\nこれは翻訳の[r]\nテストです。[l][r]\n二つ目。[p]\n")
        var partial = false
        for _ in 0..<100 where !partial {
            partial = await js("return String(document.querySelectorAll('.hatoba-partial').length > 0)") == "true"
            try await Task.sleep(for: .milliseconds(50))
        }
        let shown = await until("TYRANO.kag.getMessageInnerLayer().text().includes('word11')", 30)
        let state = await js("return JSON.stringify([TYRANO.kag.getMessageInnerLayer().text(), (TYRANO.kag.chara?.getCharaNameArea?.() ?? $('.' + TYRANO.kag.stat.chara_ptext)).text()])")
        #expect(shown, "本文が訳文にならない: \(state) uncaught: \(log.uncaught.prefix(3))")
        #expect(partial, "途中経過を出していない")
        #expect(!state.contains("翻訳"), "\(state)")
        let names = await until("(TYRANO.kag.chara?.getCharaNameArea?.() ?? $('.' + TYRANO.kag.stat.chara_ptext)).text().startsWith('EN:')", 10)
        let nameInfo = await js("return JSON.stringify([TYRANO.kag.stat.chara_ptext, typeof TYRANO.kag.chara, document.querySelectorAll('.' + TYRANO.kag.stat.chara_ptext).length])")
        #expect(names, "名前: \(state) \(nameInfo)")
        let msg = words.requests.withLock { $0 }.first { $0.kind == .message }
        #expect(msg?.text == "これは翻訳のテストです。" && msg?.context == "Speaker: テスト", "\(String(describing: msg))")
        #expect(words.requests.withLock { $0 }.contains { $0.kind == .prefetch && $0.text == "二つ目。" }, "先読みしていない")

        // ルビは原文の読みなので訳文では外す
        await play("[ruby text=きょう]強[ruby text=てき]敵が現れた。[p]\n")
        let rubyShown = await until("TYRANO.kag.getMessageInnerLayer().text().includes('EN:')", 30)
        let ruby = await js("const l = TYRANO.kag.getMessageInnerLayer(); return JSON.stringify([l.find('rt').length, l.text().slice(0, 40)])")
        #expect(rubyShown && ruby.hasPrefix("[0,"), "ルビ: \(ruby)")
        #expect(words.requests.withLock { $0 }.contains { $0.kind == .message && $0.text == "強敵が現れた。" }, "ルビをまたいで 1 文にする")

        await play("[glink text=\"はい\" target=\"*a\" x=100 y=100 width=300]\n[s]\n*a\n")
        let glink = await until("[...document.querySelectorAll('.glink_button')].some(b => b.textContent === 'EN: word0 word1')", 30)
        let buttons = await js("return [...document.querySelectorAll('.glink_button')].map(b => b.textContent).join('|')")
        #expect(glink, "glink: \(buttons)")

        // data/image の <img> は CSS で訳した画像に見せる。セーブに入る要素 (src・style) は変えない (data URL の後ろのパスで見分けさせる)
        _ = await js("""
            const c = document.createElement('canvas'); c.width = 320; c.height = 80;
            const x = c.getContext('2d'); x.fillStyle = '#1a4db3'; x.fillRect(0, 0, 320, 80);
            x.fillStyle = '#fff'; x.font = 'bold 40px "Hiragino Sans"'; x.fillText('はじめから', 60, 55);
            const img = document.createElement('img'); img.id = 'hatoba-test-image';
            img.setAttribute('src', c.toDataURL() + '#/data/image/HatobaTest.png');
            document.querySelector('#tyrano_base').appendChild(img);
            return '';
            """)
        let replaced = await until("getComputedStyle(document.querySelector('#hatoba-test-image')).content.includes('blob:')", 30)
        let image = await js("""
            const i = document.querySelector('#hatoba-test-image');
            return [i.getAttribute('style') ?? '', i.src.slice(0, 5), getComputedStyle(i).visibility].join('|')
            """)
        #expect(replaced && image == "|data:|visible", "画像を差し替えていない: \(image)")
        #expect(words.requests.withLock { $0 }.contains { $0.text == "はじめから" && $0.context?.hasPrefix("Text in a game image") == true })
    }
}
