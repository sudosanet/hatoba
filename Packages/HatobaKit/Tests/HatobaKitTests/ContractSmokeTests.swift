import Foundation
import Testing
@testable import HatobaKit

@Suite struct VirtualPathTests {
    @Test func normalizes() {
        #expect(VirtualPath("a\\b/./c")?.string == "/a/b/c")
        #expect(VirtualPath("/a/../b")?.string == "/b")
        #expect(VirtualPath("../x") == nil)
        #expect(VirtualPath("/www/img/a.PNG")?.pathExtension == "png")
    }
}

@Suite struct JSONValueTests {
    @Test func boolAndNumberStayDistinct() throws {
        let v = try #require(JSONValue.parse(Data(#"{"a":true,"b":1,"c":"816","d":0.1,"e":null,"f":[1]}"#.utf8)))
        #expect(v["a"] == .bool(true))
        #expect(v["a"]?.int == nil)
        #expect(v["b"]?.int == 1)
        #expect(v["b"]?.bool == nil)
        #expect(v["c"]?.int == 816)
        #expect(v["e"] == .null)
        #expect(v["f"]?.array == [.number(1)])
        #expect(String(decoding: try JSONEncoder().encode(v["d"]), as: UTF8.self) == "0.1")
        #expect(JSONValue.parse(Data("{".utf8)) == nil)
    }
}

@Suite struct WritePolicyTests {
    @Test func mvSaveSubtreeAndTyranoSav() {
        let dir = URL(filePath: "/tmp/g")
        let p = WritePolicy(rules: [
            .init(virtualPrefix: VirtualPath("/www/save")!, scope: .subtree, realDirectory: dir.appending(path: "www/save")),
            .init(virtualPrefix: .root, scope: .directChildren(extensions: ["sav"]), realDirectory: dir),
        ])
        #expect(p.resolve(VirtualPath("/www/save/file1.rpgsave")!)?.url.path(percentEncoded: false) == "/tmp/g/www/save/file1.rpgsave")
        #expect(p.rule(for: VirtualPath("/game_tyrano_data.sav")!) != nil)
        #expect(p.rule(for: VirtualPath("/www/js/main.js")!) == nil)
        #expect(p.rule(for: VirtualPath("/sub/x.sav")!) == nil)
    }
}
