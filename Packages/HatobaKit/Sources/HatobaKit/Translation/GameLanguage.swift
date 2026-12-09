import Foundation
import NaturalLanguage

/// 起動時に 1 回、エンジンが必ず持つ 1 ファイル (MV/MZ: `data/System.json`、Tyrano: `data/scenario/first.ks`) からゲームの言語を決める。
public enum GameLanguage {
    /// NaturalLanguage の言語コードの小文字 (`ja`・`zh-hans` など。PLaMo と同じ書き方)。分からなければ nil。
    public static func detect(_ plan: LaunchPlan) -> String? {
        detect(fs: plan.fs, entry: plan.profile.entry)
    }

    static func detect(fs: any GameFileSystem, entry: VirtualPath) -> String? {
        let base = VirtualPath(components: Array(entry.components.dropLast()))
        var sample: [String] = []
        if let system = EngineFiles.json(fs, EngineFiles.join(base, "data", "System.json")) {
            func collect(_ v: JSONValue?) {
                if let s = v?.string { sample.append(s) }
                v?.array?.forEach(collect)
                v?.object?.values.forEach(collect)
            }
            collect(system["gameTitle"])
            collect(system["terms"])   // 漢字だけの用語は中国語と見えるのでメッセージも入れる
        } else if let ks = EngineFiles.text(fs, EngineFiles.join(base, "data", "scenario", "first.ks"), range: 0..<65_536) {
            for line in ks.split(whereSeparator: \.isNewline) {
                let t = line.replacing(/\[[^\]]*\]/, with: "").trimmingCharacters(in: .whitespaces)
                if let c = t.first, !";@*#".contains(c) { sample.append(t) }
            }
        }
        return language(of: sample.joined(separator: "\n"))
    }

    static func language(of text: String) -> String? {
        guard text.count >= 8 else { return nil }
        let r = NLLanguageRecognizer()
        r.processString(text)
        guard let (lang, p) = r.languageHypotheses(withMaximum: 1).first, p >= 0.5 else { return nil }
        return lang.rawValue.lowercased()
    }
}
