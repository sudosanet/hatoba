import HatobaKit
import HatobaWeb
import OSLog
import SwiftUI

private let log = Logger(subsystem: SettingsKey.subsystem, category: "translation")

/// 翻訳モデルの状態と、アプリで 1 つの翻訳サービス。
@MainActor @Observable
final class TranslationModel {
    static let shared = TranslationModel()

    enum State: Equatable {
        case missing
        case downloading(Double)
        case ready
        case failed(String)
    }

    private(set) var state: State
    private var download: Task<Void, Never>?
    private var service: TranslationService?
    let directory = TranslationModelFiles.directory(in: .applicationSupportDirectory)

    private init() {
        state = TranslationModelFiles.isReady(directory) ? .ready : .missing
    }

    var isActive: Bool { UserDefaults.standard.bool(forKey: SettingsKey.translationEnabled) && state == .ready }

    /// 次に開くゲームに渡す。翻訳がオフか、モデルが無いか、ゲームが元から訳す先の言語なら nil。
    func gameTranslation(language: String?) -> GameTranslation? {
        guard isActive, language != Self.target || UserDefaults.standard.bool(forKey: SettingsKey.translationAlways) else { return nil }
        if service == nil {
            service = TranslationService(dataDirectory: URL.applicationSupportDirectory.appending(path: "Translations"),
                                         modelDirectory: directory)
        }
        Task { [service] in await service?.warmUp() }
        return GameTranslation(translator: service!, target: Self.target,
                               images: UserDefaults.standard.bool(forKey: SettingsKey.translationImages))
    }

    /// 自動なら設定の「言語」(システムに合わせるなら Mac の言語)。訳せない言語なら英語。
    static var target: String {
        let chosen = UserDefaults.standard.string(forKey: SettingsKey.translationTarget) ?? ""
        return TranslationModelFiles.languages.contains(chosen) ? chosen : automaticTarget
    }

    static var automaticTarget: String {
        TranslationModelFiles.language(for: (UserDefaults.standard.array(forKey: SettingsKey.appleLanguages) as? [String])?.first ?? "en")
    }

    func startDownload() {
        guard download == nil else { return }
        state = .downloading(0)
        download = Task {
            do {
                try await TranslationModelFiles.download(to: directory) { p in
                    Task { @MainActor in if case .downloading = self.state { self.state = .downloading(p) } }
                }
                state = .ready
            } catch is CancellationError {
                state = .missing
            } catch {
                log.error("can't download the translation model: \(error, privacy: .public)")
                state = .failed(error.localizedDescription)
            }
            download = nil
        }
    }

    /// まだ書いていない訳を書く (アプリを終えるとき)。
    func save() async {
        await service?.save()
    }

    func cancelDownload() {
        download?.cancel()
    }

    func delete() throws {
        try TranslationModelFiles.delete(directory)
        state = .missing
        service = nil   // 開いているゲームは、閉じるまで今の翻訳器を使う
    }
}

struct TranslationTab: View {
    @AppStorage(SettingsKey.translationEnabled) private var enabled = false
    @AppStorage(SettingsKey.translationImages) private var images = false
    @AppStorage(SettingsKey.translationAlways) private var always = false
    @AppStorage(SettingsKey.translationTarget) private var target = ""
    @AppStorage(SettingsKey.translationAgreed) private var agreed = false
    private let model = TranslationModel.shared
    @State private var showingLicense = false
    @State private var confirmingDelete = false
    @State private var deleteError: String?

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $enabled) {
                    Label("Translate Games", systemImage: "character.bubble")
                }
                Picker(selection: $target) {
                    Text("Automatic (\(name(TranslationModel.automaticTarget)))").tag("")
                    Divider()
                    ForEach(languages, id: \.code) { Text(verbatim: $0.name).tag($0.code) }
                } label: {
                    Label("Translate Into", systemImage: "globe")
                }
                Toggle(isOn: $images) {
                    Label("Translate Text in Images (Experimental)", systemImage: "photo")
                    Text("Redraws text in pictures and buttons.")
                }
                .disabled(!enabled)
                Toggle(isOn: $always) {
                    Label("Force Translation for All Games", systemImage: "exclamationmark.arrow.triangle.2.circlepath")
                    Text("For games that aren't translated.")
                }
                .disabled(!enabled)
            } header: {
                Text("Runs entirely on this Mac, without going online.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .textCase(nil)
            } footer: {
                Text("Takes effect for the next game you open.")
            }
            .disabled(model.state != .ready)
            Section {
                modelRow
            } header: {
                Text("Translation Model")
            } footer: {
                Text(verbatim: "Built with PLaMo")
                    .font(.callout.weight(.medium))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $showingLicense) {
            LicenseSheet(downloaded: model.state == .ready, accept: {
                agreed = true
                showingLicense = false
                model.startDownload()
            }, cancel: { showingLicense = false })
        }
        .alert("Delete the translation model?", isPresented: $confirmingDelete) {
            Button("Delete", role: .destructive) {
                do {
                    try model.delete()
                    enabled = false
                } catch {
                    deleteError = error.localizedDescription
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Translations already made stay. You can download the model again later.")
        }
        .alert("Can't delete.", isPresented: Binding(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
        } message: {
            Text(verbatim: deleteError ?? "")
        }
    }

    private func name(_ code: String) -> String { Locale.current.localizedString(forIdentifier: code) ?? code }

    private var languages: [(code: String, name: String)] {
        TranslationModelFiles.languages.map { ($0, name($0)) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    @ViewBuilder private var modelRow: some View {
        switch model.state {
        case .missing:
            LabeledContent {
                Button("Download…") { if agreed { model.startDownload() } else { showingLicense = true } }
            } label: {
                Text(verbatim: "PLaMo 3 Translate 0.8B")
                Text("About 430 MB")
            }
        case .downloading(let p):
            LabeledContent {
                Button("Cancel") { model.cancelDownload() }
            } label: {
                Text("Downloading…")
                ProgressView(value: p)
            }
        case .ready:
            LabeledContent {
                HStack {
                    Button("License") { showingLicense = true }
                    Button("Delete…") { confirmingDelete = true }
                }
            } label: {
                Text(verbatim: "PLaMo 3 Translate 0.8B")
                Text("Downloaded")
            }
        case .failed(let message):
            LabeledContent {
                Button("Try Again") { model.startDownload() }
            } label: {
                Text("The download failed.")
                Text(verbatim: message)
            }
        }
    }
}

/// 落とす前に PLaMo Community License に同意してもらう (第 4 条第 1 項第 1 号。ソース公開なので第 2 項には当たらない)。
private struct LicenseSheet: View {
    /// 落としたあとは読むだけ (同意のボタンを出さない)。
    let downloaded: Bool
    let accept: () -> Void
    let cancel: () -> Void

    private var japanese: Bool { Locale.current.language.languageCode?.identifier == "ja" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PLaMo Community License").font(.title2.bold())
            Text("The translation model is provided under the PLaMo Community License. To download and use it, you agree to all of its terms, including the commercial use limits and the prohibited uses.")
                .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                Text(verbatim: TranslationModelFiles.license(japanese: japanese))
                    .font(.callout)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Color(nsColor: .textBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 6))
            HStack {
                Spacer()
                if downloaded {
                    Button("Close", action: cancel).keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel", role: .cancel, action: cancel)
                    Button("Agree and Download", action: accept).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(width: 620, height: 520)
    }
}
