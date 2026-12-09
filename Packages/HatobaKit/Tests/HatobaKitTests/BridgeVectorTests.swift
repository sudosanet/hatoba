import Foundation
import Testing
@testable import HatobaKit

enum Vectors {
    static func load(_ name: String) throws -> JSONValue {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Vectors"))
        return try #require(JSONValue.parse(try Data(contentsOf: url)))
    }

    struct FS: Decodable {
        struct Writable: Decodable { var prefix: String; var scope: String }
        struct Expect: Decodable {
            var status: Int
            var error: String?
            var body: String?
            var json: JSONValue?
            var jsonHasKeys: [String]?
        }
        struct Step: Decodable { var op: String; var p: String; var to: String?; var body: String?; var expect: Expect }
        struct Case: Decodable {
            var name: String
            var op: String
            var p: String
            var to: String?
            var body: String?
            var expect: Expect
            var then: Step?
        }
        var files: [String: String]
        var disk: [String: String]
        var writable: [Writable]
        var cases: [Case]

        static func load() throws -> FS {
            let url = try #require(Bundle.module.url(forResource: "fs", withExtension: "json", subdirectory: "Vectors"))
            return try JSONDecoder().decode(FS.self, from: Data(contentsOf: url))
        }
    }
}

@Suite struct BridgeVectorTests {
    @Test func messages() throws {
        let cases = try #require(try Vectors.load("messages")["cases"]?.array)
        #expect(cases.count > 10)
        for c in cases {
            let body = try #require(c["body"])
            let json = String(decoding: try JSONEncoder().encode(body), as: UTF8.self)
            let got = BridgeMessage(json: json).map(\.vector)
            #expect(got == (c["expect"] == .null ? nil : c["expect"]), "\(json)")
        }
    }
}

extension BridgeMessage {
    var vector: JSONValue {
        let o: [String: JSONValue] = switch self {
        case .console(let l, let t): ["type": .string("console"), "level": .string(l), "text": .string(t)]
        case .resolution(let w, let h): ["type": .string("resolution"), "width": .number(Double(w)), "height": .number(Double(h))]
        case .windowClose: ["type": .string("window.close")]
        case .windowResize(let w, let h): ["type": .string("window.resize"), "width": .number(Double(w)), "height": .number(Double(h))]
        case .unknown(let t): ["type": .string("unknown"), "name": .string(t)]
        }
        return .object(o)
    }
}
