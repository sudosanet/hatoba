import CryptoKit
import Foundation

/// `/__native/<op>` の処理 (`docs/contracts/bridge.md` §4)。スレッドセーフ。
package struct NativeBridge: Sendable {
    package init() {}

    package func handle(op: String, query: [String: String], body: Data) -> ServedResponse {
        guard op == "hash" else { return .error("ENOSYS") }
        guard let digest = Self.hash(query["alg"]?.lowercased() ?? "", body) else { return .error("EINVAL") }
        return .ok(digest, type: "application/octet-stream")
    }

    static func hash(_ alg: String, _ data: Data) -> Data? {
        switch alg {
        case "sha256": Data(SHA256.hash(data: data))
        case "sha1": Data(Insecure.SHA1.hash(data: data))
        case "md5": Data(Insecure.MD5.hash(data: data))
        case "sha384": Data(SHA384.hash(data: data))
        case "sha512": Data(SHA512.hash(data: data))
        default: nil
        }
    }
}
