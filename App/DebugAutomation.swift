#if DEBUG
import AppKit
import HatobaWeb
import OSLog
import WebKit

private let log = Logger(subsystem: SettingsKey.subsystem, category: "automation")

/// Debug ビルドだけ。`Automation/<名前>.json` のコマンドを実行し、結果を `<名前>.out.json` に書く (docs/development.md 4 章)。
@MainActor
enum DebugAutomation {
    static let directory = URL.applicationSupportDirectory.appending(path: "Automation", directoryHint: .isDirectory)
    private static var timer: Timer?
    private static weak var model: AppModel?

    static func start(model: AppModel) {
        guard timer == nil else { return }
        self.model = model
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { _ in Task { @MainActor in await poll() } }
        log.notice("automation: \(directory.path(percentEncoded: false), privacy: .public)")
    }

    /// `js` がダイアログで止まっても `answer` で答えられるよう、コマンドごとに別の Task で動かす。
    private static var running: Set<String> = []

    private static func poll() async {
        let files = ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "json" && !$0.lastPathComponent.hasSuffix(".out.json") && !running.contains($0.lastPathComponent) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in files {
            running.insert(file.lastPathComponent)
            Task {
                defer { running.remove(file.lastPathComponent) }
                var result: [String: Any]
                do {
                    let data = try Data(contentsOf: file)
                    try FileManager.default.removeItem(at: file)
                    guard let cmd = try JSONSerialization.jsonObject(with: data) as? [String: Any], let op = cmd["op"] as? String else {
                        throw Failure("not a command")
                    }
                    result = ["ok": true, "result": try await run(op, cmd)]
                } catch {
                    try? FileManager.default.removeItem(at: file)
                    result = ["ok": false, "error": "\(error)"]
                }
                let out = file.deletingPathExtension().appendingPathExtension("out.json")
                let data = (try? JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])) ?? Data()
                try? data.write(to: out, options: .atomic)
            }
        }
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    private static var session: GameSession? { model?.sessions.values.max { $0.startedAt < $1.startedAt } }

    private static func run(_ op: String, _ cmd: [String: Any]) async throws -> Any {
        switch op {
        case "menus":
            return NSApp.mainMenu?.items.map { menuItem($0) } ?? []
        case "menu":
            guard let path = cmd["path"] as? [String], !path.isEmpty else { throw Failure("path: [メニュー, 項目, ...]") }
            var menu = NSApp.mainMenu
            for (n, title) in path.enumerated() {
                if let menu { open(menu) }
                guard let m = menu, let i = m.items.firstIndex(where: { $0.title == title }) else { throw Failure("no menu item: \(title)") }
                if n == path.count - 1 {
                    guard m.items[i].isEnabled || cmd["force"] as? Bool == true else { throw Failure("disabled: \(title)") }
                    m.performActionForItem(at: i)
                } else {
                    menu = m.items[i].submenu
                }
            }
            try await Task.sleep(for: .milliseconds(300))
            return "pressed"
        case "js":
            guard let code = cmd["code"] as? String, let game = session?.game else { throw Failure("code と開いたゲームが要る") }
            // 構文エラーがページの onerror に届かないよう、ページの中で関数にする
            return jsonSafe(try await game.page.callJavaScript("return await new (Object.getPrototypeOf(async function () {}).constructor)(code)()", arguments: ["code": code]))
        case "state":
            return [
                "active": NSApp.isActive,
                "windows": NSApp.windows.filter(\.isVisible).map { w in
                    ["title": w.title, "frame": "\(w.frame)", "key": w.isKeyWindow, "fullScreen": w.styleMask.contains(.fullScreen),
                     "panel": (w as? NSSavePanel).map { "\($0.directoryURL?.path(percentEncoded: false) ?? "") | \($0.message ?? "")" } ?? ""] as [String: Any]
                },
                "games": (model?.sessions.values.sorted { $0.startedAt < $1.startedAt } ?? []).map { s in
                    ["title": s.title, "resolution": "\(s.resolution)", "shown": "\(s.shownSize)", "muted": s.muted,
                     "loaded": s.game != nil, "textFiles": s.textFiles.map(\.lastPathComponent),
                     "prompts": s.prompts.map { "\($0.title) | \($0.message)" }] as [String: Any]
                },
                // アプリが保存した設定 (既定値のままのものは出ない)
                "defaults": (Bundle.main.bundleIdentifier.flatMap(UserDefaults.standard.persistentDomain(forName:)) ?? [:])
                    .mapValues(jsonSafe),
            ]
        case "activate":
            // メニューはアプリが前面にあるときの状態で確かめる
            NSApp.activate()
            if let w = NSApp.windows.first(where: { $0.title == session?.title }) {
                if w.isMiniaturized { w.deminiaturize(nil) }
                w.makeKeyAndOrderFront(nil)
            }
            try await Task.sleep(for: .milliseconds(500))
            return NSApp.isActive
        case "key":
            // {"key": "m", "mods": ["command", "option"]}。キーコードは US 配列
            guard let key = cmd["key"] as? String, let w = NSApp.keyWindow else { throw Failure("key と前面のウィンドウが要る") }
            let names: [String: NSEvent.ModifierFlags] = ["command": .command, "option": .option, "shift": .shift, "control": .control]
            let mods = (cmd["mods"] as? [String] ?? ["command"]).reduce(into: NSEvent.ModifierFlags()) { $0.insert(names[$1] ?? []) }
            // 本物の ⇧ 付きは大文字で届く
            let chars = mods.contains(.shift) ? key.uppercased() : key
            guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                           isARepeat: false, keyCode: keyCodes[key] ?? 0) else { throw Failure("event") }
            // ウィンドウ → (WebView はページに渡してから戻す) → メニューのショートカット、の順に届く
            NSApp.sendEvent(e)
            if let up = NSEvent.keyEvent(with: .keyUp, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                         windowNumber: w.windowNumber, context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                         isARepeat: false, keyCode: e.keyCode) { NSApp.sendEvent(up) }
            try await Task.sleep(for: .seconds(1.5))
            return "sent"
        case "screenshot":
            // アプリが後ろにあっても撮れるよう直接撮る。PNG のパスを返す
            guard let game = session?.game else { throw Failure("no game") }
            let url = directory.appending(path: "screenshot-\(Int(Date.now.timeIntervalSince1970 * 1000)).png")
            try await game.screenshot().write(to: url)
            return url.path(percentEncoded: false)
        case "answer":
            // 起動前チェック・外部リンクなどのアラートに答える
            guard let s = session, let p = s.prompts.first else { throw Failure("no prompt") }
            s.answer(p.id, cmd["ok"] as? Bool ?? true)
            return p.title
        case "set":
            guard let key = cmd["key"] as? String else { throw Failure("key") }
            UserDefaults.standard.set(cmd["value"], forKey: key)
            return "set"
        case "fullscreen":
            guard let w = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible && $0.title == session?.title }) else { throw Failure("no window") }
            w.toggleFullScreen(nil)
            try await Task.sleep(for: .seconds(1.5))
            return w.styleMask.contains(.fullScreen)
        case "translationModel":
            // {"action": "start" | "cancel"}。今の状態を返す
            let m = TranslationModel.shared
            switch cmd["action"] as? String {
            case "start": m.startDownload()
            case "cancel": m.cancelDownload()
            default: break
            }
            return "\(m.state)"
        case "close":
            guard let w = NSApp.windows.first(where: { $0.isVisible && $0.title == (cmd["title"] as? String ?? session?.title) }) else { throw Failure("no window") }
            w.performClose(nil)
            return "closed"
        default:
            throw Failure("unknown op \(op)")
        }
    }

    /// 人がメニューを開いたときと同じく、SwiftUI に中身と有効・無効を作り直させる。
    private static func open(_ menu: NSMenu) {
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.delegate?.menuWillOpen?(menu)
        menu.update()
        menu.delegate?.menuDidClose?(menu)
    }

    private static let keyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15,
        "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "+": 24, "9": 25, "7": 26, "-": 27, "8": 28,
        "0": 29, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, ",": 43, ".": 47,
    ]

    private static func menuItem(_ item: NSMenuItem) -> [String: Any] {
        if let sub = item.submenu { open(sub) }
        var d: [String: Any] = ["title": item.title, "enabled": item.isEnabled]
        if item.state == .on { d["checked"] = true }
        if !item.keyEquivalent.isEmpty { d["key"] = item.keyEquivalent }
        if let sub = item.submenu { d["items"] = sub.items.filter { !$0.isSeparatorItem }.map { menuItem($0) } }
        return d
    }

    private static func jsonSafe(_ v: Any?) -> Any {
        guard let v else { return NSNull() }
        if JSONSerialization.isValidJSONObject([v]) { return v }
        return "\(v)"
    }
}
#endif
