import Foundation
import Testing
@testable import HatobaKit
import HatobaTestSupport

/// 全 `GameFileSystem` 実装の契約テスト。キーは "/" 始まりで、途中のディレクトリは暗黙に存在する。
enum GameFileSystemContract {
    static let binary = Data((0..<256).map { UInt8($0) } + Array(repeating: 0x41, count: 4096))

    static let fixture: [String: Data] = [
        "/package.json": Data(#"{"main":"www/index.html"}"#.utf8),
        "/www/index.html": Data("<html></html>".utf8),
        "/www/data/System.json": Data("{}".utf8),
        "/www/img/pictures/が.png": binary,
        "/www/img/pictures/Title.PNG": Data("t".utf8),
        "/www/audio/bgm/empty.ogg": Data(),
    ]

    static func check(sourceLocation: SourceLocation = #_sourceLocation,
                      _ make: ([String: Data]) throws -> any GameFileSystem) async throws {
        let fs = try make(fixture)
        @Sendable func p(_ s: String) -> VirtualPath { VirtualPath(s)! }

        #expect(fs.stat(.root)?.kind == .directory, sourceLocation: sourceLocation)
        #expect(fs.stat(p("/www"))?.kind == .directory, "暗黙のディレクトリ", sourceLocation: sourceLocation)
        #expect(fs.stat(p("/www/index.html")) == FileStat(kind: .file, size: 13, modified: fs.stat(p("/www/index.html"))?.modified),
                sourceLocation: sourceLocation)
        #expect(fs.stat(p("/www/audio/bgm/empty.ogg"))?.size == 0, sourceLocation: sourceLocation)
        #expect(fs.stat(p("/nope")) == nil, sourceLocation: sourceLocation)

        #expect(try fs.list(.root) == ["package.json", "www"], sourceLocation: sourceLocation)
        #expect(try fs.list(p("/www")) == ["audio", "data", "img", "index.html"], "名前順", sourceLocation: sourceLocation)
        #expect(throws: GameFSError.notFound(p("/nope")), sourceLocation: sourceLocation) { try fs.list(p("/nope")) }
        #expect(throws: GameFSError.notADirectory(p("/package.json")), sourceLocation: sourceLocation) { try fs.list(p("/package.json")) }

        #expect(try fs.contents(at: p("/www/img/pictures/が.png")) == binary, sourceLocation: sourceLocation)
        #expect(try fs.read(p("/www/img/pictures/が.png"), range: 10..<20) == binary.subdata(in: 10..<20), sourceLocation: sourceLocation)
        #expect(try fs.read(p("/www/img/pictures/が.png"), range: 4300..<9000) == binary.subdata(in: 4300..<binary.count),
                "末尾超過は切り詰め", sourceLocation: sourceLocation)
        #expect(try fs.read(p("/www/img/pictures/が.png"), range: 9000..<9100).isEmpty, sourceLocation: sourceLocation)
        #expect(try fs.contents(at: p("/www/audio/bgm/empty.ogg")).isEmpty, sourceLocation: sourceLocation)
        #expect(throws: GameFSError.notFound(p("/nope.txt")), sourceLocation: sourceLocation) { try fs.contents(at: p("/nope.txt")) }
        #expect(throws: GameFSError.isADirectory(p("/www")), sourceLocation: sourceLocation) { try fs.contents(at: p("/www")) }

        // 名前の照合 (大文字小文字・NFD)
        #expect(fs.exists("/WWW/Data/system.json"), sourceLocation: sourceLocation)
        #expect(try fs.contents(at: p("/www/img/pictures/title.png")) == fs.contents(at: p("/www/img/pictures/Title.PNG")),
                sourceLocation: sourceLocation)
        let nfd = "/www/img/pictures/" + "が".decomposedStringWithCanonicalMapping + ".png"
        #expect(try fs.contents(at: p(nfd)) == binary, sourceLocation: sourceLocation)
        #expect(!fs.exists("/nope"), sourceLocation: sourceLocation)

        // ルート外
        #expect(throws: GameFSError.outOfRoot("/../package.json"), sourceLocation: sourceLocation) { try fs.contents(at: "/../package.json") }

        // 並行読み取り
        let ok = await withTaskGroup(of: Bool.self) { group in
            for i in 0..<64 {
                group.addTask {
                    let lo = UInt64(i * 50)
                    return (try? fs.read(p("/www/img/pictures/が.png"), range: lo..<(lo + 50))) == binary.slice(lo..<(lo + 50))
                }
            }
            return await group.reduce(0) { $0 + ($1 ? 1 : 0) }
        }
        #expect(ok == 64, "スレッドセーフ", sourceLocation: sourceLocation)
    }
}

extension URL {
    var exists: Bool { (try? checkResourceIsReachable()) == true }
    func childNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: self, includingPropertiesForKeys: nil).map(\.lastPathComponent)
    }
}

@Suite struct GameFileSystemContractTests {
    @Test func inMemory() async throws {
        try await GameFileSystemContract.check { InMemoryFileSystem($0) }
    }

    @Test func subtree() async throws {
        try await GameFileSystemContract.check { files in
            let nested = Dictionary(uniqueKeysWithValues: files.map { ("/Game" + $0.key, $0.value) })
            return SubtreeFileSystem(base: InMemoryFileSystem(nested), root: VirtualPath("/Game")!)
        }
    }

    @Test func overlayWithoutDiskEntries() async throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: tmp) }
        try await GameFileSystemContract.check {
            OverlayFileSystem(base: InMemoryFileSystem($0), policy: WritePolicy(rules: [
                .init(virtualPrefix: VirtualPath("/www/save")!, scope: .subtree, realDirectory: tmp),
            ]))
        }
    }
}

@Suite struct OverlayFileSystemTests {
    @Test func mergesDiskSaveAndFiltersDirectChildren() throws {
        let fm = FileManager.default
        let host = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: host) }
        try fm.createDirectory(at: host.appending(path: "www/save"), withIntermediateDirectories: true)
        try Data("save1".utf8).write(to: host.appending(path: "www/save/file1.rpgsave"))
        try Data("tyrano".utf8).write(to: host.appending(path: "game_tyrano_data.sav"))
        try Data("MZ".utf8).write(to: host.appending(path: "Game.exe"))

        let base = InMemoryFileSystem(text: ["/www/index.html": "x", "/www/save/config.rpgsave": "packed"])
        let fs = OverlayFileSystem(base: base, policy: WritePolicy(rules: [
            .init(virtualPrefix: VirtualPath("/www/save")!, scope: .subtree, realDirectory: host.appending(path: "www/save")),
            .init(virtualPrefix: .root, scope: .directChildren(extensions: ["sav"]), realDirectory: host),
        ]))
        #expect(try fs.list(VirtualPath("/www/save")!) == ["config.rpgsave", "file1.rpgsave"])
        #expect(try String(decoding: fs.contents(at: "/www/save/file1.rpgsave"), as: UTF8.self) == "save1")
        #expect(try fs.read(VirtualPath("/www/save/file1.rpgsave")!, range: 1..<3) == Data("av".utf8))
        // ルートには *.sav だけが足され、Game.exe は見えない
        #expect(try fs.list(.root) == ["game_tyrano_data.sav", "www"])
        #expect(!fs.exists("/Game.exe"))
        #expect(fs.stat(VirtualPath("/game_tyrano_data.sav")!)?.size == 6)
    }

    /// 行き先がセーブ先の中でも見せない。
    @Test func symlinkedSaveIsHidden() throws {
        let fm = FileManager.default
        let save = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: save) }
        try fm.createDirectory(at: save, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 1000).write(to: save.appending(path: "real.rpgsave"))
        try fm.createSymbolicLink(at: save.appending(path: "file1.rpgsave"), withDestinationURL: URL(string: "real.rpgsave")!)
        let fs = OverlayFileSystem(base: InMemoryFileSystem(text: ["/index.html": "x"]), policy: WritePolicy(rules: [
            .init(virtualPrefix: VirtualPath("/save")!, scope: .subtree, realDirectory: save),
        ]))
        let p = VirtualPath("/save/file1.rpgsave")!
        #expect(fs.stat(p) == nil)
        #expect(throws: GameFSError.self) { try fs.read(p, range: nil) }
        #expect(try fs.list(VirtualPath("/save")!) == ["real.rpgsave"])
    }

    @Test func saveDirOnlyOnDisk() throws {
        let fm = FileManager.default
        let save = fm.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? fm.removeItem(at: save) }
        let fs = OverlayFileSystem(base: InMemoryFileSystem(text: ["/index.html": "x"]), policy: WritePolicy(rules: [
            .init(virtualPrefix: VirtualPath("/save")!, scope: .subtree, realDirectory: save),
        ]))
        #expect(!fs.exists("/save"))
        #expect(try fs.list(.root) == ["index.html"])
        try fm.createDirectory(at: save, withIntermediateDirectories: true)
        #expect(fs.isDirectory(VirtualPath("/save")!))
        #expect(try fs.list(VirtualPath("/save")!) == [])
        #expect(try fs.list(.root) == ["index.html", "save"], "親の一覧にも実ディスクだけの save が出る")
    }
}
