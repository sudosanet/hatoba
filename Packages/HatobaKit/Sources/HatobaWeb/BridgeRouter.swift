import Foundation
import HatobaKit

/// `hatoba://` の要求を配信・`/__fs`・`/__native` に振り分ける。スレッドセーフ。
nonisolated struct BridgeRouter: Sendable {
    let gameID: String
    let files: GameFileServer
    let fs: FSBridge
    let native: NativeBridge
    /// `/__translate` (bridge.md §8)。nil なら翻訳しない。
    let translation: GameTranslation?
    /// `/__upscale` (bridge.md §9)。nil なら拡大しない。
    let upscale: GameUpscale?

    init(gameID: String, fs: any GameFileSystem, writePolicy: WritePolicy, backup: any SaveBackup,
         translation: GameTranslation? = nil, upscale: GameUpscale? = nil) {
        self.gameID = gameID
        self.translation = translation
        self.upscale = upscale
        self.fs = FSBridge(fs: fs, policy: writePolicy, backup: backup, gameID: gameID)
        self.files = GameFileServer(fs: self.fs.overlay)
        self.native = NativeBridge()
    }

    func respond(url: URL, method: String, range: String?, body: Data) -> ServedResponse {
        guard url.host == gameID else { return ServedResponse(status: 404) }
        let path = Self.percentDecoded(url.path(percentEncoded: true))
        let isPost = method.uppercased() == "POST"
        var query: [String: String] = [:]
        for i in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] where query[i.name] == nil {
            query[i.name] = i.value ?? ""
        }
        if path.hasPrefix("/__fs/") {
            let op = String(path.dropFirst("/__fs/".count))
            if FSWireOp(rawValue: op)?.isMutating == true, !isPost { return .error("EACCES") }
            return fs.handle(op: op, query: query, body: body)
        }
        if path.hasPrefix("/__native/") {
            let op = String(path.dropFirst("/__native/".count))
            if op == "hash", !isPost { return .error("EACCES") }
            return native.handle(op: op, query: query, body: body)
        }
        return files.serve(path: path, rangeHeader: range)
    }

    /// 正しい `%XX` だけをデコードする (Chrome の file:// と同じ。`Player%(6).png` のような名前がある)。
    static func percentDecoded(_ s: String) -> String {
        let b = Array(s.utf8)
        var out: [UInt8] = []
        var i = 0
        while i < b.count {
            if b[i] == UInt8(ascii: "%"), i + 2 < b.count, let h = hex(b[i + 1]), let l = hex(b[i + 2]) {
                out.append(h << 4 | l)
                i += 3
            } else {
                out.append(b[i])
                i += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func hex(_ c: UInt8) -> UInt8? {
        switch c {
        case UInt8(ascii: "0")...UInt8(ascii: "9"): c - UInt8(ascii: "0")
        case UInt8(ascii: "a")...UInt8(ascii: "f"): c - UInt8(ascii: "a") + 10
        case UInt8(ascii: "A")...UInt8(ascii: "F"): c - UInt8(ascii: "A") + 10
        default: nil
        }
    }
}

/// ゲームに渡す翻訳器と訳す先の言語 (Swift が決める。ページからは変えられない)。
nonisolated public struct GameTranslation: Sendable {
    public let translator: any GameTranslating
    public let target: String
    /// ピクチャの画像の中の文字も訳す (試験的)。
    public let images: Bool
    public init(translator: any GameTranslating, target: String, images: Bool = false) {
        (self.translator, self.target, self.images) = (translator, target, images)
    }
}

/// ページから送れる大きさの上限。
nonisolated enum BridgeLimits {
    static let maxText = 4000
    static let maxContext = 400
    static let maxBatch = 2000
    static let maxImage = 16 << 20
}
