import SwiftUI
import UniformTypeIdentifiers

struct WelcomeView: View {
    @Bindable var model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var dropTargeted = false
    /// `www` を選ばれて、親を選び直してもらうときの親のフォルダ。
    @State private var parentOfWWW: URL?

    var body: some View {
        VStack(spacing: 16) {
            Text(verbatim: "Hatoba").font(.largeTitle.bold())
            Text("Drop a game folder here, or choose one.")
                .foregroundStyle(.secondary)
            Button("Open Game Folder…") { model.choosingFolder = true }
                .controlSize(.large)
        }
        .padding(24)
        .frame(minWidth: 420, minHeight: 240)
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.tint, lineWidth: dropTargeted ? 3 : 0).padding(4))
        .dropDestination(for: URL.self) { urls, _ in
            urls.forEach(open)
            return !urls.isEmpty
        } isTargeted: { dropTargeted = $0 }
        .fileImporter(isPresented: $model.choosingFolder, allowedContentTypes: [.folder]) { result in
            parentOfWWW = nil
            if case .success(let url) = result { open(url) }
        }
        .fileDialogMessage(parentOfWWW == nil ? Text("Choose a game folder") : Text("Choose the folder that contains “www” and package.json."))
        .fileDialogDefaultDirectory(parentOfWWW)
        .fileDialogCustomizationID("gameFolder")   // 前に開いた場所を覚える
        .onOpenURL(perform: open)
        #if DEBUG
        .task { DebugAutomation.start(model: model) }
        #endif
    }

    private func open(_ url: URL) {
        if needsParent(url) {
            parentOfWWW = url.deletingLastPathComponent()
            model.choosingFolder = true
            return
        }
        model.open(url, with: openWindow)
    }

    /// `www` だけではサンドボックスで親の package.json を読めないので、親に package.json があれば親を選び直してもらう。
    private func needsParent(_ url: URL) -> Bool {
        guard url.lastPathComponent.lowercased() == "www" else { return false }
        let manifest = url.deletingLastPathComponent().appending(path: "package.json")
        return FileManager.default.fileExists(atPath: manifest.path) && (try? FileHandle(forReadingFrom: manifest)) == nil
    }
}
