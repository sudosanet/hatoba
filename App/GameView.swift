import HatobaKit
import HatobaWeb
import AppKit
import OSLog
import SwiftUI
import UniformTypeIdentifiers
import WebKit

private let log = Logger(subsystem: SettingsKey.subsystem, category: "game")

/// ゲームの実解像度で開き、縦横比を保って拡縮する (余りは黒)。
struct GameView: View {
    let id: UUID
    let model: AppModel
    @State private var session = GameSession()
    @FocusState private var focused: Bool
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openURL) private var openURL
    @AppStorage(SettingsKey.allowsNetwork) private var allowsNetwork = false
    @AppStorage(SettingsKey.scaling) private var scaling = Scaling.smooth

    var body: some View {
        content
            .containerBackground(.black, for: .window)
            .navigationTitle(session.title)
            .alert(session.prompts.first?.title ?? "", isPresented: promptShown, presenting: session.prompts.first) { p in
                if let confirm = p.confirm {
                    Button(confirm) { session.answer(p.id, true) }
                    Button("Cancel", role: .cancel) { session.answer(p.id, false) }
                } else {
                    Button("OK") { session.answer(p.id, true) }
                }
            } message: { p in
                Text(verbatim: p.message)
            }
            .onChange(of: session.closeRequested) { _, close in if close { dismissWindow() } }
            // Finder・Dock から開くとようこそ画面が再び出ることがあるので、開けた後にも閉じる
            .onChange(of: session.game == nil) { _, none in if !none { dismissWindow(id: "welcome") } }
            .onChange(of: allowsNetwork) { _, allowed in session.setAllowsNetwork(allowed) }
            .onChange(of: scaling) { _, s in session.setScaling(s) }
            // メニューはこの値が変わったときだけ作り直されるので、開き終えてから渡す
            .focusedSceneValue(\.gameSession, session.game == nil ? nil : session)
            .task {
                dismissWindow(id: "welcome")
                guard let folder = model.folders[id] else { return dismissWindow() }
                model.sessions[id] = session
                await session.start(folder, display: model.display, openURL: openURL)
            }
            .onDisappear {
                session.stop()
                model.close(id)
                if model.folders.isEmpty { openWindow(id: "welcome") }
            }
    }

    /// ボタン以外で閉じられたらキャンセルとして答える (答えたあとの false は無視される)。
    private var promptShown: Binding<Bool> {
        let shown = session.prompts.first?.id
        return Binding(get: { shown != nil }, set: { if !$0, let shown { session.answer(shown, false) } })
    }

    @ViewBuilder private var content: some View {
        // 整数倍のみは、メニューの拡大・縮小でだけ大きさを変える
        let size = session.size, res = session.resolution, fixed = session.isPinned || scaling == .integer
        if let game = session.game {
            WebView(game.page)
                .webViewElementFullscreenBehavior(.enabled)
                .aspectRatio(res.width / res.height, contentMode: .fit)
                .frame(minWidth: fixed ? size.width : res.width / 4, idealWidth: size.width, maxWidth: fixed ? size.width : .infinity,
                       minHeight: fixed ? size.height : res.height / 4, idealHeight: size.height, maxHeight: fixed ? size.height : .infinity)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { session.shownSize = $0 }
                .focused($focused)   // これが無いとキー入力がページに届かない
                .onAppear { focused = true }
        } else {
            Color.black.frame(width: 640, height: 360)
                .overlay { ProgressView().controlSize(.small) }   // ネットワークドライブでは検出に数秒かかる
        }
    }
}

@Observable
final class GameSession: WebGameDelegate {
    /// `confirm` が nil なら OK だけ。
    struct Prompt: Identifiable {
        let id = UUID()
        var title: String
        var message = ""
        var confirm: String?
        var reply: (Bool) -> Void = { _ in }
    }

    private(set) var game: WebGame?
    private(set) var title = ""
    private(set) var resolution = CGSize(width: 640, height: 360)
    private(set) var size = CGSize(width: 640, height: 360)
    /// SwiftUI は中身の大きさが固定のときだけウィンドウを動かす。
    private(set) var isPinned = false
    /// タイトルバーの高さ。画面に収まる倍率から引く。
    private static let titleBar: CGFloat = 32
    var shownSize: CGSize = .zero
    private(set) var prompts: [Prompt] = []
    private(set) var closeRequested = false
    let startedAt = Date.now
    /// ゲームの F5 で読み直しても保つ (シムの sessionStorage)。
    var muted = false {
        didSet { control(muted: muted) }
    }
    /// 選ばれたフォルダの直下のテキスト (アセットは走査しない)。
    private(set) var textFiles: [URL] = []
    private var folder: URL?
    private var issues: [String] = []
    /// 互換性レポート用に、ゲームのエラーを新しいものから 200 件まで覚える。
    private var errors: [String] = []
    private var activity: (any NSObjectProtocol)?
    private var titleWatcher: Task<Void, Never>?
    /// 分からなければ縮めない。
    private var display: CGSize?
    private var openURL: OpenURLAction?

    func start(_ folder: URL, display: CGSize?, openURL: OpenURLAction) async {
        self.display = display
        self.openURL = openURL
        do {
            self.folder = folder
            let (web, issues) = try await GameStarter.start(folder) { warnings in
                await ask(Prompt(title: String(localized: "This game may not work correctly."), message: warnings,
                                 confirm: String(localized: "Play Anyway")))
            }
            self.issues = issues
            // 規則を用意できなければ開かない (黙って通信させない)
            try await web.setAllowsNetwork(UserDefaults.standard.bool(forKey: SettingsKey.allowsNetwork))
            // 用意する間にウィンドウを閉じた (.task が取り消された) なら動かさない
            if Task.isCancelled { web.stop(); return }
            game = web
            title = web.plan.title
            log.notice("game root: \(web.plan.source.path(percentEncoded: false), privacy: .public) entry: \(web.profile.entry.string, privacy: .public)")
            web.delegate = self
            fit(CGSize(width: web.profile.initialSize.width, height: web.profile.initialSize.height), keepScale: false)
            web.load()
            control(pixelated: Scaling.current.isPixelated)
            // ゲームの最中は App Nap で遅くならないようにする
            activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Playing a game")
            titleWatcher = Task { [weak self, page = web.page] in
                for await t in Observations({ page.title }) where !t.isEmpty { self?.title = t }
            }
            textFiles = await Self.textFiles(in: folder)
        } catch is CancellationError {
            closeRequested = true   // 警告を見て取りやめた
        } catch {
            log.error("can't open: \(GameStarter.describe(error), privacy: .public)")
            _ = await ask(Prompt(title: String(localized: "Can't open this game."), message: GameStarter.describe(error)))
            closeRequested = true
        }
    }

    func stop() {
        rememberScale()
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        game?.stop()
        titleWatcher?.cancel()
        prompts.forEach { $0.reply(false) }
        prompts = []
    }

    func setAllowsNetwork(_ allowed: Bool) {
        guard let game else { return }
        Task {
            do { try await game.setAllowsNetwork(allowed) } catch { log.error("can't change network access: \(error, privacy: .public)") }
        }
    }

    func answer(_ id: UUID, _ ok: Bool) {
        guard let i = prompts.firstIndex(where: { $0.id == id }) else { return }
        prompts.remove(at: i).reply(ok)
    }

    private func ask(_ prompt: Prompt) async -> Bool {
        await withCheckedContinuation { c in
            var p = prompt
            p.reply = { c.resume(returning: $0) }
            prompts.append(p)
        }
    }

    /// 初回は前に使った倍率、途中で変わったら今の倍率を保つ。画面に収まるよう縮める。
    private func fit(_ res: CGSize, keepScale: Bool) {
        let saved = UserDefaults.standard.double(forKey: SettingsKey.scale)
        var scale: CGFloat = saved > 0 ? saved : 1
        if keepScale, shownSize.width > 0, resolution.width > 0 { scale = shownSize.width / resolution.width }
        resolution = res
        apply(scale: scale)
    }

    /// 次のゲームの最初の大きさにする。フルスクリーンの大きさは覚えない (画面に収まる上限より大きい)。
    private func rememberScale() {
        guard resolution.width > 0, shownSize.width > 0 else { return }
        let scale = shownSize.width / resolution.width
        if let screen = display, scale > min(screen.width / resolution.width, (screen.height - Self.titleBar) / resolution.height) + 0.01 { return }
        UserDefaults.standard.set(scale, forKey: SettingsKey.scale)
    }

    enum Zoom { case actual, `in`, out }

    func zoom(_ z: Zoom) {
        guard resolution.width > 0 else { return }
        let now = shownSize.width > 0 ? shownSize.width / resolution.width : 1
        let integer = Scaling.current == .integer
        let scale: CGFloat = switch z {
        case .actual: 1
        case .in: integer ? now.rounded(.down) + 1 : now * 1.25
        case .out: integer ? max(1, now.rounded(.up) - 1) : max(0.25, now / 1.25)
        }
        UserDefaults.standard.set(scale, forKey: SettingsKey.scale)
        apply(scale: scale)
    }

    func setScaling(_ s: Scaling) {
        control(pixelated: s.isPixelated)
        if s == .integer, resolution.width > 0, shownSize.width > 0 { apply(scale: shownSize.width / resolution.width) }
    }

    /// 画面に収まるよう縮める。整数倍のみなら、収まる範囲で整数に丸める。
    private func apply(scale wanted: CGFloat) {
        let res = resolution
        var scale = wanted
        if let screen = display {
            scale = min(scale, screen.width / res.width, (screen.height - Self.titleBar) / res.height)
        }
        if Scaling.current == .integer, scale >= 1 { scale = scale.rounded(.down) }
        pin(CGSize(width: (res.width * scale).rounded(), height: (res.height * scale).rounded()))
    }

    // MARK: メニュー

    func reset() { game?.reload() }

    private func control(muted: Bool? = nil, pixelated: Bool? = nil) {
        guard let game else { return }
        Task {
            do { try await game.setControl(muted: muted, pixelated: pixelated) } catch { log.error("can't change sound or scaling: \(error, privacy: .public)") }
        }
    }

    func screenshot() {
        guard let game else { return }
        Task {
            do {
                let png = try await game.screenshot()
                let dir = URL.picturesDirectory.appending(path: "Hatoba", directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let stamp = Date.now.formatted(.verbatim("\(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\(second: .twoDigits)", timeZone: .current, calendar: .current))
                let name = (title.isEmpty ? "Hatoba" : title).replacing("/", with: "-").replacing(":", with: "-")
                try png.write(to: dir.appending(path: "\(name) \(stamp).png"), options: .withoutOverwriting)
                NSSound(named: "Grab")?.play()
            } catch {
                log.error("can't take a screenshot: \(error, privacy: .public)")
                _ = await ask(Prompt(title: String(localized: "Can't save the screenshot."), message: error.localizedDescription))
            }
        }
    }

    enum Place { case save, game, backups }

    func reveal(_ place: Place) {
        guard let game else { return }
        var url: URL? = switch place {
        case .save: game.saveFolder
        case .game: game.plan.source
        // アプリのコンテナの中なので作ってよい
        case .backups: FileSaveBackup(appSupportDirectory: .applicationSupportDirectory).folder(gameID: game.plan.gameID)
        }
        if place == .backups, let url { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        // セーブフォルダは最初のセーブまで無いので、あるところまで上がる
        while let u = url, !FileManager.default.fileExists(atPath: u.path(percentEncoded: false)), u.pathComponents.count > 1 {
            url = u.deletingLastPathComponent()
        }
        if let url { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    func exportReport() {
        guard let game else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "Hatoba Report - \(title).txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        var lines: [String] = [
            "Hatoba \(AboutTab.version) (\(AboutTab.build))",
            "macOS \(ProcessInfo.processInfo.operatingSystemVersionString)",
            "Title: \(title)",
            "Folder: \(folder?.lastPathComponent ?? "?")",
            "Engine: \(game.host)",
            "Entry: \(game.profile.entry.string)",
            "Resolution: \(Int(resolution.width))x\(Int(resolution.height))",
            "Network: \(game.allowsNetwork ? "allowed" : "blocked")",
        ]
        lines += ["", "Preflight:"] + (issues.isEmpty ? ["(none)"] : issues)
        lines += ["", "Errors (newest last):"] + (errors.isEmpty ? ["(none)"] : errors)
        let report = lines.joined(separator: "\n")
        do { try report.write(to: url, atomically: true, encoding: .utf8) } catch {
            log.error("can't write the report: \(error, privacy: .public)")
        }
    }

    /// 同梱のテキスト。ネットワークドライブでは遅いのでメインの外で読む。
    @concurrent
    nonisolated private static func textFiles(in folder: URL) async -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "txt" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    @ObservationIgnored private var unpin: Task<Void, Never>?

    private func pin(_ size: CGSize) {
        self.size = size
        isPinned = true
        unpin?.cancel()
        unpin = Task {
            guard (try? await Task.sleep(for: .milliseconds(300))) != nil else { return }
            isPinned = false
        }
    }

    // MARK: WebGameDelegate

    func webGame(_ game: WebGame, didReceive message: BridgeMessage) {
        switch message {
        case .console(let level, let text):
            // HatobaWeb がログに書く。レポート用にエラーだけ覚える
            if level != "info", level != "warn" {
                errors.append("[\(level)] \(text)")
                if errors.count > 200 { errors.removeFirst() }
            }
        case .resolution(let w, let h):
            log.notice("game resolution \(w)x\(h)")
            fit(CGSize(width: w, height: h), keepScale: true)
        case .windowClose:
            closeRequested = true
        case .windowResize(let w, let h):
            pin(CGSize(width: w, height: h))
        case .unknown(let type):
            log.notice("unknown message \(type, privacy: .public)")
        }
    }

    func webGame(_ game: WebGame, openExternal url: URL) {
        // 遷移の判断を止めないよう、答えを待たずに返る
        Task {
            if await ask(Prompt(title: String(localized: "Open this link in your browser?"), message: url.absoluteString,
                                confirm: String(localized: "Open"))) {
                openURL?(url)
            }
        }
    }

    func webGameWebContentDidTerminate(_ game: WebGame) {
        Task {
            _ = await ask(Prompt(title: String(localized: "The game stopped unexpectedly."),
                                 message: String(localized: "Close the window and open the game again.")))
        }
    }

    func webGame(_ game: WebGame, didFailNavigation error: any Error) {
        log.notice("navigation failed: \(error, privacy: .public)")
    }

    func webGame(_ game: WebGame, alert message: String) async {
        _ = await ask(Prompt(title: message))
    }

    func webGame(_ game: WebGame, confirm message: String) async -> Bool {
        await ask(Prompt(title: message, confirm: String(localized: "OK")))
    }
}
