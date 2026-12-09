import Foundation
import PlamoTranslate
import Synchronization
import HatobaTestSupport
import Testing
@testable import HatobaKit

/// 翻訳器の代わり。呼ばれた順と渡されたオプションを覚え、`gate` が開くまで最初の訳を返さない。呼ばれたら `started` に流す。
final class FakeEngine: Sendable {
    struct Call: Sendable { let text: String; let options: PlamoTranslator.Options }
    let calls = Mutex<[Call]>([])
    let gate = Mutex<CheckedContinuation<Void, Never>?>(nil)
    let gated: Bool
    let (started, startedContinuation) = AsyncStream<String>.makeStream()

    init(gated: Bool = false) { self.gated = gated }

    var texts: [String] { calls.withLock { $0.map(\.text) } }

    func open() { gate.withLock { $0?.resume(); $0 = nil } }

    var engine: TranslationService.Engine {
        { [self] text, target, options in
            AsyncThrowingStream { c in
                Task {
                    let first = calls.withLock { $0.append(Call(text: text, options: options)); return $0.count == 1 }
                    if gated, first {
                        await withCheckedContinuation { k in
                            gate.withLock { $0 = k }
                            startedContinuation.yield(text)
                        }
                    } else {
                        startedContinuation.yield(text)
                    }
                    c.yield(.init(text: "[\(target)]", complete: false))
                    c.yield(.init(text: "[\(target)] \(text)", complete: true))
                    c.finish()
                }
            }
        }
    }
}

@Suite struct TranslationServiceTests {
    let tmp = TempDir()
    var dir: URL { tmp.url }

    func service(_ fake: FakeEngine) -> TranslationService {
        TranslationService(dataDirectory: dir) { fake.engine }
    }

    func request(_ text: String, _ kind: TranslationRequest.Kind = .message, context: String? = nil) -> TranslationRequest {
        TranslationRequest(gameID: "game1", text: text, context: context, target: "en", kind: kind)
    }

    func all(_ s: TranslationService, _ r: TranslationRequest) async throws -> [String] {
        try await collect(s.translate(r))
    }

    func collect(_ stream: AsyncThrowingStream<String, any Error>) async throws -> [String] {
        var out: [String] = []
        for try await p in stream { out.append(p) }
        return out
    }

    /// 待ち列に入れてから返す (translate は別の Task で入れるので、順を決めたいときに使う)。
    func enqueue(_ s: TranslationService, _ r: TranslationRequest, id: UUID = UUID()) async -> AsyncThrowingStream<String, any Error> {
        let (stream, c) = AsyncThrowingStream<String, any Error>.makeStream()
        await s.subscribe(r, id, c)
        return stream
    }

    /// 最初の文を訳し始めるまで待つ。
    func waitStarted(_ fake: FakeEngine) async {
        var it = fake.started.makeAsyncIterator()
        _ = await it.next()
    }

    /// かなだけの短い語は macOS の翻訳に回す (PLaMo はローマ字にする)。
    @Test func kanaWords() async {
        #expect(KanaWord.isKanaWord("ふんいき") && KanaWord.isKanaWord("セーブ") && !KanaWord.isKanaWord("実績"))
        #expect(!KanaWord.isKanaWord("ありがとうございました") && !KanaWord.isKanaWord("HP"))
        #expect(KanaWord.tidy("an actual result", target: "en") == "Actual result" && KanaWord.tidy("mood", target: "en") == "Mood")
        #expect(KanaWord.tidy("a setting", target: "fr") == "a setting")
        if let word = await KanaWord.translate("ふんいき", to: "en") { #expect(word == "Mood", "\(word)") }
    }

    @Test func streamsThenCaches() async throws {
        let fake = FakeEngine(), s = service(fake)
        #expect(try await all(s, request("こんにちは")) == ["[en]", "[en] こんにちは"])
        #expect(try await all(s, request("こんにちは")) == ["[en] こんにちは"])   // キャッシュから 1 つだけ
        #expect(fake.texts == ["こんにちは"])
        await s.save()
        let again = TranslationService(dataDirectory: dir) { FakeEngine().engine }   // ファイルから読む
        #expect(try await all(again, request("こんにちは")) == ["[en] こんにちは"])
        #expect(try await all(again, request("こんにちは", context: "話し手: 王")).count == 2)   // context が違えば別
    }

    @Test func ordersByPriorityAndMergesTheSameText() async throws {
        let fake = FakeEngine(gated: true), s = service(fake)
        let first = await enqueue(s, request("最初", .data))
        await waitStarted(fake)
        let d = await enqueue(s, request("データ", .data))
        let p = await enqueue(s, request("先読み", .prefetch))
        let m = await enqueue(s, request("表示", .message))
        let same = await enqueue(s, request("先読み", .message))   // 先読み中の文が表示された
        fake.open()
        for stream in [first, d, p, m] { _ = try await collect(stream) }
        #expect(fake.texts == ["最初", "先読み", "表示", "データ"])
        #expect(try await collect(same).last == "[en] 先読み")
    }

    /// 同じ文を表示の文として待っているとき、ラベルとして頼まれても表示の文のまま (会話の履歴に入る)。
    @Test func mergingKeepsTheHigherKind() async throws {
        let fake = FakeEngine(gated: true), s = service(fake)
        let first = await enqueue(s, request("最初", .data))
        await waitStarted(fake)
        let m = await enqueue(s, request("ガルド", .message))
        let l = await enqueue(s, request("ガルド", .label))
        fake.open()
        for stream in [first, m, l] { _ = try await collect(stream) }
        _ = try await all(s, request("次"))
        #expect(fake.calls.withLock { $0.last!.options.history.map(\.source) } == ["ガルド"])
    }

    @Test func historyOnlyForDialogue() async throws {
        let fake = FakeEngine(), s = service(fake)
        _ = try await all(s, request("一", .message))
        _ = try await all(s, request("剣", .data))
        _ = try await all(s, request("二", .prefetch))
        _ = try await all(s, request("盾", .data))
        _ = try await all(s, request("三", .message))
        let calls = fake.calls.withLock { $0 }
        #expect(calls[2].options.history.map(\.source) == ["一"])
        #expect(calls[3].options.history.isEmpty)
        #expect(calls[4].options.history.map(\.source) == ["一"])   // 先読みは履歴に入らない
        for i in 0..<12 { _ = try await all(s, request("文\(i)")) }
        #expect(fake.calls.withLock { $0.last!.options.history.count } == TranslationService.historyLength)
    }

    @Test func dropsRequestsNobodyWaitsFor() async throws {
        let fake = FakeEngine(gated: true), s = service(fake)
        let first = await enqueue(s, request("最初"))
        await waitStarted(fake)
        let r = request("取りやめ", .prefetch), id = UUID()
        _ = await enqueue(s, r, id: id)
        await s.unsubscribe(.init(r), id)
        fake.open()
        _ = try await collect(first)
        _ = try await all(s, request("次"))
        #expect(fake.texts == ["最初", "次"])
    }

    /// 取りやめが待ち列に入るより先に届いても訳さない。
    @Test func cancelBeforeSubscribe() async throws {
        let fake = FakeEngine(), s = service(fake)
        let r = request("取りやめ"), id = UUID()
        await s.unsubscribe(.init(r), id)
        #expect(try await collect(enqueue(s, r, id: id)).isEmpty)
        _ = try await all(s, request("次"))
        #expect(fake.texts == ["次"])
    }

    /// 閉じたらメモリから捨てるが、書いたキャッシュは残る。会話の履歴は捨てる。
    @Test func closeKeepsTheCacheOnDisk() async throws {
        let fake = FakeEngine(), s = service(fake)
        _ = try await all(s, request("一"))
        await s.close(gameID: "game1")
        #expect(try await all(s, request("一")) == ["[en] 一"])
        _ = try await all(s, request("二"))
        #expect(fake.texts == ["一", "二"]); #expect(fake.calls.withLock { $0.last!.options.history.map(\.source) } == [])
    }
}

@Suite struct TranslationModelFilesTests {
    @Test func licenseAndLanguages() {
        #expect(TranslationModelFiles.license(japanese: true).hasPrefix("PLaMoコミュニティライセンス契約"))
        #expect(TranslationModelFiles.license(japanese: false).hasPrefix("PLaMo Community License Agreement"))
        #expect(TranslationModelFiles.languages.count == 53 && TranslationModelFiles.languages.contains("zh-hant"))
    }
}

/// 本物の翻訳器で、最後まで訳せたもの (`finishReason == .stop`) がキャッシュに入ること。
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HATOBA_PLAMO_MODELS"] != nil))
struct TranslationServiceModelTests {
    @Test func translatesAndCaches() async throws {
        let models = URL(filePath: ProcessInfo.processInfo.environment["HATOBA_PLAMO_MODELS"]!)
        let dir = FileManager.default.temporaryDirectory.appending(path: "hatoba-trm-\(UUID().uuidString)")
        let s = TranslationService(dataDirectory: dir, modelDirectory: models)
        let r = TranslationRequest(gameID: "g", text: "宿屋へようこそ！", target: "en", kind: .message)
        var parts: [String] = []
        for try await p in s.translate(r) { parts.append(p) }
        #expect(parts.count > 1)
        #expect(parts.last?.localizedCaseInsensitiveContains("inn") == true)
        var cached: [String] = []
        for try await p in s.translate(r) { cached.append(p) }
        #expect(cached == [parts.last!])
    }
}

@Suite struct TranslationWarmUpTests {
    @Test func warmUpLoadsOnce() async throws {
        let loads = Mutex(0)
        let s = TranslationService(dataDirectory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)) {
            loads.withLock { $0 += 1 }
            return FakeEngine().engine
        }
        await s.warmUp()
        for try await _ in s.translate(TranslationRequest(gameID: "g", text: "あ", target: "en", kind: .message)) {}
        #expect(loads.withLock { $0 } == 1)
    }
}

extension TranslationServiceModelTests {
    /// 話し手を context に渡しても訳文に名前が混ざらないこと。
    @Test func speakerContext() async throws {
        let models = URL(filePath: ProcessInfo.processInfo.environment["HATOBA_PLAMO_MODELS"]!)
        let s = TranslationService(dataDirectory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), modelDirectory: models)
        func run(_ text: String, _ context: String?, _ kind: TranslationRequest.Kind) async throws -> String {
            var last = ""
            for try await p in s.translate(TranslationRequest(gameID: "g", text: text, context: context, target: "en", kind: kind)) { last = p }
            return last
        }
        let lines = ["「ここを通すわけにはいかない」", "「ミリアム、お前の相手は俺だ」", "ここは港町だ。船に乗るなら切符が要る。"]
        var out: [String] = []
        for l in lines { out.append(try await run(l, "Speaker: ガルド", .message)) }
        let name = try await run("ガルド", nil, .label)
        let heroine = try await run("ミリアム", nil, .label)
        print("speaker:", out, "name:", name, "heroine:", heroine)
        #expect(out.allSatisfy { !$0.contains("Speaker") })
    }
}

extension TranslationServiceModelTests {
    /// 戦闘ログのひな形の %1 %2 が訳文に残ること。
    @Test func battleTemplates() async throws {
        let models = URL(filePath: ProcessInfo.processInfo.environment["HATOBA_PLAMO_MODELS"]!)
        let s = TranslationService(dataDirectory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString), modelDirectory: models)
        let templates = ["%1は %2 のダメージを受けた！", "%1は%2を手に入れた！", "%1が出現！", "%1の%2が%3上がった！", "%1は倒れた！", "%0は%1を唱えた！", "%0は毒にかかった！", "%1は%2ポイントのHPを回復した！"]
        var kept = 0
        for t in templates {
            var last = ""
            for try await p in s.translate(TranslationRequest(gameID: "g", text: t, context: "RPG battle message. %0 is who acts, %1 %2 %3 are names or numbers", target: "en", kind: .data)) { last = p }
            let ok = last.matches(of: /%\d/).map { String($0.output) }.sorted() == t.matches(of: /%\d/).map { String($0.output) }.sorted()
            if ok { kept += 1 }
            print("template:", t, "→", last, ok ? "" : "(placeholders lost)")
        }
        #expect(kept >= templates.count - 1)
    }
}

@Suite struct GameLanguageTests {
    @Test func rpgMakerSystem() {
        let ja = InMemoryFileSystem(text: ["/www/data/System.json": #"{"gameTitle":"港町の冒険","terms":{"commands":["戦う","逃げる","攻撃","防御"],"messages":{"actorDamage":"%1は %2 のダメージを受けた！","obtainItem":"%1を手に入れた！"}}}"#])
        #expect(GameLanguage.detect(fs: ja, entry: VirtualPath("/www/index.html")!) == "ja")
        let en = InMemoryFileSystem(text: ["/data/System.json": #"{"gameTitle":"Harbor Tale","terms":{"commands":["Fight","Escape","Attack","Guard"],"messages":{"actorDamage":"%1 took %2 damage!","obtainItem":"%1 was found!"}}}"#])
        #expect(GameLanguage.detect(fs: en, entry: VirtualPath("/index.html")!) == "en")
    }

    @Test func tyranoScenario() {
        let fs = InMemoryFileSystem(text: ["/data/scenario/first.ks": "; comment\n[title name=\"x\"]\n*start\n#\nWelcome to the harbor town.[p]\nUse the menu to save and load at any time.[p]\n"])
        #expect(GameLanguage.detect(fs: fs, entry: VirtualPath("/index.html")!) == "en")
        #expect(GameLanguage.detect(fs: InMemoryFileSystem(text: [:]), entry: VirtualPath("/index.html")!) == nil)
    }
}

@Suite struct TargetLanguageTests {
    @Test func mapsSystemLanguages() {
        #expect(TranslationModelFiles.language(for: "ja-JP") == "ja")
        #expect(TranslationModelFiles.language(for: "ko-KR") == "ko")
        #expect(TranslationModelFiles.language(for: "zh-Hans-CN") == "zh-hans")
        #expect(TranslationModelFiles.language(for: "zh-Hant-TW") == "zh-hant")
        #expect(TranslationModelFiles.language(for: "zh-TW") == "zh-hant")
        #expect(TranslationModelFiles.language(for: "en-GB") == "en")
        #expect(TranslationModelFiles.language(for: "xx") == "en")
    }
}

@Suite struct StandardTermsTests {
    @Test func standardTermsSkipTheModel() async throws {
        let fake = FakeEngine()
        let s = TranslationService(dataDirectory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)) { fake.engine }
        func run(_ text: String, _ target: String, _ kind: TranslationRequest.Kind) async throws -> String {
            var last = ""
            for try await p in s.translate(TranslationRequest(gameID: "g", text: text, target: target, kind: kind)) { last = p }
            return last
        }
        #expect(try await run("NEW GAME", "ja", .label) == "ニューゲーム")
        #expect(try await run("アイテム", "en", .data) == "Item")
        #expect(try await run("↑ つづきから", "en", .label) == "↑ Continue")
        #expect(try await run("Continue", "ja", .label) == "コンティニュー")
        #expect(fake.texts.isEmpty)
        _ = try await run("Continue", "ja", .message)   // 会話の文はモデルに訳させる
        #expect(fake.texts == ["Continue"])
    }
}
