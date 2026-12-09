import HatobaKit
import HatobaWeb
import SwiftUI

@Observable
final class AppModel {
    var choosingFolder = false
    /// 開いているゲーム (Debug の自動操作が使う)。
    var sessions: [UUID: GameSession] = [:]
    /// URL はサンドボックスのアクセス権を持つので文字列にしない。
    var folders: [UUID: URL] = [:]
    /// `defaultWindowPlacement` で取る。
    var display: CGSize?
    /// セキュリティスコープを開始できたウィンドウ。
    private var scoped: Set<UUID> = []

    func open(_ url: URL, with openWindow: OpenWindowAction) {
        // 開始と停止は OS が数えるので、ウィンドウごとに 1 回ずつ呼べばよい
        let id = UUID()
        if url.startAccessingSecurityScopedResource() { scoped.insert(id) }
        folders[id] = url
        openWindow(value: id)
    }

    func close(_ id: UUID) {
        sessions[id] = nil
        if let url = folders.removeValue(forKey: id), scoped.remove(id) != nil { url.stopAccessingSecurityScopedResource() }
    }
}

@main
struct HatobaApp: App {
    @State private var model = AppModel()
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    init() {
        Upscale.registerDefaults()
    }

    var body: some Scene {
        Window(Text(verbatim: "Hatoba"), id: "welcome") {
            WelcomeView(model: model)
        }
        .defaultLaunchBehavior(.presented)
        .handlesExternalEvents(matching: ["*"])   // Finder・Dock から開いたフォルダはここで受ける
        .commands { HatobaCommands(model: model) }

        WindowGroup(for: UUID.self) { $id in
            if let id { GameView(id: id, model: model) }
        }
        .windowResizability(.contentSize)
        .defaultWindowPlacement { [model] _, context in
            model.display = context.defaultDisplay.visibleRect.size
            return WindowPlacement()   // ゲームの解像度が分かってから合わせる
        }
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
        .commands { GameCommands() }

        WindowGroup(for: TextDocument.self) { $doc in
            if let doc { TextViewer(doc: doc) }
        }
        .commandsRemoved()
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])

        Window("Log", id: "log") { LogViewer() }
            .commandsRemoved()   // ウインドウメニューに出さない (開発メニューから開く)
            .restorationBehavior(.disabled)
            .handlesExternalEvents(matching: [])

        Settings { SettingsView() }
    }
}

struct HatobaCommands: Commands {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open…") {
                openWindow(id: "welcome")
                model.choosingFolder = true
            }
            .keyboardShortcut("o")
        }
    }
}

/// 終える前に、まだ書いていない訳 (1 秒ごとにまとめて書く) を書く。
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await TranslationModel.shared.save()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
