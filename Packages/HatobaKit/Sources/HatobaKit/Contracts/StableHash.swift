import CryptoKit
import Foundation

enum StableHash {
    static func hex(_ s: String) -> String { hex(SHA256.hash(data: Data(s.utf8))) }

    /// 小文字の 16 進。
    static func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
}
