import HatobaKit
import SwiftUI

/// UserDefaults のキー。すべてのゲームに共通。偽が既定のものは登録しない。
enum SettingsKey {
    /// ログのサブシステム (バンドル ID と同じ)。
    nonisolated static let subsystem = "net.sudosan.hatoba"
    /// アプリの言語 (`AppLanguage`)。システムのキーをアプリのドメインに置く。
    static let appleLanguages = "AppleLanguages"

    /// Debug はいつも、Release は開発者モードのときだけ。
    static func isDeveloper(_ developerMode: Bool = UserDefaults.standard.bool(forKey: developerMode)) -> Bool {
        #if DEBUG
        true
        #else
        developerMode
        #endif
    }

    /// 開いているゲームにもすぐ効く。
    static let allowsNetwork = "allowsNetwork"
    /// 起動時の書き込み先を決めるので、次に開いたゲームから効く。
    static let allowsFileRewrite = "allowsFileRewrite"
    /// `Scaling` の rawValue。開いているゲームにもすぐ効く。
    static let scaling = "scaling"
    /// 最後に使った倍率 (Double)。次に開いたゲームの最初の大きさ。
    static let scale = "scale"
    /// Release で開発メニューと Web インスペクタを出す (Debug はいつも出す)。
    static let developerMode = "developerMode"
    /// 次に開いたゲームから効く。
    static let translationEnabled = "translationEnabled"
    /// 訳す先の言語コード (PLaMo 3 Translate の言語)。空なら自動 (`AppLanguage` に合わせる)。
    static let translationTarget = "translationTarget"
    /// ゲームの言語が訳す先と同じと判定されても訳す (判定が違うとき用)。
    static let translationAlways = "translationAlways"
    /// ピクチャとタイトルの画像の中の文字も訳す (試験的)。
    static let translationImages = "translationImages"
    /// PLaMo Community License に同意した。
    static let translationAgreed = "translationAgreed"
    /// 大きな画像を AI (waifu2x) で 2 倍にして、Retina の解像度で描く (試験的)。ここから下の upscale と retina は次に開いたゲームから効く。
    static let upscaleImages = "upscaleImages"
    /// MV/MZ を Retina の解像度で描く (既定はオン。upscaleImages がオンならいつも)。
    static let retinaRendering = "retinaRendering"
    /// ノイズ除去の強さ (Int)。-1 はなし、0〜3。
    static let upscaleNoise = "upscaleNoise"
    /// 透明なところがある画像も拡大する。
    static let upscaleTransparent = "upscaleTransparent"
    /// MV/MZ で拡大が終わるまで画像を出さずに待つ (長くても 1 秒)。
    static let upscaleWait = "upscaleWait"
    /// 後ろに `GameUpscale.Kind` の rawValue を付けたキーで、その種類を拡大するか。
    static let upscaleKind = "upscaleKind."
}

/// 設定ウィンドウの項目。描画などの設定はここにケースを足し、`page` にページを足す。
enum SettingsTab: String, CaseIterable, Identifiable {
    case display, translation, safety, developer, about
    var id: Self { self }

    var title: LocalizedStringKey {
        switch self {
        case .display: "Display"
        case .translation: "Translation"
        case .safety: "Network & Files"
        case .developer: "Developer"
        case .about: "About"
        }
    }

    var subtitle: LocalizedStringKey {
        switch self {
        case .display: "Scaling and image quality"
        case .translation: "Play games in your language"
        case .safety: "Both are off by default"
        case .developer: "For games that don't work"
        case .about: "Version"
        }
    }

    var symbol: String {
        switch self {
        case .display: "display"
        case .translation: "character.bubble.fill"
        case .safety: "lock.shield.fill"
        case .developer: "hammer.fill"
        case .about: "info.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .display: .purple
        case .translation: .teal
        case .safety: .blue
        case .developer: .gray
        case .about: .indigo
        }
    }
}

struct SettingsView: View {
    @State private var tab = SettingsTab.display

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            Group {
                if tab == .about { AboutTab() } else { SettingsPage(tab: tab) { page(tab) } }
            }
                .id(tab)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))
        }
        .ignoresSafeArea(.container, edges: .top)
        .toolbar(removing: .title)
        .toolbarBackground(.hidden, for: .windowToolbar)
        .frame(width: 720, height: 480)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsTab.allCases) { t in
                Button { tab = t } label: {
                    HStack(spacing: 9) {
                        SettingsIcon(symbol: t.symbol, color: t.color)
                        Text(t.title).font(.callout.weight(tab == t ? .semibold : .regular))
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .foregroundStyle(tab == t ? Color.white : Color.primary)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(tab == t ? Color.accentColor : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.top, 44)   // 信号ボタンの下から
        .frame(width: 200)
        .background(Color.primary.opacity(0.035))
    }

    @ViewBuilder private func page(_ t: SettingsTab) -> some View {
        switch t {
        case .display: DisplayTab()
        case .translation: TranslationTab()
        case .safety: SafetyTab()
        case .developer: DeveloperTab()
        case .about: EmptyView()   // 見出しの無いページなので body で AboutTab を出す
        }
    }
}

struct DisplayTab: View {
    var body: some View {
        Form {
            Section {
                ScalingPicker().pickerStyle(.radioGroup)
            } footer: {
                Text("Nearest Neighbor keeps pixel art sharp. Integer Scaling also keeps the window at whole multiples.")
            }
            UpscaleSections()
            LanguageSection()
        }
        .formStyle(.grouped)
    }
}

struct DeveloperTab: View {
    var body: some View {
        Form {
            BoolSetting(key: SettingsKey.developerMode, title: "Developer Mode", symbol: "hammer",
                        detail: "Shows the Develop menu and allows Safari's Web Inspector. Takes effect for the next game you open.")
        }
        .formStyle(.grouped)
    }
}

struct SafetyTab: View {
    @AppStorage(SettingsKey.allowsFileRewrite) private var allowsFileRewrite = false
    @State private var confirmingRewrite = false

    var body: some View {
        Form {
            Section("Network") {
                BoolSetting(key: SettingsKey.allowsNetwork, title: "Allow Network Access", symbol: "network",
                            detail: "Some games send usage data or update themselves. Applies immediately.")
            }
            Section("Files") {
                Toggle(isOn: Binding(get: { allowsFileRewrite },
                                     set: { if $0 { confirmingRewrite = true } else { allowsFileRewrite = false } })) {
                    Label("Allow File Rewriting", systemImage: "square.and.pencil")
                    Text("For games that update themselves. Hatoba backs up each file first. Takes effect for the next game you open.")
                }
            }
        }
        .formStyle(.grouped)
        .alert("Allow games to rewrite their own files?", isPresented: $confirmingRewrite) {
            Button("Allow") { allowsFileRewrite = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The original game folders will be changed. Hatoba keeps a copy of each file before it is changed.")
        }
    }
}

struct AboutTab: View {
    @State private var showingNotices = false
    @State private var copied = false

    private static let info = Bundle.main.infoDictionary ?? [:]
    static let version = info["CFBundleShortVersionString"] as? String ?? "?"
    static let build = info["CFBundleVersion"] as? String ?? "?"

    private static let chip: String = {
        var size = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buf = [CChar](repeating: 0, count: max(size, 1))
        sysctlbyname("machdep.cpu.brand_string", &buf, &size, nil, 0)
        let name = String(decoding: buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return name.isEmpty ? "Apple Silicon" : name
    }()

    private static let macOS: String = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion)\(v.patchVersion > 0 ? ".\(v.patchVersion)" : "")"
    }()

    private static let notices = Bundle.main.url(forResource: "NOTICE", withExtension: nil)
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""

    var body: some View {
        VStack(spacing: 0) {
            Spacer()
            AppIconView().padding(.bottom, 16)
            Text(verbatim: "Hatoba").font(.largeTitle.weight(.semibold))
                .padding(.bottom, 8)
            Button(action: copyVersion) {
                HStack(spacing: 4) {
                    (copied ? Text("Copied") : Text("Version \(Self.version)")).font(.body.weight(.medium))
                    if !copied { Text(verbatim: "(\(Self.build))").font(.body.monospacedDigit()).opacity(0.7) }
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12).padding(.vertical, 4)
                .background(Capsule().fill(Color.primary.opacity(0.05)))
            }
            .buttonStyle(.plain)
            .help(Text("Copy version, macOS, and chip"))
            HStack(spacing: 8) {
                Pill(symbol: "apple.logo", text: Self.macOS)
                Pill(symbol: "cpu", text: Self.chip)
            }
            .padding(.top, 10)
            Spacer()
            Button("Third-party notices") { showingNotices = true }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)
        }
        .padding(.top, 20)
        .sheet(isPresented: $showingNotices) { NoticesSheet(text: Self.notices) }
    }

    private func copyVersion() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("Hatoba \(Self.version) (\(Self.build)) / \(Self.macOS) / \(Self.chip)", forType: .string)
        copied = true
        Task { try? await Task.sleep(for: .seconds(1.5)); copied = false }
    }
}

private struct AppIconView: View {
    @State private var hover = false

    var body: some View {
        Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit()
            .frame(width: 128, height: 128)
            .brightness(hover ? 0.05 : 0)
            .onHover { h in withAnimation(.easeInOut(duration: 0.16)) { hover = h } }
    }
}

private struct Pill: View {
    let symbol: String
    let text: String

    var body: some View {
        Label(text, systemImage: symbol)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(Capsule().fill(Color.primary.opacity(0.05)))
            .foregroundStyle(.secondary)
    }
}

private struct NoticesSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Text(verbatim: text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
            }
            Divider()
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 600, height: 440)
    }
}

/// `AppleLanguages` をアプリのドメインに書く (反映は再起動後)。ゲームもこの言語に訳す。
enum AppLanguage: String, CaseIterable, Identifiable {
    case system, en, ja
    var id: Self { self }

    static var stored: AppLanguage {
        let domain = Bundle.main.bundleIdentifier.flatMap(UserDefaults.standard.persistentDomain(forName:))
        return (domain?[SettingsKey.appleLanguages] as? [String])?.first.flatMap { AppLanguage(rawValue: String($0.prefix(2))) } ?? .system
    }

    func store() {
        if self == .system {
            UserDefaults.standard.removeObject(forKey: SettingsKey.appleLanguages)
        } else {
            UserDefaults.standard.set([rawValue], forKey: SettingsKey.appleLanguages)
        }
    }
}

struct LanguageSection: View {
    @State private var choice = AppLanguage.stored
    /// 起動したときの言語 (タブを行き来しても変えない)。
    private static let launched = AppLanguage.stored

    var body: some View {
        Section {
            Picker(selection: $choice) {
                Text("Follow System").tag(AppLanguage.system)
                Text(verbatim: "English").tag(AppLanguage.en)
                Text(verbatim: "日本語").tag(AppLanguage.ja)
            } label: {
                Label("Language", systemImage: "globe")
            }
            .onChange(of: choice) { choice.store() }
        } footer: {
            HStack {
                Text("Applies after restarting Hatoba.")
                Spacer()
                if choice != Self.launched { Button("Restart Now") { Self.relaunch() } }
            }
        }
    }

    private static func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }
}

// MARK: - 部品

struct SettingsIcon: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 22

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).fill(color.gradient))
    }
}

struct SettingsPage<Content: View>: View {
    let tab: SettingsTab
    @ViewBuilder var content: Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                SettingsIcon(symbol: tab.symbol, color: tab.color, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(tab.title).font(.title2.weight(.bold))
                    Text(tab.subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.top, 38)
            .padding(.bottom, 4)
            content
        }
    }
}

struct BoolSetting: View {
    @AppStorage private var on: Bool
    let title: LocalizedStringKey, symbol: String, detail: LocalizedStringKey

    init(key: String, title: LocalizedStringKey, symbol: String, detail: LocalizedStringKey) {
        _on = AppStorage(wrappedValue: false, key)
        (self.title, self.symbol, self.detail) = (title, symbol, detail)
    }

    var body: some View {
        Toggle(isOn: $on) {
            Label(title, systemImage: symbol)
            Text(detail)
        }
    }
}
