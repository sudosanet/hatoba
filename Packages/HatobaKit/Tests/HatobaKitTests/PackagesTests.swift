import Compression
import Foundation
import Testing
@testable import HatobaKit
import HatobaTestSupport

extension Data {
    mutating func le<T: FixedWidthInteger>(_ v: T) { append(.le(v)) }
    static func le<T: FixedWidthInteger>(_ v: T) -> Data {
        Data((0..<MemoryLayout<T>.size).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) })
    }
}

enum ZipFixture {
    /// Compression の `.zlib` はヘッダー無しの raw deflate。
    static func rawDeflate(_ d: Data) -> Data {
        var out = Data()
        do {
            let f = try OutputFilter(.compress, using: .zlib) { if let c = $0 { out.append(c) } }
            try f.write(d)
            try f.finalize()
        } catch {
            preconditionFailure("deflate: \(error)")
        }
        return out
    }

    /// fixOffsets: オフセットをファイル先頭基準に補正する (SFX 方式)。
    static func make(_ files: [String: Data], deflate: Bool, prefix: Data = Data(), fixOffsets: Bool = false,
                     encodeName: (String) -> (Data, Bool) = { (Data($0.utf8), true) }) -> Data {
        var out = prefix
        var central = Data()
        let shift = fixOffsets ? 0 : prefix.count
        for (path, data) in files.sorted(by: { $0.key < $1.key }) {
            let (name, utf8) = encodeName(String(path.drop(while: { $0 == "/" })))
            let body = deflate ? rawDeflate(data) : data
            let method: UInt16 = deflate ? 8 : 0
            let flags: UInt16 = utf8 ? 0x800 : 0
            let crc: UInt32 = 0   // ZipFS は CRC を見ない
            let offset = UInt32(out.count - shift)
            out.le(UInt32(0x0403_4B50)); out.le(UInt16(20)); out.le(flags); out.le(method)
            out.le(UInt16(0)); out.le(UInt16(0)); out.le(crc); out.le(UInt32(body.count)); out.le(UInt32(data.count))
            out.le(UInt16(name.count)); out.le(UInt16(0)); out.append(name); out.append(body)
            central.le(UInt32(0x0201_4B50)); central.le(UInt16(20)); central.le(UInt16(20)); central.le(flags); central.le(method)
            central.le(UInt16(0)); central.le(UInt16(0)); central.le(crc); central.le(UInt32(body.count)); central.le(UInt32(data.count))
            central.le(UInt16(name.count)); central.le(UInt16(0)); central.le(UInt16(0)); central.le(UInt16(0)); central.le(UInt16(0))
            central.le(UInt32(0)); central.le(offset); central.append(name)
        }
        let cdOffset = UInt32(out.count - shift)
        out.append(central)
        out.le(UInt32(0x0605_4B50)); out.le(UInt16(0)); out.le(UInt16(0))
        out.le(UInt16(files.count)); out.le(UInt16(files.count)); out.le(UInt32(central.count)); out.le(cdOffset); out.le(UInt16(0))
        return out
    }

    static let exeStub = Data("MZ".utf8) + Data((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 31) })
}

/// `unpacked` が真のファイルは `<asar>.unpacked/` に実ファイルとして書く。
enum AsarFixture {
    final class Dir {
        var dirs: [String: Dir] = [:]
        var files: [String: JSONValue] = [:]
        func json() -> JSONValue {
            var f = files
            for (k, d) in dirs { f[k] = d.json() }
            return .object(["files": .object(f)])
        }
    }

    static func write(_ files: [String: Data], to asar: URL, unpacked: (String) -> Bool = { _ in false }) throws {
        let root = Dir()
        var body = Data()
        for (path, data) in files.sorted(by: { $0.key < $1.key }) {
            let comps = path.split(separator: "/").map(String.init)
            var d = root
            for c in comps.dropLast() { d = d.dirs[c] ?? { let n = Dir(); d.dirs[c] = n; return n }() }
            if unpacked(path) {
                d.files[comps.last!] = .object(["size": .number(Double(data.count)), "unpacked": .bool(true)])
                let u = URL(filePath: asar.path(percentEncoded: false) + ".unpacked" + path)
                try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: u)
            } else {
                d.files[comps.last!] = .object(["size": .number(Double(data.count)), "offset": .string(String(body.count))])
                body.append(data)
            }
        }
        try writeRaw(json: JSONEncoder().encode(root.json()), body: body, to: asar)
    }

    /// 壊れたヘッダーのテスト用。
    static func writeRaw(json: Data, body: Data = Data(), to asar: URL) throws {
        var payload = Data()
        payload.le(UInt32(json.count)); payload.append(json)
        while payload.count % 4 != 0 { payload.append(0) }
        var header = Data()
        header.le(UInt32(payload.count)); header.append(payload)
        var out = Data()
        out.le(UInt32(4)); out.le(UInt32(header.count)); out.append(header); out.append(body)
        try out.write(to: asar)
    }
}

// MARK: - 契約テスト

@Suite struct PackageFileSystemContractTests {
    @Test func directory() async throws {
        let tmp = TempDir()
        try await GameFileSystemContract.check { files in
            tmp.write(files)
            return DirectoryFS(root: tmp.url)
        }
    }

    @Test func zipStoredWithUncorrectedOffsets() async throws {
        let tmp = TempDir()
        try await GameFileSystemContract.check { files in
            let exe = tmp.write("Game.exe", ZipFixture.make(files, deflate: false, prefix: ZipFixture.exeStub))
            return try #require(try ZipFS(file: exe))
        }
    }

    @Test func zipDeflateWithUncorrectedOffsets() async throws {
        let tmp = TempDir()
        try await GameFileSystemContract.check { files in
            let exe = tmp.write("Game.exe", ZipFixture.make(files, deflate: true, prefix: ZipFixture.exeStub))
            return try #require(try ZipFS(file: exe))
        }
    }

    @Test func zipDeflateWithCorrectedOffsets() async throws {
        let tmp = TempDir()
        try await GameFileSystemContract.check { files in
            let exe = tmp.write("Game.exe", ZipFixture.make(files, deflate: true, prefix: ZipFixture.exeStub, fixOffsets: true))
            return try #require(try ZipFS(file: exe))
        }
    }

    /// `/usr/bin/zip` で作った実物の zip を exe の後ろに連結する。
    @Test func zipMadeByZipCommand() async throws {
        let tmp = TempDir()
        try await GameFileSystemContract.check { files in
            tmp.write(files, under: "src")
            let out = tmp.url.appending(path: "out.zip")
            let p = Process()
            p.executableURL = URL(filePath: "/usr/bin/zip")
            p.currentDirectoryURL = tmp.url.appending(path: "src")
            p.arguments = ["-q", "-r", out.path(percentEncoded: false), "."]
            try p.run()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
            let exe = tmp.write("Game.exe", ZipFixture.exeStub + (try Data(contentsOf: out)))
            return try #require(try ZipFS(file: exe))
        }
    }

    @Test func asarWithUnpacked() async throws {
        let tmp = TempDir()
        try await GameFileSystemContract.check { files in
            let asar = tmp.url.appending(path: "app.asar")
            // 画像と空ファイルは unpacked 側に置く
            try AsarFixture.write(files, to: asar) { $0.hasPrefix("/www/img/") || $0.hasSuffix(".ogg") }
            return try AsarFS(asar: asar, confinedTo: tmp.url)
        }
    }
}

// MARK: - AsarFS

@Suite struct AsarFSTests {
    @Test func unpackedSymlinkOutsideHostIsNotUsed() throws {
        let tmp = TempDir()
        tmp.write("outside/x.node", Data("secret".utf8))
        let asar = tmp.url.appending(path: "game/resources/app.asar")
        try FileManager.default.createDirectory(at: asar.deletingLastPathComponent(), withIntermediateDirectories: true)
        // unpacked の x.node を持つヘッダーにし、app.asar.unpacked を外へのリンクにする
        try AsarFixture.writeRaw(json: Data(#"{"files":{"package.json":{"size":0,"offset":"0"},"x.node":{"size":6,"unpacked":true}}}"#.utf8), to: asar)
        try FileManager.default.createSymbolicLink(at: tmp.url.appending(path: "game/resources/app.asar.unpacked"), withDestinationURL: tmp.url.appending(path: "outside"))
        let p = try #require(try AsarOpener().open(folder: tmp.url.appending(path: "game")).first)
        #expect(throws: GameFSError.notFound(VirtualPath("/x.node")!)) { try p.fs.contents(at: "/x.node") }
        #expect(p.fs.stat(VirtualPath("/x.node")!) == nil)
    }

    @Test func resourcesSymlinkOutsideHostIsNotOpened() throws {
        let tmp = TempDir()
        let asar = tmp.url.appending(path: "elsewhere/resources/app.asar")
        try FileManager.default.createDirectory(at: asar.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AsarFixture.write(["/package.json": Data("{}".utf8)], to: asar)
        try FileManager.default.createDirectory(at: tmp.url.appending(path: "game"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: tmp.url.appending(path: "game/resources"),
                                                   withDestinationURL: asar.deletingLastPathComponent())
        #expect(try AsarOpener().open(folder: tmp.url.appending(path: "game")).isEmpty)
        // フォルダ内を指すリンクも開かない
        let inner = tmp.url.appending(path: "game2/res-real/app.asar")
        try FileManager.default.createDirectory(at: inner.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AsarFixture.write(["/package.json": Data("{}".utf8)], to: inner)
        try FileManager.default.createSymbolicLink(at: tmp.url.appending(path: "game2/resources"), withDestinationURL: URL(string: "res-real")!)
        #expect(try AsarOpener().open(folder: tmp.url.appending(path: "game2")).isEmpty)
    }

    /// Task のスタック (512KB 程度) でも深い入れ子で落ちない。
    @Test func deeplyNestedHeaderIsCorrupt() async throws {
        let tmp = TempDir()
        let asar = tmp.url.appending(path: "app.asar")
        let json = String(repeating: #"{"files":{"a":"#, count: 250) + "{}" + String(repeating: "}}", count: 250)
        try AsarFixture.writeRaw(json: Data(json.utf8), to: asar)
        let host = tmp.url
        let result = await Task.detached { Result { () throws(GameFSError) in try AsarFS(asar: asar, confinedTo: host) } }.value
        guard case .failure(.corrupt) = result else { Issue.record("corrupt になるはず"); return }
        #expect(AsarFS.nestingDepth(Data(#"{"a":"{{{[[[\"{"}"#.utf8)) == 1, "文字列内とエスケープは数えない")
    }

    @Test func malformedEntriesAreSkipped() throws {
        let tmp = TempDir()
        let asar = tmp.url.appending(path: "app.asar")
        let json = #"{"files":{".codesign":{"size":-1000,"offset":"0"},"b":{"size":true,"offset":"0"},"f":{"size":1.5,"offset":"0"},"#
            + #""far":{"size":1,"offset":"99999"},"ok.txt":{"size":2,"offset":"0"},"u.bin":{"size":999,"unpacked":true}}}"#
        try AsarFixture.writeRaw(json: Data(json.utf8), body: Data("ok".utf8), to: asar)
        tmp.write("app.asar.unpacked/u.bin", Data("u".utf8))
        let fs = try AsarFS(asar: asar, confinedTo: tmp.url)
        #expect(try fs.list(.root) == ["ok.txt", "u.bin"])
        #expect(try fs.contents(at: "/ok.txt") == Data("ok".utf8))
        #expect(fs.stat(VirtualPath("/u.bin")!)?.size == 1, "unpacked のサイズはディスク上の実サイズ")
    }

    @Test func listIsNFC() throws {
        let tmp = TempDir()
        let asar = tmp.url.appending(path: "app.asar")
        let nfd = "ぱ.txt".decomposedStringWithCanonicalMapping
        try AsarFixture.write(["/" + nfd: Data("p".utf8)], to: asar)
        let fs = try AsarFS(asar: asar, confinedTo: tmp.url)
        #expect(try fs.list(.root).map { Array($0.unicodeScalars) } == [Array("ぱ.txt".unicodeScalars)])
    }
}

// MARK: - DirectoryFS

@Suite struct DirectoryFSTests {
    @Test func symlinksInsideRootAreHidden() throws {
        let tmp = TempDir()
        tmp.write("game/www/index.html", Data("x".utf8))
        tmp.write("secret/key.txt", Data("s".utf8))
        let fm = FileManager.default
        try fm.createSymbolicLink(at: tmp.url.appending(path: "game/out"), withDestinationURL: URL(string: "../secret")!)
        try fm.createSymbolicLink(at: tmp.url.appending(path: "game/abs"), withDestinationURL: tmp.url.appending(path: "secret/key.txt"))
        try fm.createSymbolicLink(at: tmp.url.appending(path: "game/alias"), withDestinationURL: URL(string: "www")!)
        let fs = DirectoryFS(root: tmp.url.appending(path: "game"))
        #expect(fs.stat(VirtualPath("/out/key.txt")!) == nil)
        #expect(fs.stat(VirtualPath("/out")!) == nil)
        #expect(fs.stat(VirtualPath("/abs")!) == nil)
        #expect(throws: GameFSError.notFound(VirtualPath("/out/key.txt")!)) { try fs.contents(at: "/out/key.txt") }
        #expect(fs.stat(VirtualPath("/alias/index.html")!) == nil, "ルート内を指すリンクも通さない")
        #expect(try fs.list(.root) == ["www"])
    }

    /// 入口の GameLocator が実パスにしてから開く。
    @Test func rootItselfMayBeSymlink() throws {
        let tmp = TempDir()
        tmp.write("real/package.json", Data("{}".utf8))
        let link = tmp.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tmp.url.appending(path: "real"))
        var found: [OpenedPackage] = []
        _ = GameLocator(openers: PackageOpenerRegistry([DirectoryOpener()])).locate(link) { found = $0; return !$0.isEmpty }
        let fs = try #require(found.first).fs
        #expect(try fs.list(.root) == ["package.json"])
        #expect(try fs.contents(at: "/PACKAGE.JSON") == Data("{}".utf8))
    }

    @Test func listIsNFCAndHidesDSStore() throws {
        let tmp = TempDir()
        let nfd = "ぱ.txt".decomposedStringWithCanonicalMapping
        tmp.write(nfd, Data("p".utf8))
        tmp.write(".DS_Store", Data())
        tmp.write("b.txt", Data())
        let fs = DirectoryFS(root: tmp.url)
        #expect(try fs.list(.root) == ["b.txt", "ぱ.txt"])
        #expect(try fs.contents(at: "/ぱ.txt") == Data("p".utf8))
        #expect(try fs.contents(at: "/" + nfd) == Data("p".utf8))
    }

    /// `HATOBA_CASE_SENSITIVE_DIR` に大小区別のボリューム上のフォルダを指定したときだけ動く。
    static let caseSensitive = ProcessInfo.processInfo.environment["HATOBA_CASE_SENSITIVE_DIR"].map { URL(filePath: $0) }

    @Test(.enabled(if: caseSensitive != nil)) func directoryOnCaseSensitiveVolume() async throws {
        let tmp = TempDir(in: try #require(Self.caseSensitive))
        try await GameFileSystemContract.check { files in
            tmp.write(files, under: "contract")
            return DirectoryFS(root: tmp.url.appending(path: "contract"))
        }
        let nfd = "ぱ.txt".decomposedStringWithCanonicalMapping
        tmp.write("nfd/" + nfd, Data("p".utf8))
        let fs = DirectoryFS(root: tmp.url.appending(path: "nfd"))
        #expect(try fs.list(.root) == ["ぱ.txt"])
        #expect(try fs.contents(at: "/ぱ.txt") == Data("p".utf8))
        #expect(try fs.contents(at: "/" + nfd.uppercased()) == Data("p".utf8))
    }
}

// MARK: - ZipFS

@Suite struct ZipFSTests {
    @Test func cp932NamesWithoutUTF8Flag() throws {
        let tmp = TempDir()
        let files = ["/package.json": Data("{}".utf8), "/www/img/テスト①～.png": Data("jp".utf8)]
        let exe = tmp.write("Game.exe", ZipFixture.make(files, deflate: true, prefix: ZipFixture.exeStub) {
            ($0.data(using: .shiftJIS)!, false)
        })
        let fs = try #require(try ZipFS(file: exe))
        #expect(try fs.list(VirtualPath("/www/img")!) == ["テスト①～.png"])
        #expect(try fs.contents(at: "/www/img/テスト①～.png") == Data("jp".utf8))
    }

    @Test func listIsNFC() throws {
        let tmp = TempDir()
        let nfd = "ぱ.txt".decomposedStringWithCanonicalMapping
        let fs = try #require(try ZipFS(file: tmp.write("a.zip", ZipFixture.make(["/" + nfd: Data("p".utf8)], deflate: false))))
        #expect(try fs.list(.root).map { Array($0.unicodeScalars) } == [Array("ぱ.txt".unicodeScalars)])
    }

    /// 確保の前に corrupt にする。
    @Test func inconsistentSizesAreCorrupt() throws {
        let tmp = TempDir()
        let z = ZipFixture.make(["/a.txt": Data("abc".utf8)], deflate: false)
        let cd = z.range(of: Data([0x50, 0x4B, 0x01, 0x02]))!.lowerBound
        func patched(_ at: Int, _ v: UInt32) -> Data {
            var d = z
            for i in 0..<4 { d[at + i] = UInt8(truncatingIfNeeded: v >> (8 * i)) }
            return d
        }
        let bad = GameFSError.corrupt("entry size: /a.txt")
        // stored なのに展開後サイズが違う (巨大な確保を狙う形)
        let big = try #require(try ZipFS(file: tmp.write("big.zip", patched(cd + 24, 0xFFFF_FFF0))))
        #expect(throws: bad) { try big.contents(at: "/a.txt") }
        // 圧縮後サイズがファイル末尾を超える
        let far = try #require(try ZipFS(file: tmp.write("far.zip", patched(cd + 20, 100_000))))
        #expect(throws: bad) { try far.contents(at: "/a.txt") }
        // deflate で展開後サイズが圧縮率の上限を超える
        let dz = ZipFixture.make(["/a.txt": Data("abc".utf8)], deflate: true)
        let dcd = dz.range(of: Data([0x50, 0x4B, 0x01, 0x02]))!.lowerBound
        var bomb = dz
        for i in 0..<4 { bomb[dcd + 24 + i] = UInt8(truncatingIfNeeded: UInt32(100_000_000) >> (8 * i)) }
        let b = try #require(try ZipFS(file: tmp.write("bomb.zip", bomb)))
        #expect(throws: bad) { try b.contents(at: "/a.txt") }
        // deflate で宣言の展開後サイズが実際より小さい (切り詰めて返さない)
        var short = dz
        short[dcd + 24] = 2
        let s = try #require(try ZipFS(file: tmp.write("short.zip", short)))
        #expect(throws: GameFSError.corrupt("deflate: /a.txt")) { try s.contents(at: "/a.txt") }
        // ローカルヘッダーがファイル末尾を超える
        let lh = try #require(try ZipFS(file: tmp.write("lh.zip", patched(cd + 42, 0x00FF_FFFF))))
        #expect(throws: GameFSError.corrupt("lh.zip: read past end of file")) { try lh.contents(at: "/a.txt") }
    }

    @Test func notAZipReturnsNil() throws {
        let tmp = TempDir()
        #expect(try ZipFS(file: tmp.write("a.exe", ZipFixture.exeStub)) == nil)
        #expect(try ZipFS(file: tmp.write("empty.exe", Data())) == nil)
    }

    @Test func zipSlipNamesAreDropped() throws {
        let tmp = TempDir()
        let exe = tmp.write("g.exe", ZipFixture.make(["/package.json": Data("{}".utf8), "/../evil.txt": Data("x".utf8)], deflate: false))
        let fs = try #require(try ZipFS(file: exe))
        #expect(try fs.list(.root) == ["package.json"])
    }

    @Test func unsupportedMethod() throws {
        let tmp = TempDir()
        var z = ZipFixture.make(["/a.txt": Data("abc".utf8)], deflate: false)
        // ローカルヘッダーと中央ディレクトリの method を 14 (LZMA) にする
        z[8] = 14
        let cd = z.range(of: Data([0x50, 0x4B, 0x01, 0x02]))!.lowerBound
        z[cd + 10] = 14
        let fs = try #require(try ZipFS(file: tmp.write("x.zip", z)))
        #expect(throws: GameFSError.unsupported("zip compression method 14: /a.txt")) { try fs.contents(at: "/a.txt") }
    }
}

// MARK: - Opener

@Suite struct PackageOpenerTests {
    static let game: [String: Data] = ["/package.json": Data(#"{"main":"index.html"}"#.utf8), "/js/rmmz_core.js": Data("core".utf8)]

    @Test func directoryOpenerReturnsAnyFolder() throws {
        let tmp = TempDir()
        let pkgs = try DirectoryOpener().open(folder: tmp.url)
        #expect(pkgs.count == 1)
        #expect(pkgs.first?.kind == .directory)
        #expect(pkgs.first?.hostDirectory == tmp.url)
        #expect(try DirectoryOpener().open(folder: tmp.url.appending(path: "nope")).isEmpty)
    }

    @Test func directoryOpenerLiftsWwwToParent() throws {
        let tmp = TempDir()
        tmp.write("package.json", Data("{}".utf8))
        tmp.write("www/index.html", Data("x".utf8))
        let p = try #require(try DirectoryOpener().open(folder: tmp.url.appending(path: "www")).first)
        #expect(p.source.pathComponents == tmp.url.pathComponents)
        #expect(p.hostDirectory.pathComponents == tmp.url.pathComponents)
        #expect(p.fs.exists("/www/index.html"))
        // 親に package.json が無い www はそのまま
        let other = TempDir()
        other.write("www/index.html", Data("x".utf8))
        let q = try #require(try DirectoryOpener().open(folder: other.url.appending(path: "www")).first)
        #expect(q.fs.exists("/index.html"))
    }

    @Test func zipOpenerFindsExeAndPackageNW() throws {
        let tmp = TempDir()
        let exe = tmp.write("Game.exe", ZipFixture.make(Self.game, deflate: true, prefix: ZipFixture.exeStub))
        tmp.write("nw.exe", ZipFixture.exeStub)  // zip の無い exe
        tmp.write("Setup.EXE", ZipFixture.make(["/Game/package.json": Data("{}".utf8)], deflate: false, prefix: ZipFixture.exeStub))
        let pkgs = try ZipOpener().open(folder: tmp.url)
        #expect(pkgs.map(\.source) == [exe], "根に package.json がある zip だけ")
        #expect(pkgs.first?.kind == .zip)
        #expect(pkgs.first?.hostDirectory == tmp.url)
        #expect(try pkgs.first?.fs.contents(at: "/js/rmmz_core.js") == Data("core".utf8))

        let nw = TempDir()
        let pnw = nw.write("package.nw", ZipFixture.make(Self.game, deflate: false))
        #expect(try ZipOpener().open(folder: nw.url).map(\.source) == [pnw])

        let link = nw.url.deletingLastPathComponent().appending(path: "hatoba-link-" + UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: nw.url)
        defer { try? FileManager.default.removeItem(at: link) }
        var found: [OpenedPackage] = []
        _ = GameLocator(openers: PackageOpenerRegistry([ZipOpener()])).locate(link) { found = $0; return !$0.isEmpty }
        #expect(found.map(\.source) == [pnw])
    }

    @Test func zipOpenerIgnoresEnigmaVirtualBox() throws {
        let tmp = TempDir()
        // EVB の exe の末尾がたまたま zip (EVB で最後に入ったファイル)
        let evb = EVBWriter.exe(["/a.txt": Data("x".utf8)])
        tmp.write("game_boxed.exe", ZipFixture.make(Self.game, deflate: false, prefix: evb))
        #expect(try ZipOpener().open(folder: tmp.url).isEmpty)
    }

    @Test func brokenPackageNWThrows() throws {
        let tmp = TempDir()
        tmp.write("package.nw", Data("not a zip".utf8))
        #expect(throws: GameFSError.self) { try ZipOpener().open(folder: tmp.url) }
    }

    @Test func asarOpener() throws {
        let tmp = TempDir()
        tmp.write("Game.exe", ZipFixture.exeStub)
        let asar = tmp.url.appending(path: "resources/app.asar")
        try FileManager.default.createDirectory(at: asar.deletingLastPathComponent(), withIntermediateDirectories: true)
        try AsarFixture.write(["/package.json": Data("{}".utf8), "/tyrano/tyrano.js": Data("t".utf8), "/node_modules/x.node": Data("n".utf8)],
                              to: asar) { $0.hasSuffix(".node") }
        let p = try #require(try AsarOpener().open(folder: tmp.url).first)
        #expect(p.kind == .asar)
        #expect(p.source == asar)
        #expect(p.hostDirectory.pathComponents == tmp.url.pathComponents)
        #expect(try p.fs.contents(at: "/tyrano/tyrano.js") == Data("t".utf8))
        #expect(try p.fs.contents(at: "/node_modules/x.node") == Data("n".utf8))
        #expect(try AsarOpener().open(folder: tmp.url.appending(path: "resources")).isEmpty)
    }

    @Test func brokenAsarThrows() throws {
        let tmp = TempDir()
        tmp.write("resources/app.asar", Data(repeating: 0xFF, count: 64))
        #expect(throws: GameFSError.self) { try AsarOpener().open(folder: tmp.url) }
    }

    @Test func standardRegistry() throws {
        let tmp = TempDir()
        tmp.write("Game.exe", ZipFixture.make(Self.game, deflate: true, prefix: ZipFixture.exeStub))
        let r = PackageOpenerRegistry.standard.open(folder: tmp.url)
        #expect(r.failures.isEmpty)
        #expect(Set(r.packages.map(\.kind)) == [.directory, .zip])
    }
}
