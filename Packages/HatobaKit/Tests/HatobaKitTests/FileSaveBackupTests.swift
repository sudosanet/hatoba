import Foundation
import Testing
@testable import HatobaKit

@Suite struct FileSaveBackupTests {
    let path = VirtualPath("/www/save/file1.rpgsave")!

    @Test func keepsTwentyGenerationsPerFile() throws {
        let tmp = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let b = FileSaveBackup(appSupportDirectory: tmp.appending(path: "support"))
        let save = tmp.appending(path: "file1.rpgsave")
        let other = tmp.appending(path: "a_file1.rpgsave")
        try Data("other".utf8).write(to: other)
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        try b.backup(other, gameID: "g", virtualPath: VirtualPath("/www/save/a_file1.rpgsave")!, at: t0)
        for i in 0..<25 {
            try Data("v\(i)".utf8).write(to: save)
            try b.backup(save, gameID: "g", virtualPath: path, at: t0.addingTimeInterval(Double(i)))
        }
        let dir = b.folder(gameID: "g").appending(path: "www/save")
        let entries = try dir.childNames()
        let gens = FileSaveBackup.generations(of: "file1.rpgsave", in: entries)
        #expect(gens.count == 20)
        #expect(try String(contentsOf: dir.appending(path: gens.first!), encoding: .utf8) == "v5", "古い 5 世代を消す")
        #expect(try String(contentsOf: dir.appending(path: gens.last!), encoding: .utf8) == "v24")
        #expect(FileSaveBackup.generations(of: "a_file1.rpgsave", in: entries).count == 1, "別ファイルの世代は数えない")
        #expect(try String(contentsOf: save, encoding: .utf8) == "v24", "元のファイルはそのまま (コピーで退避)")
    }

    @Test func sameInstantDoesNotOverwrite() throws {
        let tmp = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let b = FileSaveBackup(appSupportDirectory: tmp)
        let save = tmp.appending(path: "s")
        let t = Date(timeIntervalSince1970: 1_800_000_000.5)
        for v in ["a", "b"] {
            try Data(v.utf8).write(to: save)
            try b.backup(save, gameID: "g", virtualPath: path, at: t)
        }
        let dir = b.folder(gameID: "g").appending(path: "www/save")
        let gens = FileSaveBackup.generations(of: "file1.rpgsave", in: try dir.childNames())
        #expect(gens.count == 2)
        #expect(gens.map { try? String(contentsOf: dir.appending(path: $0), encoding: .utf8) } == ["a", "b"])
    }

    /// 同じミリ秒の連番はゼロ詰めで、10 個を超えても並びが崩れない。
    @Test func manyAtSameInstantKeepOrder() throws {
        let tmp = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let b = FileSaveBackup(appSupportDirectory: tmp, generations: 5)
        let save = tmp.appending(path: "s")
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        for i in 0..<12 {
            try Data("v\(i)".utf8).write(to: save)
            try b.backup(save, gameID: "g", virtualPath: path, at: t)
        }
        let dir = b.folder(gameID: "g").appending(path: "www/save")
        let gens = FileSaveBackup.generations(of: "file1.rpgsave", in: try dir.childNames())
        #expect(gens.map { try? String(contentsOf: dir.appending(path: $0), encoding: .utf8) } == ["v7", "v8", "v9", "v10", "v11"])
        #expect(gens.last?.hasPrefix("20270115-080000-000-011_") == true)
    }

    @Test func generationsAtLeastOne() throws {
        let tmp = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let b = FileSaveBackup(appSupportDirectory: tmp, generations: 0)
        #expect(b.generations == 1)
        let save = tmp.appending(path: "s")
        try Data("x".utf8).write(to: save)
        try b.backup(save, gameID: "g", virtualPath: path)
        try b.backup(save, gameID: "g", virtualPath: path)
        let dir = b.folder(gameID: "g").appending(path: "www/save")
        #expect(try dir.childNames().count == 1, "直前の退避は残る")
    }

    @Test(arguments: ["", "ABC", "../x", "a/b", "g-1", ".."])
    func badGameIDThrows(_ id: String) throws {
        let tmp = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let save = tmp.appending(path: "s")
        try Data("x".utf8).write(to: save)
        let b = FileSaveBackup(appSupportDirectory: tmp.appending(path: "support"))
        #expect(throws: GameFSError.self) { try b.backup(save, gameID: id, virtualPath: path) }
        #expect(!b.directory.exists)
    }

    @Test(arguments: [["..", "x"], ["www", ".", "x"], ["", "x"], ["a/b", "x"], ["www", ".."]])
    func badVirtualPathThrows(_ components: [String]) throws {
        let tmp = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let save = tmp.appending(path: "s")
        try Data("x".utf8).write(to: save)
        let b = FileSaveBackup(appSupportDirectory: tmp.appending(path: "support"))
        #expect(throws: GameFSError.self) { try b.backup(save, gameID: "g", virtualPath: VirtualPath(components: components)) }
        #expect(!b.directory.exists)
    }

    @Test func missingFileOrDirectoryIsNoop() throws {
        let tmp = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: tmp) }
        let b = FileSaveBackup(appSupportDirectory: tmp.appending(path: "support"))
        try b.backup(tmp.appending(path: "nope"), gameID: "g", virtualPath: path)
        try b.backup(tmp, gameID: "g", virtualPath: path)
        #expect(!b.directory.exists)
    }
}
