import HatobaKit
import SwiftUI

/// Retina での描画と AI での画像の拡大の設定を、次に開くゲームに渡す。モデルはアプリに入っている。
@MainActor enum Upscale {
    /// すべてのゲームで 1 つ (モデルを読むのは最初に使うとき 1 回)。
    nonisolated static let upscaler = ImageUpscaler(directory: URL.applicationSupportDirectory.appending(path: "Upscale"))

    static func key(_ kind: GameUpscale.Kind) -> String { SettingsKey.upscaleKind + kind.rawValue }

    /// 既定でオンの設定 (@AppStorage の既定値と同じ)。
    static func registerDefaults() {
        var d: [String: Any] = [SettingsKey.upscaleTransparent: true, SettingsKey.retinaRendering: true]
        for kind in GameUpscale.Kind.allCases { d[key(kind)] = true }
        UserDefaults.standard.register(defaults: d)
    }

    /// 設定がオフなら nil。
    static var game: GameUpscale? {
        let d = UserDefaults.standard
        guard d.bool(forKey: SettingsKey.upscaleImages) else { return nil }
        return GameUpscale(upscaler: upscaler, noise: d.integer(forKey: SettingsKey.upscaleNoise),
                           transparent: d.bool(forKey: SettingsKey.upscaleTransparent),
                           kinds: Set(GameUpscale.Kind.allCases.filter { d.bool(forKey: key($0)) }),
                           wait: d.bool(forKey: SettingsKey.upscaleWait))
    }

    static var retina: Bool { UserDefaults.standard.bool(forKey: SettingsKey.retinaRendering) }
}

/// 表示タブの「Retina の解像度で描く」と「waifu2x で拡大」。
struct UpscaleSections: View {
    @AppStorage(SettingsKey.retinaRendering) private var retina = true
    @AppStorage(SettingsKey.upscaleImages) private var upscale = false
    @AppStorage(SettingsKey.upscaleNoise) private var noise = 0
    @AppStorage(SettingsKey.upscaleTransparent) private var transparent = true
    @AppStorage(SettingsKey.upscaleWait) private var wait = false
    @State private var cacheSize: Int?
    @State private var deleteError: String?

    var body: some View {
        Section {
            Toggle(isOn: upscale ? .constant(true) : $retina) {
                Label("Draw at Retina Resolution", systemImage: "sparkles.tv")
                Text("WebGL games only.")
            }
            .disabled(upscale)
            Toggle(isOn: $upscale) {
                Label("Upscale Large Images with waifu2x (Experimental)", systemImage: "wand.and.sparkles")
                Text("Model: UpConv7 (art)")
            }
        } footer: {
            Text("Takes effect for the next game you open.")
        }
        Section {
            Picker("Noise Reduction", selection: $noise) {
                Text("None").tag(-1)
                Text("Low").tag(0)
                Text("Medium").tag(1)
                Text("High").tag(2)
                Text("Highest").tag(3)
            }
            LabeledContent("Images to Upscale") {
                VStack(alignment: .leading) {
                    KindToggle(kind: .pictures, title: "Pictures (Event Art, Portraits)")
                    KindToggle(kind: .titles, title: "Title Screens")
                    KindToggle(kind: .backgrounds, title: "Backgrounds")
                    KindToggle(kind: .enemies, title: "Enemies")
                    KindToggle(kind: .characters, title: "Character Sprites (Novel Games)")
                }
            }
            Toggle("Include Images with Transparency", isOn: $transparent)
            Toggle(isOn: $wait) {
                Text("Show Images Only After Upscaling")
                Text("Hides the switch to the upscaled image, but images can appear up to 1 second later. WebGL games only.")
            }
            LabeledContent("Upscaled Images") {
                HStack {
                    if let cacheSize { Text(Int64(cacheSize), format: .byteCount(style: .file)) }
                    Button("Delete") {
                        Task {
                            do {
                                try await Task.detached { try Upscale.upscaler.clearCache() }.value
                            } catch {
                                deleteError = error.localizedDescription
                            }
                            cacheSize = await Task.detached { Upscale.upscaler.cacheSize() }.value
                        }
                    }
                    .disabled(cacheSize == 0)
                }
            }
        } header: {
            Text(verbatim: "waifu2x")
        }
        .disabled(!upscale)
        .task { cacheSize = await Task.detached { Upscale.upscaler.cacheSize() }.value }
        .alert("Can't delete.", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
        } message: {
            Text(verbatim: deleteError ?? "")
        }
    }
}

private struct KindToggle: View {
    @AppStorage private var on: Bool
    let title: LocalizedStringKey

    init(kind: GameUpscale.Kind, title: LocalizedStringKey) {
        _on = AppStorage(wrappedValue: true, Upscale.key(kind))
        self.title = title
    }

    var body: some View { Toggle(title, isOn: $on).toggleStyle(.checkbox) }
}
