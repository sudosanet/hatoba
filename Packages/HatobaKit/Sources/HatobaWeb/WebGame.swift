import AppKit
import HatobaKit
import OSLog
import WebKit

private let log = Logger(subsystem: "net.sudosan.hatoba", category: "web")

/// JS からのメッセージとダイアログを受ける。
@MainActor
public protocol WebGameDelegate: AnyObject {
    /// `.windowClose` を受けたらウィンドウを閉じて `game.stop()` を呼ぶ。`.unknown` は届かない。
    func webGame(_ game: WebGame, didReceive message: BridgeMessage)
    func webGameWebContentDidTerminate(_ game: WebGame)
    func webGame(_ game: WebGame, didFailNavigation error: any Error)
    func webGame(_ game: WebGame, alert message: String) async
    func webGame(_ game: WebGame, confirm message: String) async -> Bool
    /// 遷移は止めてある。開く前にユーザーに確かめる。
    func webGame(_ game: WebGame, openExternal url: URL)
}

public extension WebGameDelegate {
    func webGameWebContentDidTerminate(_ game: WebGame) {}
    func webGame(_ game: WebGame, didFailNavigation error: any Error) {}
    func webGame(_ game: WebGame, alert message: String) async {}
    func webGame(_ game: WebGame, confirm message: String) async -> Bool { false }
    func webGame(_ game: WebGame, openExternal url: URL) {}
}

/// `LaunchPlan` を `WebPage` で動かす。ビューは App が置く。
@MainActor
public final class WebGame {
    public let plan: LaunchPlan
    public var profile: WebRuntimeProfile { plan.profile }
    public let page: WebPage
    private let translation: GameTranslation?
    public weak var delegate: (any WebGameDelegate)?
    private(set) var isStopped = false
    private let contentController: WKUserContentController
    private var watcher: Task<Void, Never>?

    /// - Parameters:
    ///   - translation: ゲームの文章を訳すなら渡す (起動時に決まり、遊んでいる間は変えない)。
    ///   - upscale: 大きな画像を AI で 2 倍にするなら渡す (試験的。起動時に決まる)。Retina で描くことも含む。
    ///   - retina: MV/MZ を Retina の解像度 (2 倍) で描く。
    public init(plan: LaunchPlan, backup: any SaveBackup, isInspectable: Bool = false,
                dataStore: WKWebsiteDataStore = .default(), translation: GameTranslation? = nil,
                upscale: GameUpscale? = nil, retina: Bool = false) throws {
        self.plan = plan
        self.translation = translation
        let router = BridgeRouter(gameID: plan.gameID, fs: plan.fs, writePolicy: plan.writePolicy, backup: backup,
                                  translation: translation, upscale: upscale)
        var cfg = WebPage.Configuration()
        cfg.websiteDataStore = dataStore
        cfg.urlSchemeHandlers[URLScheme(HatobaURL.scheme)!] = SchemeHandler(router: router)
        let ucc = cfg.userContentController
        for source in try [ShimLoader.bootstrap(plan.profile, translate: translation, upscale: upscale, retina: retina), ShimLoader.source()] {
            ucc.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        }
        contentController = ucc
        let link = GameLink()
        // 既定の dialogPresenter だと alert() でページが止まるので、必ず渡す
        page = WebPage(configuration: cfg, navigationDecider: Decider(link: link), dialogPresenter: Dialogs(link: link))
        page.isInspectable = isInspectable
        link.game = self
        ucc.add(link, name: HatobaURL.messageHandler)
    }

    isolated deinit { watcher?.cancel() }

    /// ゲームの外への通信 (fetch・XHR・iframe・画像・WebSocket など) を許すか。外部リンクを開くのは別。
    public private(set) var allowsNetwork = true

    /// すぐ効く。規則を用意できなければ投げて、今の状態のまま。
    public func setAllowsNetwork(_ allowed: Bool) async throws {
        guard allowed != allowsNetwork else { return }
        let rules = try await NetworkBlock.rules()
        if allowed { contentController.remove(rules) } else { contentController.add(rules) }
        allowsNetwork = allowed
    }

    public func load() {
        var c = URLComponents()
        c.scheme = HatobaURL.scheme
        c.host = plan.gameID
        c.path = profile.entry.string
        // 失敗と WebContent の異常終了は navigations のエラーで届く。エラー後は購読し直す
        watcher = Task { [weak self, page] in
            while !Task.isCancelled {
                do {
                    for try await event in page.navigations where event == .finished { await self?.applyControl() }
                    return
                } catch {
                    self?.navigationFailed(error)
                }
            }
        }
        _ = page.load(c.url!)
    }

    /// ゲームの F5 と同じく読み直す (セーブ以外の状態は消える)。
    public func reload() {
        _ = page.reload()
    }

    /// 消音とドット優先。読み込み前でもよく、ゲームが読み直しても保つ (bridge.md §7)。
    public func setControl(muted: Bool? = nil, pixelated: Bool? = nil) async throws {
        control["muted"] = muted ?? control["muted"]
        control["pixelated"] = pixelated ?? control["pixelated"]
        _ = try await page.callJavaScript("window.__hatobaControl?.set(s)", arguments: ["s": control])
    }

    private var control: [String: Bool] = [:]

    private func applyControl() async {
        guard !control.isEmpty else { return }
        do { _ = try await page.callJavaScript("window.__hatobaControl?.set(s)", arguments: ["s": control]) } catch {
            log.notice("can't pass sound and scaling: \(error, privacy: .public)")
        }
    }

    /// セーブの実フォルダ (最初のセーブまで無いこともある)。
    public var saveFolder: URL? { plan.writePolicy.saveDirectory }

    /// 再現するランタイム (`nwjs`・`electron`)。互換性レポート用。
    public var host: String { profile.host.rawValue }

    /// 見えている画面を PNG で返す。
    public func screenshot() async throws -> Data {
        let data = try await page.exported(as: .image())
        guard let png = NSBitmapImageRep(data: data)?.representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return png
    }

    public func stop() {
        guard !isStopped else { return }
        isStopped = true
        watcher?.cancel()
        page.stopLoading()
        // ページを捨てて、音やタイマーを止める (ウィンドウを閉じたあとも WebPage が残ることがある)
        _ = page.load(URL(string: "about:blank")!)
        contentController.removeScriptMessageHandler(forName: HatobaURL.messageHandler)
        if let translation { Task { [gameID = plan.gameID] in await translation.translator.close(gameID: gameID) } }
    }

    // MARK: メッセージ

    fileprivate func receive(_ json: String) {
        guard let msg = BridgeMessage(json: json) else { return }
        switch msg {
        case .console(let level, let text):
            log.log("[\(level, privacy: .public)] \(text, privacy: .public)")
        case .unknown(let type):
            log.notice("unknown bridge message \(type, privacy: .public)")
            return
        default:
            break
        }
        send { $0.webGame($1, didReceive: msg) }
    }

    private func navigationFailed(_ error: any Error) {
        if case WebPage.NavigationError.webContentProcessTerminated = error {
            log.error("web content process terminated")
            send { $0.webGameWebContentDidTerminate($1) }
        } else {
            log.notice("navigation failed \(error, privacy: .public)")
            send { $0.webGame($1, didFailNavigation: error) }
        }
    }

    private func send(_ event: (any WebGameDelegate, WebGame) -> Void) {
        guard !isStopped, let d = delegate else { return }
        event(d, self)
    }

    fileprivate func openExternal(_ url: URL) {
        send { $0.webGame($1, openExternal: url) }
    }

    fileprivate var activeDelegate: (any WebGameDelegate)? { isStopped ? nil : delegate }
}

/// 強参照の循環を避けるために挟む。WebPage にメッセージを受ける API が無いので WKScriptMessageHandler を使う。
private final class GameLink: NSObject, WKScriptMessageHandler {
    weak var game: WebGame?
    func userContentController(_ c: WKUserContentController, didReceive m: WKScriptMessage) {
        guard m.frameInfo.isMainFrame else { return }
        if let json = m.body as? String { game?.receive(json) }
    }
}

/// ページの遷移は hatoba: / about: だけ許し、http / https / mailto は確認してから開く (`window.open` は WebPage が無視する)。
/// iframe の中は hatoba: / about: / blob: / data: / http: / https: を読み、ほかは止める (外のアプリは開かない)。
private struct Decider: WebPage.NavigationDeciding {
    let link: GameLink

    func decidePolicy(for action: WebPage.NavigationAction, preferences: inout WebPage.NavigationPreferences) async -> WKNavigationActionPolicy {
        let url = action.request.url
        let scheme = url?.scheme?.lowercased()
        if scheme == HatobaURL.scheme || scheme == "about" { return .allow }
        if action.target?.isMainFrame == false {
            if let scheme, ["blob", "data", "http", "https"].contains(scheme) { return .allow }
            log.notice("blocked frame navigation to \(url?.absoluteString ?? "", privacy: .public)")
            return .cancel
        }
        if let url, let scheme, ["http", "https", "mailto"].contains(scheme) {
            link.game?.openExternal(url)
        } else {
            log.notice("blocked navigation to \(url?.absoluteString ?? "", privacy: .public)")
        }
        return .cancel
    }
}

private struct Dialogs: WebPage.DialogPresenting {
    let link: GameLink

    func handleJavaScriptAlert(message: String, initiatedBy frame: WebPage.FrameInfo) async {
        guard let g = link.game, let d = g.activeDelegate else { return }
        await d.webGame(g, alert: message)
    }

    func handleJavaScriptConfirm(message: String, initiatedBy frame: WebPage.FrameInfo) async -> WebPage.JavaScriptConfirmResult {
        guard let g = link.game, let d = g.activeDelegate else { return .cancel }
        return await d.webGame(g, confirm: message) ? .ok : .cancel
    }

    func handleJavaScriptPrompt(message: String, defaultText: String?, initiatedBy frame: WebPage.FrameInfo) async -> WebPage.JavaScriptPromptResult {
        defaultText.map { .ok($0) } ?? .cancel
    }
}

private enum HatobaURL {
    static let scheme = "hatoba"
    static let messageHandler = "hatoba"
}

/// シムのソースと起動時の値 (`window.__hatoba`、bridge.md §6)。
enum ShimLoader {
    static func source() throws -> String {
        guard let url = Bundle.module.url(forResource: "shim", withExtension: "js"),
              let s = try? String(contentsOf: url, encoding: .utf8), !s.isEmpty else {
            throw LaunchError.invalidPackage("shim.js missing")
        }
        return s + "\n//# sourceURL=hatoba-shim.js\n"
    }

    static func bootstrap(_ p: WebRuntimeProfile, translate: GameTranslation? = nil, upscale: GameUpscale? = nil,
                          retina: Bool = false) throws -> String {
        // 壊れた package.json でシムごと落ちないよう、パースしてから直列化し直す
        let parsed = p.manifestJSON.flatMap { JSONValue.parse(Data($0.utf8)) }
        let manifest: JSONValue = if case .object? = parsed { parsed! } else { .object([:]) }
        let boot = Boot(entry: p.entry.string, saveDirectory: p.saveDirectory.string, manifest: manifest, host: p.host,
                        process: .init(mainModule: p.process.mainModule, cwd: p.process.cwd, execPath: p.process.execPath,
                                       platform: p.process.platform, env: p.process.env),
                        translate: translate.map { .init(target: $0.target, images: $0.images) }, upscale: upscale.map { .init(kinds: $0.kinds.map(\.rawValue).sorted(), wait: $0.wait ? GameUpscale.waitLimit * 1000 : 0) },
                        retina: retina || upscale != nil ? true : nil)
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return "window.__hatoba = " + String(decoding: try e.encode(boot), as: UTF8.self) + ";"
    }

    private struct Boot: Encodable {
        struct Process: Encodable {
            var mainModule, cwd, execPath, platform: String
            var env: [String: String]
        }
        var entry, saveDirectory: String
        var manifest: JSONValue
        var host: ShimHost
        var process: Process
        /// 翻訳するときだけ (bridge.md §8)。
        var translate: Translate?
        /// 大きな画像を AI で 2 倍にするときだけ (bridge.md §9)。
        var upscale: Upscale?
        /// MV/MZ を Retina の解像度で描くときだけ true。upscale があるときはいつも true。
        var retina: Bool?

        struct Upscale: Encodable {
            /// `GameUpscale.Kind` の rawValue
            var kinds: [String]
            /// 画像を出すまで拡大を待つ長さ (ミリ秒)。0 なら待たない。
            var wait: Double
        }

        struct Translate: Encodable {
            var target: String
            /// 画像の中の文字も訳す (試験的)
            var images: Bool
        }
    }
}

/// 外への読み込みを止める規則。一度だけ作って使い回す。
@MainActor
private enum NetworkBlock {
    /// url-filter は `|` が使えないので、スキームごとに分ける。
    static let json = "[" + ["^https?://", "^wss?://", "^ftp://"]
        .map { #"{"trigger":{"url-filter":"\#($0)"},"action":{"type":"block"}}"# }.joined(separator: ",") + "]"
    static var cached: WKContentRuleList?

    static func rules() async throws -> WKContentRuleList {
        if let cached { return cached }
        guard let list = try await WKContentRuleListStore.default()
            .compileContentRuleList(forIdentifier: "net.sudosan.hatoba.block-network", encodedContentRuleList: json)
        else { throw CocoaError(.featureUnsupported) }
        cached = list
        return list
    }
}
