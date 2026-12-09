import OSLog
import SwiftUI

/// 同梱のテキスト。開いた時点で読む (ゲームを閉じるとフォルダを読めなくなる)。
struct TextDocument: Codable, Hashable {
    var name: String
    var text: String

    init?(_ url: URL) {
        guard let data = try? Data(contentsOf: url) else { return nil }
        name = url.lastPathComponent
        text = Self.decode(data)
    }

    /// BOM、UTF-8、Shift-JIS (CP932) の順に試す。
    static func decode(_ data: Data) -> String {
        if data.starts(with: [0xEF, 0xBB, 0xBF]) { return String(decoding: data.dropFirst(3), as: UTF8.self) }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) ?? "" }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .shiftJIS) ?? String(decoding: data, as: UTF8.self)
    }
}

struct TextViewer: View {
    let doc: TextDocument

    var body: some View {
        ScrollView {
            Text(verbatim: doc.text)
                .font(.body.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .frame(minWidth: 480, idealWidth: 640, minHeight: 360, idealHeight: 600)
        .navigationTitle(doc.name)
    }
}

/// このプロセスの Hatoba のログ (開発者モード)。
struct LogViewer: View {
    @State private var lines: [String] = []

    var body: some View {
        ScrollView {
            Text(verbatim: lines.joined(separator: "\n"))
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .defaultScrollAnchor(.bottom)
        .frame(minWidth: 640, minHeight: 400)
        .toolbar {
            Button("Reload", systemImage: "arrow.clockwise") { Task { lines = await Self.read() } }
        }
        .task { lines = await Self.read() }
    }

    @concurrent
    nonisolated static func read() async -> [String] {
        guard let store = try? OSLogStore(scope: .currentProcessIdentifier),
              let entries = try? store.getEntries(matching: NSPredicate(format: "subsystem == %@", "net.sudosan.hatoba"))
        else { return ["(can't read the log)"] }
        let time = Date.FormatStyle().hour().minute().second()
        return entries.compactMap { $0 as? OSLogEntryLog }.suffix(5000)
            .map { "\($0.date.formatted(time)) [\($0.category)] \($0.composedMessage)" }
    }
}
