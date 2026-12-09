import Foundation
@testable import HatobaKit
import HatobaTestSupport
import Synchronization
import Testing
@testable import HatobaWeb

/// 「〈言語〉文」を 1 文字ずつ途中経過にして返す。受けた要求を覚える。
final class EchoTranslator: GameTranslating {
    let requests = Mutex<[TranslationRequest]>([])
    let closed = Mutex<[String]>([])

    func close(gameID: String) async { closed.withLock { $0.append(gameID) } }

    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, any Error> {
        requests.withLock { $0.append(request) }
        let out = "〈\(request.target)〉" + request.text
        return AsyncThrowingStream { c in
            Task {
                for n in 1...out.count {
                    try? await Task.sleep(for: .milliseconds(5))
                    c.yield(String(out.prefix(n)))
                }
                c.finish()
            }
        }
    }
}

@Suite struct TranslationBridgeTests {
    let echo = EchoTranslator()

    func handler() -> SchemeHandler {
        SchemeHandler(router: BridgeRouter(gameID: "g1", fs: InMemoryFileSystem(text: [:]), writePolicy: WritePolicy(rules: []),
                                           backup: NoSaveBackup(), translation: GameTranslation(translator: echo, target: "en")))
    }

    func lines(_ path: String, _ body: String) async throws -> (Int?, [[String: Any]]) {
        var status: Int?, data = Data()
        for try await x in handler().reply(for: request("hatoba://g1" + path, method: "POST", body: Data(body.utf8))) {
            switch x {
            case .response(let r): status = (r as? HTTPURLResponse)?.statusCode
            case .data(let d): data.append(d)
            @unknown default: break
            }
        }
        let objects = String(decoding: data, as: UTF8.self).split(separator: "\n")
            .map { try! JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any] }
        return (status, objects)
    }

    @Test func streamsPartialsThenTheTranslation() async throws {
        let (status, out) = try await lines("/__translate", #"{"text":"はい","context":"話し手: 王"}"#)
        #expect(status == 200)
        #expect(out.map { $0["text"] as? String } == ["〈", "〈e", "〈en", "〈en〉", "〈en〉は", "〈en〉はい", "〈en〉はい"])
        #expect(out.last?["done"] as? Bool == true)
        let r = echo.requests.withLock { $0[0] }
        #expect(r.gameID == "g1" && r.target == "en" && r.context == "話し手: 王" && r.kind == .message)
    }

    @Test func batchAndLimits() async throws {
        let (_, out) = try await lines("/__translate/batch", #"{"items":[{"text":"剣"},{"text":""},{"text":"盾"}]}"#)
        #expect(Set(out.map { "\($0["i"]!):\($0["text"]!)" }) == ["0:〈en〉剣", "2:〈en〉盾"])
        #expect(echo.requests.withLock { $0.map(\.kind) } == [.data, .data])
        // 言語・ゲームはページから変えられない
        _ = try await lines("/__translate", #"{"text":"x","target":"../../etc","gameID":"other","kind":"prefetch"}"#)
        let last = echo.requests.withLock { $0.last! }
        #expect(last.target == "en" && last.gameID == "g1" && last.kind == .prefetch)
        #expect(try await lines("/__translate", "not json").0 == 400)
        #expect(try await lines("/__translate", #"{"text":"\#(String(repeating: "あ", count: 4001))"}"#).1.first?["text"] == nil)
    }
}

/// 画像を受けたら覚えて、決まった訳を返す (文字は読まない)。
final class ImageRecorder: GameTranslating {
    let images = Mutex<[Data]>([])
    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, any Error> { AsyncThrowingStream { $0.finish() } }
    func translateImage(png: Data, gameID: String, target: String) async -> [ImageText.Block] {
        images.withLock { $0.append(png) }
        return [ImageText.Block(lines: [], text: "訳")]
    }
}

@Suite struct ImageTranslationBridgeTests {
    /// 本文は PNG そのもの。PNG でなければ (前の JSON の形も) 読まずに空を返す。
    @Test func bodyIsRawPNG() async throws {
        let rec = ImageRecorder()
        let h = SchemeHandler(router: BridgeRouter(gameID: "g1", fs: InMemoryFileSystem(text: [:]), writePolicy: WritePolicy(rules: []), backup: NoSaveBackup(),
                                                   translation: GameTranslation(translator: rec, target: "en", images: true)))
        func post(_ body: Data) async throws -> [ImageText.Block] {
            var data = Data()
            for try await x in h.reply(for: request("hatoba://g1/__translate/image", method: "POST", body: body)) {
                if case .data(let d) = x { data.append(d) }
            }
            return try JSONDecoder().decode([String: [ImageText.Block]].self, from: data)["blocks"] ?? []
        }
        let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3])
        #expect(try await post(png).map(\.text) == ["訳"])
        #expect(try await post(Data(#"{"png":"iVBORw0KGgo="}"#.utf8)).isEmpty)
        #expect(rec.images.withLock { $0 } == [png])
    }
}

/// ページの fetch で途中経過が届くこと (WebKit が POST の本文を渡し、応答を少しずつ読めること)。
@Suite(.serialized) struct TranslationPageTests {
    @Test func fetchReadsPartials() async throws {
        let fs = InMemoryFileSystem(text: ["/index.html": "<html><body>t</body></html>"])
        let tmp = FileManager.default.temporaryDirectory.appending(path: "hatoba-trp-\(UUID().uuidString)")
        let echo = EchoTranslator()
        let (game, _) = try makeGame(fs: fs, entry: "/index.html", saveVirtual: "/save", saveReal: tmp, manifest: nil,
                                     translation: GameTranslation(translator: echo, target: "ko"))
        defer { game.stop() }
        try await game.setAllowsNetwork(false)   // 既定 (外への通信を止める) でも届く
        #expect(await waitUntil(10) { (try? await game.page.callJavaScript("return location.protocol === 'hatoba:' && document.readyState === 'complete'")) as? Bool ?? false })
        let result = try await game.page.callJavaScript("""
            const r = await fetch(location.origin + '/__translate', { method: 'POST', body: JSON.stringify({ text: '勇者よ' }) });
            const reader = r.body.pipeThrough(new TextDecoderStream()).getReader();
            let chunks = 0, text = '';
            for (;;) { const { value, done } = await reader.read(); if (done) break; chunks++; text += value; }
            const lines = text.trim().split('\\n').map(l => JSON.parse(l));
            return [window.__hatoba.translate.target, chunks > 1, lines.at(-1).text, lines.at(-1).done].join(',');
            """) as? String
        #expect(result == "ko,true,〈ko〉勇者よ,true")
        game.stop()
        #expect(await waitUntil(5) { echo.closed.withLock { $0 } == [game.plan.gameID] }, "閉じたら翻訳器に知らせる")
    }
}
