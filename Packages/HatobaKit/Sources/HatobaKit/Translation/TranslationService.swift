import CryptoKit
import Foundation
import OSLog
import PlamoTranslate
import Translation

private let log = Logger(subsystem: "net.sudosan.hatoba", category: "translation")

/// ゲームの文章を 1 つずつ訳し、ゲームごとにキャッシュと会話の履歴を持つ。待ちは優先度順で、同じ文の要求はまとめる。
public actor TranslationService: GameTranslating {
    /// 翻訳器の出力。`complete` は訳し終えたとき (長さの上限や繰り返しで止まったときは偽)。
    public struct Output: Sendable {
        public var text: String
        public var complete: Bool
        public init(text: String, complete: Bool) { (self.text, self.complete) = (text, complete) }
    }
    public typealias Engine = @Sendable (_ text: String, _ target: String, _ options: PlamoTranslator.Options)
        -> AsyncThrowingStream<Output, any Error>

    struct Key: Hashable {
        let gameID, target, context, text: String
        init(_ r: TranslationRequest) { (gameID, target, context, text) = (r.gameID, r.target, r.context ?? "", r.text) }
        var cacheKey: String { context + "\u{1F}" + text }
    }

    final class Job {
        let key: Key
        var kind: TranslationRequest.Kind
        var subscribers: [UUID: AsyncThrowingStream<String, any Error>.Continuation] = [:]
        var latest: String?
        init(_ key: Key, _ kind: TranslationRequest.Kind) { (self.key, self.kind) = (key, kind) }
    }

    /// 会話の履歴に残す文の数。
    static let historyLength = 8

    let dataDirectory: URL
    private let load: @Sendable () async throws -> Engine
    private var engine: Task<Engine, any Error>?
    private var jobs: [Key: Job] = [:]
    private var pending: [Job] = []
    private var running: Job?
    private var caches: [String: [String: String]] = [:]   // "<gameID>/<言語>" → キャッシュ
    private var unsaved: Set<String> = []
    private var unsavedImages: Set<String> = []
    private var saving: Task<Void, Never>?
    private var histories: [String: [PlamoTranslator.Line]] = [:]
    private var cancelled: Set<UUID> = []
    private var imageCaches: [String: [String: [ImageText.Block]]] = [:]   // "<gameID>/<言語>" → 画像の SHA-1 → 段落

    public init(dataDirectory: URL, load: @escaping @Sendable () async throws -> Engine) {
        self.dataDirectory = dataDirectory
        self.load = load
    }

    /// 最初の要求で読み込む (初回は端末向けの最適化に十数秒かかる)。
    public init(dataDirectory: URL, modelDirectory: URL) {
        self.init(dataDirectory: dataDirectory) {
            let translator = try await PlamoTranslator(modelDirectory: modelDirectory)
            return { text, target, options in
                AsyncThrowingStream { c in
                    let task = Task {
                        do {
                            if let word = await KanaWord.translate(text, to: target) {
                                c.yield(Output(text: word, complete: true))
                                c.finish()
                                return
                            }
                            for try await p in translator.stream(text, to: target, options: options) {
                                c.yield(Output(text: p.text, complete: p.finishReason == .stop))
                            }
                            c.finish()
                        } catch {
                            c.finish(throwing: error)
                        }
                    }
                    c.onTermination = { _ in task.cancel() }
                }
            }
        }
    }

    public nonisolated func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, any Error> {
        AsyncThrowingStream { c in
            let id = UUID()
            Task { await self.subscribe(request, id, c) }
            c.onTermination = { reason in
                if case .cancelled = reason { Task { await self.unsubscribe(Key(request), id) } }
            }
        }
    }

    // MARK: - 待ち列

    func subscribe(_ request: TranslationRequest, _ id: UUID, _ c: AsyncThrowingStream<String, any Error>.Continuation) {
        // 取りやめが先に届いていたら入れない (subscribe と unsubscribe は別の Task なので順が決まらない)
        if cancelled.remove(id) != nil { return c.finish() }
        if request.kind != .message, let term = StandardTerms.lookup(request.text, target: request.target) {
            c.yield(term)
            c.finish()
            return
        }
        let key = Key(request)
        if let hit = cache(key)[key.cacheKey] {
            c.yield(hit)
            c.finish()
            return
        }
        if let job = jobs[key] {
            job.subscribers[id] = c
            if request.kind > job.kind { job.kind = request.kind }
            if let latest = job.latest { c.yield(latest) }
            return
        }
        let job = Job(key, request.kind)
        job.subscribers[id] = c
        jobs[key] = job
        pending.append(job)
        pump()
    }

    func unsubscribe(_ key: Key, _ id: UUID) {
        guard let job = jobs[key], job.subscribers.removeValue(forKey: id) != nil else {
            cancelled.insert(id)
            return
        }
        guard job.subscribers.isEmpty, let i = pending.firstIndex(where: { $0 === job }) else { return }
        pending.remove(at: i)   // 訳している途中のものは最後まで訳す (キャッシュに残す)
        jobs[key] = nil
    }

    private func pump() {
        guard running == nil, !pending.isEmpty else { return }
        var best = 0
        for i in pending.indices where pending[i].kind > pending[best].kind { best = i }
        let job = pending.remove(at: best)
        running = job
        Task { await run(job) }
    }

    private func run(_ job: Job) async {
        defer {
            running = nil
            jobs[job.key] = nil
            pump()
        }
        do {
            let translate = try await loadedEngine()
            let gameID = job.key.gameID, text = job.key.text
            let options = PlamoTranslator.Options(
                context: job.key.context.isEmpty ? nil : job.key.context,
                history: job.kind == .data ? [] : histories[gameID, default: []])
            var last: Output?
            for try await o in translate(text, job.key.target, options) {
                job.latest = o.text
                for c in job.subscribers.values { c.yield(o.text) }
                last = o
            }
            if let last, last.complete {
                store(job.key, last.text)
                if job.kind == .message {   // 先読みは見せていない文なので履歴に入れない
                    histories[gameID, default: []].append(.init(source: text, translation: last.text))
                    histories[gameID] = Array(histories[gameID]!.suffix(Self.historyLength))
                }
            }
            for c in job.subscribers.values { c.finish() }
        } catch {
            log.error("translation failed: \(error, privacy: .public)")
            for c in job.subscribers.values { c.finish(throwing: error) }
        }
    }

    /// 翻訳器を読み込んでおく (最初の文を待たせない)。ゲームを開いたときに呼ぶ。
    public func warmUp() async {
        do { _ = try await loadedEngine() } catch { log.error("can't load the translation model: \(error, privacy: .public)") }
    }

    private func loadedEngine() async throws -> Engine {
        if engine == nil { engine = Task { try await load() } }
        do {
            return try await engine!.value
        } catch {
            engine = nil   // 次の要求で読み直す
            throw error
        }
    }

    // MARK: - 画像

    /// 読んだ画像の結果を残す (文字の無い画像も空として)。同じ画像は読み直さない。
    public func translateImage(png: Data, gameID: String, target: String) async -> [ImageText.Block] {
        let name = gameID + "/" + target, hash = StableHash.hex(Insecure.SHA1.hash(data: png))
        if let hit = imageCache(name)[hash] { return hit }
        let blocks = await ImageText.translate(png: png, gameID: gameID, target: target, with: self)
        _ = imageCache(name)   // 待つ間に close で捨てられていたら読み直す (1 件だけで上書きしない)
        imageCaches[name]![hash] = blocks
        unsavedImages.insert(name)
        scheduleSave()
        return blocks
    }

    private func imageCache(_ name: String) -> [String: [ImageText.Block]] {
        if let c = imageCaches[name] { return c }
        let c = (try? Data(contentsOf: cacheURL(name, "images"))).flatMap { try? JSONDecoder().decode([String: [ImageText.Block]].self, from: $0) } ?? [:]
        imageCaches[name] = c
        return c
    }

    // MARK: - キャッシュ

    private func cacheName(_ key: Key) -> String { key.gameID + "/" + key.target }

    private func cache(_ key: Key) -> [String: String] {
        let name = cacheName(key)
        if let c = caches[name] { return c }
        let c = (try? Data(contentsOf: cacheURL(name, "cache"))).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:]
        caches[name] = c
        return c
    }

    private func store(_ key: Key, _ text: String) {
        _ = cache(key)
        let name = cacheName(key)
        caches[name]![key.cacheKey] = text
        unsaved.insert(name)
        scheduleSave()
    }

    private func scheduleSave() {
        guard saving == nil else { return }
        saving = Task {
            try? await Task.sleep(for: .seconds(1))   // まとめて書く
            save()
        }
    }

    /// まだ書いていないキャッシュを書く。
    public func save() {
        saving = nil
        for name in unsaved { write(caches[name], cacheURL(name, "cache")) }
        for name in unsavedImages { write(imageCaches[name], cacheURL(name, "images")) }
        (unsaved, unsavedImages) = ([], [])
    }

    /// ゲームを閉じたとき。書いてからメモリのキャッシュと会話の履歴を捨てる。
    /// async にしておく (同期だと、直に呼んだときにプロトコルの既定の何もしない方が選ばれる)。
    public func close(gameID: String) async {
        save()
        for name in caches.keys where name.hasPrefix(gameID + "/") { caches[name] = nil }
        for name in imageCaches.keys where name.hasPrefix(gameID + "/") { imageCaches[name] = nil }
        histories[gameID] = nil
    }

    private func write(_ value: (some Encodable)?, _ url: URL) {
        guard let value else { return }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(value).write(to: url, options: .atomic)
        } catch {
            log.error("can't save the translation cache: \(error, privacy: .public)")
        }
    }

    /// `<gameID>/<kind>-<言語>.json`
    private func cacheURL(_ name: String, _ kind: String) -> URL {
        let parts = name.split(separator: "/", maxSplits: 1).map(String.init)
        return dataDirectory.appending(path: parts[0]).appending(path: "\(kind)-\(parts[1]).json")
    }
}

/// かなだけの短い語は PLaMo 0.8B が誤訳するので macOS の翻訳を使う。言語のデータが無ければ nil (PLaMo で訳す)。
enum KanaWord {
    static func isKanaWord(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return (1...8).contains(t.count) && t.unicodeScalars.allSatisfy { (0x3041...0x30FF).contains($0.value) }
    }

    /// 辞書のような訳 (an actual result) を見出しの形 (Actual result) にする。
    static func tidy(_ s: String, target: String) -> String {
        guard target.hasPrefix("en") else { return s }
        var t = s.trimmingCharacters(in: .whitespacesAndNewlines)
        for a in ["a ", "an ", "the "] where t.lowercased().hasPrefix(a) { t.removeFirst(a.count) }
        return t.prefix(1).uppercased() + t.dropFirst()
    }

    static func translate(_ text: String, to target: String) async -> String? {
        guard isKanaWord(text) else { return nil }
        let src = Locale.Language(identifier: "ja"), dst = Locale.Language(identifier: target)
        guard await LanguageAvailability().status(from: src, to: dst) == .installed,
              let out = try? await TranslationSession(installedSource: src, target: dst).translate(text).targetText,
              !out.isEmpty else { return nil }
        return tidy(out, target: target)
    }
}
