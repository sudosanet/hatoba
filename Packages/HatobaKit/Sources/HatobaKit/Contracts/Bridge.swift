import Foundation

// JS↔ネイティブの通信。仕様は `docs/contracts/bridge.md`。

/// `/__fs/<op>` の op 名 (URL のパス要素)。
package enum FSWireOp: String, Sendable {
    case exists, stat, read, readdir, write, mkdir, unlink, rename

    package var isMutating: Bool {
        switch self {
        case .write, .mkdir, .unlink, .rename: true
        default: false
        }
    }
}

/// エラー応答のヘッダー名。値は Node の errno 名 (`GameFSError.code`)。
let bridgeErrorHeader = "X-Hatoba-Error"

/// JS → ネイティブの非同期メッセージ。
public enum BridgeMessage: Sendable, Equatable {
    case console(level: String, text: String)
    case resolution(width: Int, height: Int)
    case windowClose
    case windowResize(width: Int, height: Int)
    case unknown(type: String)

    package init?(json: String) {
        struct Wire: Decodable {
            var type: String
            var level, text: String?
            var width, height: Double?
        }
        guard let d = try? JSONDecoder().decode(Wire.self, from: Data(json.utf8)) else { return nil }
        // 1〜16384、小数は切り捨て
        func size() -> (Int, Int)? {
            guard let w = d.width, let h = d.height, (1..<16385).contains(w), (1..<16385).contains(h) else { return nil }
            return (Int(w), Int(h))
        }
        let type = d.type
        switch type {
        case "console":
            self = .console(level: d.level ?? "log", text: d.text ?? "")
        case "resolution":
            guard let (w, h) = size() else { return nil }
            self = .resolution(width: w, height: h)
        case "window.close":
            self = .windowClose
        case "window.resize":
            guard let (w, h) = size() else { return nil }
            self = .windowResize(width: w, height: h)
        default:
            self = .unknown(type: type)
        }
    }
}
