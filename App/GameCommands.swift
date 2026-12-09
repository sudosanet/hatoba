import SwiftUI

extension FocusedValues {
    /// 前面のゲームウィンドウ (開き終えたものだけ)。
    @Entry var gameSession: GameSession?
}

enum Scaling: String, CaseIterable, Identifiable {
    case smooth, pixelated, integer
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .smooth: "Bilinear"
        case .pixelated: "Nearest Neighbor"
        case .integer: "Integer Scaling"
        }
    }

    /// Integer Scaling も最近傍で拡大する (バイリニアにするとぼやけて整数倍の意味が無い)。
    var isPixelated: Bool { self != .smooth }

    static var current: Scaling { UserDefaults.standard.string(forKey: SettingsKey.scaling).flatMap(Scaling.init) ?? .smooth }
}

struct ScalingPicker: View {
    @AppStorage(SettingsKey.scaling) private var scaling = Scaling.smooth

    var body: some View {
        Picker("Scaling", selection: $scaling) {
            ForEach(Scaling.allCases) { Text($0.title).tag($0) }
        }
    }
}

struct GameCommands: Commands {
    @AppStorage(SettingsKey.translationEnabled) private var translationEnabled = false
    @FocusedValue(\.gameSession) private var session
    @Environment(\.openWindow) private var openWindow
    @AppStorage(SettingsKey.developerMode) private var developerMode = false

    var body: some Commands {
        CommandMenu("Game") {
            Group { gameItems }.disabled(session == nil)
        }

        CommandGroup(before: .toolbar) {
            Group {
                Button("Actual Size") { session?.zoom(.actual) }
                    .keyboardShortcut("0")
                Button("Zoom In") { session?.zoom(.in) }
                    .keyboardShortcut("+")
                Button("Zoom Out") { session?.zoom(.out) }
                    .keyboardShortcut("-")
            }
            .disabled(session == nil)
            ScalingPicker()
            Divider()
        }

        CommandMenu("Develop") {
            Group {
                Button("Show Log") { openWindow(id: "log") }
                Button("Export Compatibility Report…") { session?.exportReport() }
                    .disabled(session == nil)
            }
            .disabled(!isDeveloper)
        }
    }

    @ViewBuilder private var gameItems: some View {
        // ⌘R: MV の F5 はページが受けるのでぶつからない
        Button("Reset") { session?.reset() }
            .keyboardShortcut("r")
        Toggle("Mute", isOn: Binding(get: { session?.muted ?? false }, set: { session?.muted = $0 }))
            .keyboardShortcut("m", modifiers: [.command, .option])
        Button("Take Screenshot") { session?.screenshot() }
            .keyboardShortcut("s", modifiers: [.command, .shift])
        // 開いているゲームは開き直すまで変わらない
        Toggle("Translate Games", isOn: $translationEnabled)
            .disabled(TranslationModel.shared.state != .ready)
        Divider()
        Button("Show Save Folder in Finder") { session?.reveal(.save) }
        Button("Show Game Folder in Finder") { session?.reveal(.game) }
        Button("Show Backups in Finder") { session?.reveal(.backups) }
        Divider()
        Menu("Read Included Text") {
            ForEach(session?.textFiles ?? [], id: \.self) { url in
                Button(url.lastPathComponent) {
                    if let doc = TextDocument(url) { openWindow(value: doc) }
                }
            }
        }
        .disabled(session?.textFiles.isEmpty ?? true)
    }

    private var isDeveloper: Bool { SettingsKey.isDeveloper(developerMode) }
}
