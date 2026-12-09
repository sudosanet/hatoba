import Foundation
import PlamoTranslate

/// 翻訳モデル (PLaMo 3 Translate 0.8B を Core AI に変換したもの) の置き場所・ダウンロード・ライセンス。
public enum TranslationModelFiles {
    /// `<Application Support>/Models/PLaMo-3-Translate-0.8B-CoreAI-int4`
    public static func directory(in appSupport: URL) -> URL {
        appSupport.appending(path: "Models").appending(path: "PLaMo-3-Translate-0.8B-CoreAI-int4")
    }

    /// 落とし終えた印。途中で止まったフォルダを使わないために置く。
    static func marker(_ dir: URL) -> URL { dir.appending(path: ".complete") }

    public static func isReady(_ dir: URL) -> Bool {
        FileManager.default.fileExists(atPath: marker(dir).path)
    }

    /// 落としたファイルは残すので、止まっても続きから落とせる。
    public static func download(to dir: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try await PlamoTranslator.download(to: dir, progress: progress)
        try Data(PlamoTranslator.modelRelease.absoluteString.utf8).write(to: marker(dir))
    }

    public static func delete(_ dir: URL) throws {
        if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
    }

    /// 訳せる言語のコード。
    public static var languages: [String] { PlamoTranslator.supportedLanguages.keys.sorted() }

    /// BCP 47 の言語 (`ko-KR`・`zh-Hant-TW` など) を訳せる言語のコードにする。訳せなければ英語。
    public static func language(for identifier: String) -> String {
        let l = Locale.Language(identifier: identifier)
        guard var code = l.languageCode?.identifier else { return "en" }
        if code == "zh" {
            let traditional = l.script?.identifier == "Hant" || (l.script == nil && ["TW", "HK", "MO"].contains(l.region?.identifier ?? ""))
            code = traditional ? "zh-hant" : "zh-hans"
        }
        return languages.contains(code) ? code : "en"
    }

    /// PLaMo Community License の全文 (日本語か英語)。
    public static func license(japanese: Bool) -> String {
        let name = japanese ? "PLaMo-Community-License-ja" : "PLaMo-Community-License-en"
        return Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "License")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
    }
}
