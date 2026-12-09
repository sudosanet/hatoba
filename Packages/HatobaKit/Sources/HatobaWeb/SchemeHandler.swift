import Foundation
import HatobaKit
import OSLog
import WebKit

nonisolated private let log = Logger(subsystem: "net.sudosan.hatoba", category: "scheme")

/// `hatoba://` の `URLSchemeHandler`。I/O はメインの外で行い、読み込みが止められたら cancel する。
nonisolated struct SchemeHandler: URLSchemeHandler {
    typealias Continuation = AsyncThrowingStream<URLSchemeTaskResult, any Error>.Continuation

    let router: BridgeRouter

    func reply(for request: URLRequest) -> AsyncThrowingStream<URLSchemeTaskResult, any Error> {
        AsyncThrowingStream { c in
            guard let url = request.url else { return c.finish(throwing: URLError(.badURL)) }
            let router = router
            if let translation = router.translation, url.host == router.gameID,
               url.path(percentEncoded: false).hasPrefix("/__translate") {
                let body = request.httpBody ?? Data()
                let work = Task {
                    if url.path(percentEncoded: false) == "/__translate/image" {
                        await Self.translateImage(url, body, router.gameID, translation, c)
                    } else {
                        await Self.translate(url, body, router.gameID, translation, c)
                    }
                }
                c.onTermination = { _ in work.cancel() }
                return
            }
            if let upscale = router.upscale, url.host == router.gameID, url.path(percentEncoded: false) == "/__upscale/image" {
                let work = Task { await Self.upscale(url, request.httpBody ?? Data(), router.gameID, upscale, c) }
                c.onTermination = { _ in work.cancel() }
                return
            }
            let work = Task {
                let r = await Self.respond(router, url, request)
                if r.status >= 400 { log.error("\(r.status) \(url.path(percentEncoded: false), privacy: .public)") }
                var headers = r.headers
                headers["Content-Length"] = String(r.body.count)
                guard Self.head(c, url, r.status, headers) else { return c.finish(throwing: URLError(.cannotParseResponse)) }
                c.yield(.data(r.body))
                c.finish()
            }
            c.onTermination = { _ in work.cancel() }
        }
    }

    /// 応答のヘッダーを送る。作れなければ偽。
    private static func head(_ c: Continuation, _ url: URL, _ status: Int, _ headers: [String: String]) -> Bool {
        guard let r = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers) else { return false }
        c.yield(.response(r))
        return true
    }

    /// 本文が PNG で、大きすぎないか。
    private static func isPNG(_ body: Data) -> Bool {
        body.count <= BridgeLimits.maxImage && body.starts(with: [0x89, 0x50, 0x4E, 0x47])
    }

    /// 画像 (本文は PNG そのもの) の中の文字を読んで訳す (bridge.md §8)。
    @concurrent
    private static func translateImage(_ url: URL, _ body: Data, _ gameID: String, _ t: GameTranslation, _ c: Continuation) async {
        var blocks: [ImageText.Block] = []
        if t.images, isPNG(body) {
            blocks = await t.translator.translateImage(png: body, gameID: gameID, target: t.target)
        }
        _ = head(c, url, 200, ["Content-Type": "application/json", "Cache-Control": "no-store"])
        c.yield(.data((try? JSONEncoder().encode(["blocks": blocks])) ?? Data("{\"blocks\":[]}".utf8)))
        c.finish()
    }

    /// 画像を 2 倍にした PNG を返す。できないときは 204 (bridge.md §9)。
    @concurrent
    private static func upscale(_ url: URL, _ body: Data, _ gameID: String, _ u: GameUpscale, _ c: Continuation) async {
        var png: Data?
        if isPNG(body) {
            png = await u.upscaler.upscale(png: body, gameID: gameID, noise: u.noise, transparent: u.transparent)
        }
        _ = head(c, url, png == nil ? 204 : 200, ["Content-Type": "image/png", "Cache-Control": "no-store", "Content-Length": String(png?.count ?? 0)])
        if let png { c.yield(.data(png)) }
        c.finish()
    }

    /// 訳を 1 行 1 JSON で流す (bridge.md §8)。
    @concurrent
    private static func translate(_ url: URL, _ body: Data, _ gameID: String, _ t: GameTranslation, _ c: Continuation) async {
        func line(_ object: [String: Any]) -> Data {
            (try? JSONSerialization.data(withJSONObject: object)).map { $0 + Data("\n".utf8) } ?? Data()
        }
        func reply(_ status: Int) { _ = head(c, url, status, ["Content-Type": "application/x-ndjson", "Cache-Control": "no-store"]) }
        guard let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any] else {
            reply(400)
            return c.finish()
        }
        func request(_ o: [String: Any], _ kind: TranslationRequest.Kind) -> TranslationRequest? {
            guard let text = o["text"] as? String, !text.isEmpty, text.count <= BridgeLimits.maxText else { return nil }
            let context = (o["context"] as? String).map { String($0.prefix(BridgeLimits.maxContext)) }
            return TranslationRequest(gameID: gameID, text: text, context: context, target: t.target, kind: kind)
        }
        let kind = (json["kind"] as? String).flatMap(TranslationRequest.Kind.init(rawValue:))
        reply(200)
        if url.path(percentEncoded: false) == "/__translate/batch" {
            let items = ((json["items"] as? [[String: Any]]) ?? []).prefix(BridgeLimits.maxBatch)
            await withTaskGroup(of: Void.self) { group in
                for (i, item) in items.enumerated() {
                    guard let r = request(item, kind ?? .data) else { continue }
                    group.addTask {
                        var last: String?
                        do { for try await p in t.translator.translate(r) { last = p } } catch { return }
                        if let last { c.yield(.data(line(["i": i, "text": last]))) }
                    }
                }
            }
        } else if let r = request(json, kind ?? .message) {
            do {
                var last = ""
                for try await p in t.translator.translate(r) {
                    last = p
                    c.yield(.data(line(["text": p])))
                }
                c.yield(.data(line(["text": last, "done": true])))
            } catch is CancellationError {
            } catch {
                c.yield(.data(line(["error": "translation failed"])))   // パスをページに見せない
            }
        }
        c.finish()
    }

    @concurrent
    private static func respond(_ router: BridgeRouter, _ url: URL, _ request: URLRequest) async -> ServedResponse {
        let start = ContinuousClock.now
        // 同期 XHR の POST 本文は数 MB でも httpBody で届く
        let r = router.respond(url: url, method: request.httpMethod ?? "GET",
                               range: request.value(forHTTPHeaderField: "Range"), body: request.httpBody ?? Data())
        // 同期 XHR はゲームを止めるので 1 フレーム (16ms) 超えは警告
        let elapsed = ContinuousClock.now - start
        if elapsed > .milliseconds(16), url.path(percentEncoded: false).hasPrefix("/__fs/") {
            log.warning("slow fs op \(url.path(percentEncoded: false), privacy: .public) \(elapsed, privacy: .public)")
        }
        return r
    }
}

