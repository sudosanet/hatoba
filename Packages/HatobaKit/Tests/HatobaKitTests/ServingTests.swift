import Foundation
import Synchronization
import Testing
@testable import HatobaKit
import HatobaTestSupport

final class RecordingBackup: SaveBackup {
    private let _calls = Mutex<[String]>([])
    let fail: Bool
    init(fail: Bool = false) { self.fail = fail }
    var calls: [String] { _calls.withLock { $0 } }
    func backup(_ file: URL, gameID: String, virtualPath: VirtualPath) throws {
        _calls.withLock { $0.append(virtualPath.string) }
        if fail { throw CocoaError(.fileWriteUnknown) }
    }
}

/// fs.json の状態 (files は InMemory、disk は一時ディレクトリ) を作る。
struct FSVectorFixture {
    let vectors: Vectors.FS
    let tmp: URL
    let bridge: FSBridge

    init(backup: any SaveBackup = NoSaveBackup()) throws {
        let vectors = try Vectors.FS.load()
        let tmp = FileManager.default.temporaryDirectory.appending(path: "hatoba-fs-\(UUID().uuidString)", directoryHint: .isDirectory)
        self.vectors = vectors
        self.tmp = tmp
        for (p, s) in vectors.disk {
            let u = tmp.appending(path: String(p.dropFirst()))
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(s.utf8).write(to: u)
        }
        let rules = vectors.writable.map { w in
            WritePolicy.Rule(virtualPrefix: VirtualPath(w.prefix)!, scope: .subtree,
                             realDirectory: tmp.appending(path: String(w.prefix.dropFirst()), directoryHint: .isDirectory))
        }
        bridge = FSBridge(fs: InMemoryFileSystem(text: vectors.files), policy: WritePolicy(rules: rules), backup: backup, gameID: "test")
    }

    func run(op: String, p: String, to: String?, body: String?) -> ServedResponse {
        var q = ["p": p]
        q["to"] = to
        return bridge.handle(op: op, query: q, body: Data((body ?? "").utf8))
    }
}

func mismatch(_ e: Vectors.FS.Expect, _ r: ServedResponse) -> String? {
    if r.status != e.status { return "status \(r.status) != \(e.status)" }
    if r.headers[bridgeErrorHeader] != e.error { return "error \(r.headers[bridgeErrorHeader] ?? "nil") != \(e.error ?? "nil")" }
    if e.error != nil, !r.body.isEmpty { return "エラー応答に本文がある" }
    if let b = e.body, r.body != Data(b.utf8) { return "body \(String(decoding: r.body, as: UTF8.self)) != \(b)" }
    if e.json != nil || e.jsonHasKeys != nil {
        guard let got = try? JSONDecoder().decode(JSONValue.self, from: r.body) else { return "JSON ではない" }
        if let j = e.json, !jsonMatches(j, got) { return "json \(got) !~ \(j)" }
        if let keys = e.jsonHasKeys {
            guard case .object(let o) = got, keys.allSatisfy({ o[$0] != nil }) else { return "keys \(keys) がない" }
        }
    }
    return nil
}

/// オブジェクトは期待側のキーだけ、配列は完全一致、文字列は NFC/NFD を区別する。
func jsonMatches(_ exp: JSONValue, _ got: JSONValue) -> Bool {
    switch (exp, got) {
    case (.object(let e), .object(let g)): e.allSatisfy { k, v in g[k].map { jsonMatches(v, $0) } ?? false }
    case (.array(let e), .array(let g)): e.count == g.count && zip(e, g).allSatisfy(jsonMatches)
    case (.string(let e), .string(let g)): Array(e.unicodeScalars) == Array(g.unicodeScalars)
    default: exp == got
    }
}

@Suite struct FSBridgeTests {
    @Test func vectors() throws {
        let f = try FSVectorFixture()
        defer { try? FileManager.default.removeItem(at: f.tmp) }
        var passed = 0
        for c in f.vectors.cases {
            if let m = mismatch(c.expect, f.run(op: c.op, p: c.p, to: c.to, body: c.body)) {
                Issue.record("\(c.name): \(m)")
                continue
            }
            if let t = c.then, let m = mismatch(t.expect, f.run(op: t.op, p: t.p, to: t.to, body: t.body)) {
                Issue.record("\(c.name) (then): \(m)")
                continue
            }
            passed += 1
        }
        #expect(passed == f.vectors.cases.count)
        print("fs.json: \(passed)/\(f.vectors.cases.count) passed")
    }

    @Test func backupBeforeOverwriteUnlinkRename() throws {
        let b = RecordingBackup()
        let f = try FSVectorFixture(backup: b)
        defer { try? FileManager.default.removeItem(at: f.tmp) }
        #expect(f.run(op: "write", p: "/www/save/new.rpgsave", to: nil, body: "n").status == 200)
        #expect(b.calls.isEmpty, "新規作成は退避しない")
        #expect(f.run(op: "write", p: "/www/save/file1.rpgsave", to: nil, body: "x").status == 200)
        #expect(f.run(op: "rename", p: "/www/save/new.rpgsave", to: "/www/save/file1.rpgsave", body: nil).status == 200)
        #expect(f.run(op: "unlink", p: "/www/save/file1.rpgsave", to: nil, body: nil).status == 200)
        #expect(b.calls == ["/www/save/file1.rpgsave", "/www/save/file1.rpgsave", "/www/save/file1.rpgsave"], "rename の移動元は退避しない")
    }

    /// MZ の手順 (unlink x_ → rename x→x_ → write x → unlink x_) で 1 回だけ退避する。
    @Test func mzSaveSequenceBacksUpOnce() throws {
        let b = RecordingBackup()
        let f = try FSVectorFixture(backup: b)
        defer { try? FileManager.default.removeItem(at: f.tmp) }
        #expect(f.run(op: "unlink", p: "/www/save/file1.rpgsave_", to: nil, body: nil).headers[bridgeErrorHeader] == "ENOENT")
        #expect(f.run(op: "rename", p: "/www/save/file1.rpgsave", to: "/www/save/file1.rpgsave_", body: nil).status == 200)
        #expect(f.run(op: "write", p: "/www/save/file1.rpgsave", to: nil, body: "new").status == 200)
        #expect(f.run(op: "unlink", p: "/www/save/file1.rpgsave_", to: nil, body: nil).status == 200)
        #expect(b.calls == ["/www/save/file1.rpgsave_"])
    }

    @Test func failedBackupLeavesFileUntouched() throws {
        let f = try FSVectorFixture(backup: RecordingBackup(fail: true))
        defer { try? FileManager.default.removeItem(at: f.tmp) }
        let real = f.tmp.appending(path: "www/save/file1.rpgsave")
        #expect(f.run(op: "write", p: "/www/save/other.rpgsave", to: nil, body: "o").status == 200, "新規作成は退避しないので通る")
        for (op, p, to) in [("write", "/www/save/file1.rpgsave", nil), ("unlink", "/www/save/file1.rpgsave", nil),
                            ("rename", "/www/save/other.rpgsave", "/www/save/file1.rpgsave")] as [(String, String, String?)] {
            let r = f.run(op: op, p: p, to: to, body: "overwritten")
            #expect(r.headers[bridgeErrorHeader] == "EIO", "\(op)")
            #expect(try String(contentsOf: real, encoding: .utf8) == "save1", "\(op)")
        }
    }

    @Test func unlinkRefusesNonEmptyDirectory() throws {
        let f = try FSVectorFixture()
        defer { try? FileManager.default.removeItem(at: f.tmp) }
        #expect(f.run(op: "unlink", p: "/www/save", to: nil, body: nil).headers[bridgeErrorHeader] == "ENOTEMPTY")
        #expect(f.tmp.appending(path: "www/save/file1.rpgsave").exists)
        #expect(f.run(op: "mkdir", p: "/www/save/empty", to: nil, body: nil).status == 200)
        #expect(f.run(op: "unlink", p: "/www/save/empty", to: nil, body: nil).status == 200)
    }
}

@Suite struct FSBridgeSymlinkTests {
    /// save/sub → outside/、save/leak.txt → outside/secret.txt、save/alias → save/real (内側を指すリンク)。
    let f: FSVectorFixture
    let outside: URL
    init() throws {
        f = try FSVectorFixture()
        let fm = FileManager.default
        let save = f.tmp.appending(path: "www/save")
        outside = f.tmp.appending(path: "outside")
        try fm.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appending(path: "secret.txt"))
        try fm.createSymbolicLink(at: save.appending(path: "sub"), withDestinationURL: outside)
        try fm.createSymbolicLink(at: save.appending(path: "leak.txt"), withDestinationURL: outside.appending(path: "secret.txt"))
        try fm.createDirectory(at: save.appending(path: "real"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: save.appending(path: "alias"), withDestinationURL: save.appending(path: "real"))
    }

    /// 壊れたリンクは末尾に / があっても配下とみなさない (lstat は末尾の / でリンクを辿る)。
    @Test func brokenLinkWithTrailingSlashIsOutside() throws {
        defer { try? FileManager.default.removeItem(at: f.tmp) }
        let save = f.tmp.appending(path: "www/save", directoryHint: .isDirectory)
        try FileManager.default.createSymbolicLink(at: save.appending(path: "broken"), withDestinationURL: outside.appending(path: "missing"))
        #expect(!WritePolicy.isContained(save.appending(path: "broken", directoryHint: .notDirectory), in: save))
        #expect(!WritePolicy.isContained(save.appending(path: "broken", directoryHint: .isDirectory), in: save))
        #expect(!WritePolicy.isContained(save.appending(path: "broken/x", directoryHint: .isDirectory), in: save))
    }

    func err(_ op: String, _ p: String, to: String? = nil) -> String? {
        f.run(op: op, p: p, to: to, body: "x").headers[bridgeErrorHeader]
    }

    @Test func writesThroughLinkAreRefused() throws {
        defer { try? FileManager.default.removeItem(at: f.tmp) }
        #expect(err("write", "/www/save/sub/x") == "EACCES")
        #expect(err("write", "/www/save/sub/new/deep/x") == "EACCES")
        #expect(err("write", "/www/save/leak.txt") == "EACCES")
        #expect(err("mkdir", "/www/save/sub/d") == "EACCES")
        #expect(err("unlink", "/www/save/sub/secret.txt") == "EACCES")
        #expect(err("rename", "/www/save/file1.rpgsave", to: "/www/save/sub/y") == "EACCES")
        #expect(err("rename", "/www/save/sub/secret.txt", to: "/www/save/z") == "EACCES")
        #expect(try outside.childNames() == ["secret.txt"])
        #expect(try String(contentsOf: outside.appending(path: "secret.txt"), encoding: .utf8) == "secret")
        #expect(f.tmp.appending(path: "www/save/file1.rpgsave").exists)
    }

    @Test func readsThroughLinkAreHidden() {
        defer { try? FileManager.default.removeItem(at: f.tmp) }
        #expect(err("read", "/www/save/sub/secret.txt") == "ENOENT")
        #expect(err("read", "/www/save/leak.txt") == "ENOENT")
        #expect(err("readdir", "/www/save/sub") == "ENOENT")
        #expect(f.run(op: "exists", p: "/www/save/leak.txt", to: nil, body: nil).body == Data("0".utf8))
    }

    @Test func linksInsideTheSaveFolderAreRefused() throws {
        defer { try? FileManager.default.removeItem(at: f.tmp) }
        #expect(err("write", "/www/save/alias/x") == "EACCES")
        #expect(err("read", "/www/save/alias") == "ENOENT")
        #expect(err("rename", "/www/save/real", to: "/www/save/alias") == "EACCES")
        let names = try JSONDecoder().decode([String].self, from: f.run(op: "readdir", p: "/www/save", to: nil, body: nil).body)
        #expect(!names.contains("alias") && !names.contains("sub") && !names.contains("leak.txt") && names.contains("real"))
    }
}

@Suite struct FSBridgeArgumentTests {
    @Test func missingOrBadArguments() throws {
        let f = try FSVectorFixture()
        defer { try? FileManager.default.removeItem(at: f.tmp) }
        #expect(f.bridge.handle(op: "read", query: [:], body: Data()).headers[bridgeErrorHeader] == "EINVAL")
        #expect(f.run(op: "rename", p: "/www/save/file1.rpgsave", to: nil, body: nil).headers[bridgeErrorHeader] == "EACCES")
        #expect(f.run(op: "rename", p: "/www/save/file1.rpgsave", to: "/../x", body: nil).headers[bridgeErrorHeader] == "EACCES")
        let big = f.bridge.handle(op: "write", query: ["p": "/www/save/big.rpgsave"], body: Data(count: FSBridge.maxWrite + 1))
        #expect(big.headers[bridgeErrorHeader] == "EINVAL")
        // .DS_Store は一覧に出さない (梱包形式の中にあっても)
        #expect(try InMemoryFileSystem(text: ["/a/.DS_Store": "", "/a/b": ""]).list(VirtualPath("/a")!) == ["b"])
    }

    @Test func packageOnlyFilesInSaveFolder() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "hatoba-pkg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let b = FSBridge(fs: InMemoryFileSystem(text: ["/www/save/pkg.rpgsave": "p"]),
                         policy: WritePolicy(rules: [.init(virtualPrefix: VirtualPath("/www/save")!, scope: .subtree, realDirectory: tmp)]),
                         backup: NoSaveBackup(), gameID: "t")
        #expect(b.handle(op: "unlink", query: ["p": "/www/save/pkg.rpgsave"], body: Data()).status == 200)
        #expect(b.handle(op: "rename", query: ["p": "/www/save/pkg.rpgsave", "to": "/www/save/q"], body: Data()).status == 200)
        #expect(b.handle(op: "unlink", query: ["p": "/www/save/none"], body: Data()).headers[bridgeErrorHeader] == "ENOENT")
        #expect(b.handle(op: "rename", query: ["p": "/www/save/none", "to": "/www/save/q"], body: Data()).headers[bridgeErrorHeader] == "ENOENT")
    }

    /// セーブの外は上書き領域へ書き、元の FS は変えず、上書き領域は退避しない。
    @Test func overlayTakesWritesOutsideSave() throws {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "hatoba-ovl-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmp) }
        let backup = RecordingBackup()
        let base = InMemoryFileSystem(text: ["/www/data/Actors.json": "orig", "/www/data/System.json": "sys"])
        let b = FSBridge(fs: base, policy: WritePolicy(rules: [
            .init(virtualPrefix: VirtualPath("/www/save")!, scope: .subtree, realDirectory: tmp.appending(path: "save")),
            WritePolicy.overlayRule(appSupportDirectory: tmp, gameID: "g"),
        ]), backup: backup, gameID: "g")
        func run(_ op: String, _ p: String, to: String? = nil, _ body: String = "") -> ServedResponse {
            b.handle(op: op, query: ["p": p].merging(to.map { ["to": $0] } ?? [:]) { a, _ in a }, body: Data(body.utf8))
        }
        let overlay = tmp.appending(path: "Overlays/g")
        #expect(run("write", "/www/data/Actors.json", "new").status == 200)
        #expect(run("write", "/www/data/Actors.json", "newer").status == 200)
        #expect(run("read", "/www/data/Actors.json").body == Data("orig".utf8), "ゲームによる書き換えは効かない")
        #expect(try String(contentsOf: overlay.appending(path: "www/data/Actors.json"), encoding: .utf8) == "newer")
        #expect(run("write", "/www/data/New.json", "n").status == 200)
        #expect(run("read", "/www/data/New.json").body == Data("n".utf8))
        #expect(try base.read(VirtualPath("/www/data/Actors.json")!, range: nil) == Data("orig".utf8), "元の FS は変わらない")
        #expect(run("write", "/logs/error.txt", "e").status == 200)
        #expect(try JSONSerialization.jsonObject(with: run("readdir", "/").body) as? [String] == ["logs", "www"])
        // 元にしかないファイルの rename は移動先へ写す
        #expect(run("rename", "/www/data/System.json", to: "/www/data/Backup.json").status == 200)
        #expect(run("read", "/www/data/Backup.json").body == Data("sys".utf8))
        #expect(backup.calls.isEmpty)
        #expect(run("write", "/www/save/s", "s2").status == 200)
        #expect(run("write", "/www/save/s", "s3").status == 200)
        #expect(backup.calls == ["/www/save/s"], "退避はセーブだけ")
    }

    @Test func renameOntoDirectoryDoesNotBackUp() throws {
        let backup = RecordingBackup()
        let f = try FSVectorFixture(backup: backup)
        defer { try? FileManager.default.removeItem(at: f.tmp) }
        #expect(f.run(op: "mkdir", p: "/www/save/d", to: nil, body: nil).status == 200)
        #expect(f.run(op: "rename", p: "/www/save/file1.rpgsave", to: "/www/save/d", body: nil).headers[bridgeErrorHeader] == "EISDIR")
        #expect(backup.calls.isEmpty)
    }

    @Test func directoriesCanBeRenamedAndRemoved() throws {
        let f = try FSVectorFixture()
        defer { try? FileManager.default.removeItem(at: f.tmp) }
        #expect(f.run(op: "write", p: "/www/save/d/x", to: nil, body: "x").status == 200)
        #expect(f.run(op: "rename", p: "/www/save/d", to: "/www/save/file1.rpgsave", body: nil).headers[bridgeErrorHeader] == "ENOTDIR")
        #expect(f.run(op: "rename", p: "/www/save/d", to: "/www/save/e", body: nil).status == 200)
        #expect(f.run(op: "read", p: "/www/save/e/x", to: nil, body: nil).body == Data("x".utf8))
        #expect(f.run(op: "unlink", p: "/www/save/e/x", to: nil, body: nil).status == 200)
        #expect(f.run(op: "unlink", p: "/www/save/e", to: nil, body: nil).status == 200)
        #expect(f.run(op: "exists", p: "/www/save/e", to: nil, body: nil).body == Data("0".utf8))
    }
}

/// stat より実際の内容が短い FS (壊れたアーカイブなど)。
private struct ShortReadFS: GameFileSystem {
    func stat(_ path: VirtualPath) -> FileStat? { FileStat(kind: .file, size: 10) }
    func list(_ path: VirtualPath) throws(GameFSError) -> [String] { [] }
    func read(_ path: VirtualPath, range: Range<UInt64>?) throws(GameFSError) -> Data { Data() }
}

@Suite struct GameFileServerTests {
    @Test func shortReadDoesNotTrap() {
        let s = GameFileServer(fs: ShortReadFS())
        #expect(s.serve(path: "/a.bin", rangeHeader: "bytes=0-4").status == 500)
        #expect(s.serve(path: "/a.bin", rangeHeader: "bytes=-3").status == 500)
    }

    @Test func openEndedRangeIsCapped() {
        let big = Data(count: Int(GameFileServer.openRangeLimit) + 100)
        let s = GameFileServer(fs: InMemoryFileSystem(["/v.mp4": big]))
        let r = s.serve(path: "/v.mp4", rangeHeader: "bytes=0-")
        #expect(r.status == 206)
        #expect(UInt64(r.body.count) == GameFileServer.openRangeLimit)
        #expect(r.headers["Content-Range"] == "bytes 0-\(GameFileServer.openRangeLimit - 1)/\(big.count)")
        #expect(s.serve(path: "/v.mp4", rangeHeader: nil).body.count == big.count, "Range が無ければ全体 (XHR で音声を読む MV のため)")
    }

    let server = GameFileServer(fs: InMemoryFileSystem(text: ["/a/b.txt": "0123456789", "/m.ogg": "x"]))

    @Test func full() {
        let r = server.serve(path: "/A/B.TXT", rangeHeader: nil)
        #expect(r.status == 200)
        #expect(r.body == Data("0123456789".utf8))
        #expect(r.headers["Content-Type"] == "text/plain; charset=utf-8")
        #expect(r.headers["Accept-Ranges"] == "bytes")
        #expect(server.serve(path: "/m.ogg", rangeHeader: nil).headers["Content-Type"] == "audio/ogg")
    }

    @Test func ranges() {
        let cases: [(String, Int, String, String?)] = [
            ("bytes=2-4", 206, "234", "bytes 2-4/10"),
            ("bytes=7-", 206, "789", "bytes 7-9/10"),
            ("bytes=-3", 206, "789", "bytes 7-9/10"),
            ("bytes=8-100", 206, "89", "bytes 8-9/10"),
            ("bytes=20-30", 200, "0123456789", nil),
            ("bytes=5-2", 200, "0123456789", nil),
            ("garbage", 200, "0123456789", nil),
            ("bytes=+1-3", 200, "0123456789", nil),
            ("bytes=1-+3", 200, "0123456789", nil),
            ("bytes=-+3", 200, "0123456789", nil),
        ]
        for (h, status, body, cr) in cases {
            let r = server.serve(path: "/a/b.txt", rangeHeader: h)
            #expect(r.status == status, "\(h)")
            #expect(r.body == Data(body.utf8), "\(h)")
            #expect(r.headers["Content-Range"] == cr, "\(h)")
        }
    }

    @Test func notFound() {
        #expect(server.serve(path: "/nope", rangeHeader: nil).status == 404)
        #expect(server.serve(path: "/a", rangeHeader: nil).status == 404)
        #expect(server.serve(path: "/../a/b.txt", rangeHeader: nil).status == 404)
    }
}

@Suite struct NativeBridgeTests {
    @Test func hashes() {
        let n = NativeBridge()
        // 中身は CryptoKit。確かめるのは名前の対応 (出力の長さで区別できる)
        let lengths = ["md5": 16, "sha1": 20, "sha256": 32, "sha384": 48, "sha512": 64]
        for (alg, len) in lengths {
            #expect(n.handle(op: "hash", query: ["alg": alg], body: Data("abc".utf8)).body.count == len, "\(alg)")
        }
        #expect(n.handle(op: "hash", query: ["alg": "crc"], body: Data()).headers[bridgeErrorHeader] == "EINVAL")
        #expect(n.handle(op: "nope", query: [:], body: Data()).headers[bridgeErrorHeader] == "ENOSYS")
    }
}
