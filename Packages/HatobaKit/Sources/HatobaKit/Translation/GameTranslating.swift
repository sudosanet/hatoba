import Foundation

/// ゲームの文章を訳す (`hatoba://<gameID>/__translate`、bridge.md §8)。
public protocol GameTranslating: Sendable {
    /// 途中経過 (それまでの全文) を順に返し、最後が訳。反復をやめると、まだ始まっていなければ取りやめる。
    func translate(_ request: TranslationRequest) -> AsyncThrowingStream<String, any Error>
    /// 画像の文字を読んで段落ごとに訳す (`text` が訳文)。訳せなかった段落は返さない。
    func translateImage(png: Data, gameID: String, target: String) async -> [ImageText.Block]
    /// ゲームを閉じたとき。そのゲームのためにメモリに持っているものを捨てる。
    func close(gameID: String) async
}

extension GameTranslating {
    public func translateImage(png: Data, gameID: String, target: String) async -> [ImageText.Block] {
        await ImageText.translate(png: png, gameID: gameID, target: target, with: self)
    }

    public func close(gameID: String) async {}
}

public struct TranslationRequest: Sendable, Hashable {
    /// 表示中の文 > 先読み > データベースの順に訳す。会話の履歴に入れるのは `message` だけ。
    public enum Kind: String, Sendable, Codable, Comparable {
        case message, label, prefetch, data

        var priority: Int {
            switch self {
            case .message, .label: 2
            case .prefetch: 1
            case .data: 0
            }
        }

        public static func < (a: Self, b: Self) -> Bool { a.priority < b.priority }
    }

    public var gameID: String
    public var text: String
    /// 話し手など。
    public var context: String?
    /// 訳す先の言語コード。
    public var target: String
    public var kind: Kind

    public init(gameID: String, text: String, context: String? = nil, target: String, kind: Kind) {
        (self.gameID, self.text, self.context, self.target, self.kind) = (gameID, text, context, target, kind)
    }
}
