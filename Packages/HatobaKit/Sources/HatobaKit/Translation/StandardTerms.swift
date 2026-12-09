import Foundation

/// ツクールの標準の用語 (MZ の初期値)。0.8B のモデルが誤訳するので、文がまるごと一致したら (大小無視) これを返す。
/// ponytail: 英語と日本語のあいだだけ。ほかの言語は MZ の各言語版の初期値を足す。
enum StandardTerms {
    static let pairs: [(en: String, ja: String)] = [
        ("Level", "レベル"), ("EXP", "経験値"),
        ("Fight", "戦う"), ("Escape", "逃げる"), ("Attack", "攻撃"), ("Guard", "防御"), ("Item", "アイテム"), ("Items", "アイテム"),
        ("Skill", "スキル"), ("Skills", "スキル"), ("Equip", "装備"), ("Status", "ステータス"), ("Formation", "並び替え"),
        ("Save", "セーブ"), ("Load", "ロード"), ("Game End", "ゲーム終了"), ("Options", "オプション"), ("Weapon", "武器"), ("Armor", "防具"),
        ("Key Item", "大事なもの"), ("Optimize", "最強装備"), ("Clear", "全て外す"), ("New Game", "ニューゲーム"),
        ("Continue", "コンティニュー"), ("To Title", "タイトルへ"), ("Cancel", "やめる"), ("Buy", "購入する"), ("Sell", "売却する"),
        ("Max HP", "最大HP"), ("Max MP", "最大MP"), ("Defense", "防御力"), ("M.Attack", "魔法力"), ("M.Defense", "魔法防御"),
        ("Agility", "敏捷性"), ("Luck", "運"), ("Hit", "命中率"), ("Evasion", "回避率"),
        ("Always Dash", "常時ダッシュ"), ("Command Remember", "コマンド記憶"), ("Touch UI", "タッチUI"),
        ("BGM Volume", "BGM 音量"), ("BGS Volume", "BGS 音量"), ("ME Volume", "ME 音量"), ("SE Volume", "SE 音量"),
        ("Possession", "持っている数"), ("Exit", "終了"),
        // タイトルのボタンによくある書き方 (日本語 → 英語だけに効く。英語 → 日本語は上のものが先)
        ("New Game", "はじめから"), ("Continue", "つづきから"),
    ]
    private static let toJapanese = Dictionary(pairs.map { ($0.en.lowercased(), $0.ja) }, uniquingKeysWith: { a, _ in a })
    private static let toEnglish = Dictionary(pairs.map { ($0.ja, $0.en) }, uniquingKeysWith: { a, _ in a })

    static func lookup(_ text: String, target: String) -> String? {
        // 前後の記号は外して引き、訳に付け直す (画像の文字はボタンのアイコンを「↑」などと読むことがある)
        let word = CharacterSet.letters.union(.decimalDigits)
        guard let first = text.unicodeScalars.firstIndex(where: word.contains),
              let last = text.unicodeScalars.lastIndex(where: word.contains) else { return nil }
        let t = String(text.unicodeScalars[first...last])
        let term: String? = switch target {
        case "ja": toJapanese[t.lowercased()]
        case "en": toEnglish[t]
        default: nil
        }
        return term.map { String(text.unicodeScalars[..<first]) + $0 + String(text.unicodeScalars[text.unicodeScalars.index(after: last)...]) }
    }
}
