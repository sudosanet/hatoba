import Foundation
import Testing
@testable import HatobaKit
import HatobaTestSupport

/// evbunpack の見本 exe (EVB 7.80 / 10.70) のバイト並びに合わせてある。
enum EVBWriter {
    enum Layout { case standard, legacy }

    final class Tree {
        var folders: [String: Tree] = [:]
        var files: [String: Data] = [:]
        var count: Int { folders.count + files.count }
    }

    static func tree(_ files: [String: Data]) -> Tree {
        let root = Tree()
        for (path, data) in files {
            var cur = root
            let comps = VirtualPath(path)!.components
            for c in comps.dropLast() {
                if cur.folders[c] == nil { cur.folders[c] = Tree() }
                cur = cur.folders[c]!
            }
            cur.files[comps.last!] = data
        }
        return root
    }

    static func append(_ files: [String: Data], to out: inout Data, layout: Layout = .standard, compressChunk: Int? = nil) {
        out += Data("EVB\0".utf8) + Data(count: 60)
        var entries: [(Data, Data)] = []   // (ノード, 格納データ)。標準形式は表の後ろにデータをまとめる。

        func name(_ s: String) -> Data { utf16le(s) + Data([0, 0]) }
        func stored(_ d: Data) -> Data {
            guard let chunk = compressChunk, !d.isEmpty else { return d }
            let s = compressChunks(d, chunk: chunk)
            return s.count == d.count ? d : s   // 同じ長さだと無圧縮扱いになるので避ける
        }
        func folder(_ n: String, _ count: Int) -> Data {
            let body = Data.le(UInt32(0)) + Data(count: 8) + Data.le(UInt32(count)) + name(n) + Data([3])
            return layout == .standard ? body + Data(count: 25) : sized(body + Data(count: 29))
        }
        func file(_ n: String, _ d: Data, _ s: Data) -> Data {
            let body = Data.le(UInt32(0)) + Data(count: 8) + Data.le(UInt32(0)) + name(n) + Data([2])
            switch layout {
            case .standard:
                return body + Data(count: 2) + Data.le(UInt32(d.count)) + Data(count: 4 + 24 + 15) + Data.le(UInt32(s.count))
            case .legacy:
                return sized(body + Data(count: 2) + Data.le(UInt32(d.count)) + Data(count: 4 + 24 + 7) + Data.le(UInt32(s.count)) + Data(count: 4))
            }
        }
        func walk(_ t: Tree) {
            for k in t.folders.keys.sorted() {
                entries.append((folder(k, t.folders[k]!.count), Data()))
                walk(t.folders[k]!)
            }
            for k in t.files.keys.sorted() {
                let d = t.files[k]!, s = stored(d)
                entries.append((file(k, d, s), s))
            }
        }
        let root = tree(files)
        entries.append((folder("%DEFAULT FOLDER%", root.count), Data()))
        walk(root)

        switch layout {
        case .standard:
            // main ノード [size][8][count] の最後の 1 バイトに次のノードが重なる (evbunpack の seek(-1))。
            let tableStart = out.count
            out += Data.le(UInt32(0)) + Data(count: 8) + Data.le(UInt32(1))
            out.removeLast()
            for (n, _) in entries { out += n }
            out += Data(count: 4)
            let size = UInt32(out.count - tableStart - 4)
            out.replaceSubrange((tableStart)..<(tableStart + 4), with: Data.le(size))
            for (_, s) in entries { out += s }
        case .legacy:
            out += sized(Data.le(UInt32(0)) + Data(count: 8) + Data.le(UInt32(1)) + Data([0, 0, 0]))
            for (n, s) in entries { out += n + s }
        }
    }

    /// ノード先頭の size を「ノード長 - 4」にする (旧形式)。
    static func sized(_ node: Data) -> Data {
        var n = node
        n.replaceSubrange(0..<4, with: Data.le(UInt32(node.count - 4)))
        return n
    }

    /// [ブロック長][0][チャンク長, 元の長さ, 0]… (最後のチャンクは長さだけ) + チャンク列。
    static func compressChunks(_ d: Data, chunk: Int) -> Data {
        let chunks = stride(from: 0, to: d.count, by: chunk).map { APLibTestEncoder.encode(d.subdata(in: $0..<min($0 + chunk, d.count))) }
        var table = Data()
        for (i, c) in chunks.enumerated() {
            table += Data.le(UInt32(c.count))
            if i < chunks.count - 1 { table += Data.le(UInt32(chunk)) + Data.le(UInt32(0)) }
        }
        return Data.le(UInt32(8 + table.count)) + Data.le(UInt32(0)) + table + chunks.reduce(Data(), +)
    }

    /// EVB はセクション先頭から 0xa0 に置く (見本 exe と同じ)。
    static func exe(_ files: [String: Data], layout: Layout = .standard, compressChunk: Int? = nil) -> Data {
        var out = peHeader(section: ".enigma1")
        let sec = out.count - 40
        out += Data(count: 0x200 - out.count)
        out += Data(repeating: 0xcc, count: 0xa0)
        append(files, to: &out, layout: layout, compressChunk: compressChunk)
        out.replaceSubrange((sec + 16)..<(sec + 24), with: Data.le(UInt32(out.count - 0x200)) + Data.le(UInt32(0x200)))
        return out
    }

    /// MZ + PE + セクション 1 つの見出し (セクション表の 40 バイトで終わる)。
    static func peHeader(section: String) -> Data {
        var out = Data("MZ".utf8)
        out += Data(count: 0x3a)
        out += Data.le(UInt32(0x40))
        out += Data("PE\0\0".utf8)
        out += Data.le(UInt16(0x14c))
        out += Data.le(UInt16(1))
        out += Data(count: 12)
        out += Data.le(UInt16(0xe0))
        out += Data.le(UInt16(0x102))
        out += Data(count: 0xe0)
        let name = Data(section.utf8)
        out += name
        out += Data(count: 40 - name.count)
        return out
    }

    /// 終端なし。
    static func utf16le(_ s: String) -> Data { s.utf16.reduce(into: Data()) { $0.le($1) } }
}

/// 貪欲法の aPLib 符号化。展開側の全経路を出す。
enum APLibTestEncoder {
    static func encode(_ d: Data) -> Data { encodeCountingBranches(d).0 }

    static func encodeCountingBranches(_ d: Data) -> (Data, Set<String>) {
        let s = [UInt8](d)
        var out: [UInt8] = []
        var used = Set<String>()
        var tagPos = 0, bits = 0
        func bit(_ b: Int) {
            if bits == 0 { tagPos = out.count; out.append(0); bits = 8 }
            bits -= 1
            if b != 0 { out[tagPos] |= UInt8(1 << bits) }
        }
        func gamma(_ v: Int) {
            precondition(v >= 2)
            let n = Int.bitWidth - v.leadingZeroBitCount
            for k in stride(from: n - 2, through: 0, by: -1) {
                bit((v >> k) & 1)
                bit(k > 0 ? 1 : 0)
            }
        }
        // 候補は近く (1...64) と、3 バイトの並びが直前に現れた位置。
        var last: [Int: Int] = [:]
        func key(_ j: Int) -> Int? { j + 2 < s.count ? Int(s[j]) << 16 | Int(s[j + 1]) << 8 | Int(s[j + 2]) : nil }
        out.append(s[0])
        if let k = key(0) { last[k] = 0 }
        var i = 1, lwm = false, r0 = 0
        while i < s.count {
            var cands = Array(1...min(i, 64))
            if let k = key(i), let j = last[k], i - j <= 40000 { cands.append(i - j) }
            if r0 > 0 && r0 <= i { cands.append(r0) }
            var bestLen = 0, bestOffs = 0
            for offs in cands {
                var l = 0
                while i + l < s.count, s[i + l] == s[i + l - offs], l < 1000 { l += 1 }
                if l > bestLen || (l == bestLen && offs == r0 && l > 0) { bestLen = l; bestOffs = offs }
            }
            let adj = (bestOffs >= 32000 ? 1 : 0) + (bestOffs >= 1280 ? 1 : 0) + (bestOffs < 128 ? 2 : 0)
            let start = i
            if !lwm && bestOffs == r0 && bestLen >= 2 {
                used.insert("10-rep")
                bit(1); bit(0); gamma(2); gamma(bestLen)
                i += bestLen; lwm = true
            } else if bestLen - adj >= 2 {
                used.insert(lwm ? "10-afterMatch" : "10")
                if bestOffs >= 32000 { used.insert("10-offs>=32000") } else if bestOffs >= 1280 { used.insert("10-offs>=1280") }
                bit(1); bit(0); gamma((bestOffs >> 8) + (lwm ? 2 : 3)); out.append(UInt8(bestOffs & 0xff)); gamma(bestLen - adj)
                i += bestLen; r0 = bestOffs; lwm = true
            } else if bestLen >= 2 && bestOffs < 128 {
                used.insert("110")
                let l = min(bestLen, 3)
                bit(1); bit(1); bit(0); out.append(UInt8(bestOffs << 1 | (l - 2)))
                i += l; r0 = bestOffs; lwm = true
            } else if s[i] == 0 || (bestLen >= 1 && bestOffs < 16) {
                used.insert(s[i] == 0 ? "111-zero" : "111")
                bit(1); bit(1); bit(1)
                let o = s[i] == 0 ? 0 : bestOffs
                for k in stride(from: 3, through: 0, by: -1) { bit((o >> k) & 1) }
                i += 1; lwm = false
            } else {
                used.insert("literal")
                bit(0); out.append(s[i])
                i += 1; lwm = false
            }
            for j in start..<i { if let k = key(j) { last[k] = j } }
        }
        bit(1); bit(1); bit(0); out.append(0)
        return (Data(out), used)
    }

    /// 参照実装の Python aplib にも同じものを渡す。
    static func samples() -> [Data] {
        var x: UInt32 = 12345
        func rand(_ n: Int) -> [UInt8] { (0..<n).map { _ in x = x &* 1103515245 &+ 12345; return UInt8(x >> 24) } }
        let base = rand(50)
        var rep = base + base
        rep[60] ^= 0xff                                     // 一致 → リテラル → 同じオフセットの一致 (再利用)
        let block = rand(200)
        let far = block + rand(33000) + block               // オフセット ≥ 32000
        let mid = block + rand(2000) + block                // オフセット ≥ 1280
        let pattern: [UInt8] = (0..<5000).map { (i: Int) -> UInt8 in UInt8((i / 7 + i % 5) & 0xff) }
        return [Data([7]), Data(repeating: 0, count: 5000), Data(rand(3000)), Data(pattern), Data(rep), Data(far), Data(mid),
                GameFileSystemContract.binary]
    }
}

@Suite struct EnigmaVBTests {
    /// 一時フォルダは返るときに消えるが、FS は開いたファイルを持ち続けるので読める。
    static func open(_ exe: Data) throws -> EnigmaVBFS {
        let tmp = TempDir()
        let url = tmp.write("Game.exe", exe)
        return try withExtendedLifetime(tmp) {
            try EnigmaVBFS(url: url, magicOffset: try #require(try EnigmaVBFS.locateMagic(in: url)))
        }
    }

    @Test func contractStandard() async throws {
        try await GameFileSystemContract.check { try Self.open(EVBWriter.exe($0)) }
    }

    @Test func contractLegacy() async throws {
        try await GameFileSystemContract.check { try Self.open(EVBWriter.exe($0, layout: .legacy)) }
    }

    @Test func contractCompressed() async throws {
        try await GameFileSystemContract.check { try Self.open(EVBWriter.exe($0, compressChunk: 1000)) }
    }

    @Test func aplibRoundTrip() throws {
        var used = Set<String>()
        for d in APLibTestEncoder.samples() {
            let (enc, u) = APLibTestEncoder.encodeCountingBranches(d)
            used.formUnion(u)
            var out: [UInt8] = []
            try APLib.decompress(enc, into: &out, limit: d.count)
            #expect(Data(out) == d)
        }
        #expect(used == ["literal", "111", "111-zero", "110", "10", "10-afterMatch", "10-rep", "10-offs>=1280", "10-offs>=32000"],
                "展開側の全経路を通す")
    }

    /// 巨大な展開を宣言したエントリは確保せずに corrupt。
    @Test func decompressionBomb() throws {
        func patched(_ size: UInt32) throws -> EnigmaVBFS {
            var exe = EVBWriter.exe(GameFileSystemContract.fixture, compressChunk: 1000)
            // index.html の file ノード: 名前 + 00 00 + type(2) の後ろ +2 が元サイズ
            let name = EVBWriter.utf16le("index.html") + Data([0, 0, 2])
            let r = try #require(exe.firstRange(of: name))
            exe.replaceSubrange((r.upperBound + 2)..<(r.upperBound + 6), with: Data.le(size))
            return try Self.open(exe)
        }
        let p = VirtualPath("/www/index.html")!
        #expect(throws: GameFSError.self, "チャンク 1 つで 100MB") { try patched(100_000_000).contents(at: p) }
        #expect(throws: GameFSError.self, "絶対上限 512MB 超") { try patched(4_000_000_000).contents(at: p) }
        #expect(throws: GameFSError.self, "元サイズの不一致") { try patched(14).contents(at: p) }
        #expect(try patched(13).contents(at: p) == Data("<html></html>".utf8))
    }

    @Test func corruptTablesThrow() throws {
        var exe = EVBWriter.exe(GameFileSystemContract.fixture)
        // ファイル表の名前に区切り文字を入れる (ルート外への脱出を拒否する)
        let r = try #require(exe.firstRange(of: EVBWriter.utf16le("index")))
        exe[r.lowerBound] = UInt8(ascii: "/")
        #expect(throws: GameFSError.self) { try Self.open(exe) }
        // 途中で切れた exe
        let cut = EVBWriter.exe(GameFileSystemContract.fixture)
        #expect(throws: GameFSError.self) { try Self.open(cut.prefix(cut.count - 100)) }
    }

    @Test func openerFindsOnlyEVB() throws {
        let tmp = TempDir()
        let dir = tmp.url
        tmp.write("Game.EXE", EVBWriter.exe(GameFileSystemContract.fixture))
        // exe 末尾 zip (NW.js 形式) と、目印のない exe・exe 以外のファイル
        var nw = EVBWriter.peHeader(section: ".text")
        nw += Data("PK\u{3}\u{4}EVB\0".utf8)
        nw += Data(count: 100)
        nw += Data("PK\u{5}\u{6}".utf8)
        nw += Data(count: 18)
        try nw.write(to: dir.appending(path: "nw.exe"))
        try Data("EVB\0".utf8).write(to: dir.appending(path: "notes.exe"))
        try EVBWriter.exe(["/a.txt": Data("x".utf8)]).write(to: dir.appending(path: "Game.dat"))
        try FileManager.default.createDirectory(at: dir.appending(path: "Data.exe"), withIntermediateDirectories: true)

        let pkgs = try EnigmaVBOpener().open(folder: dir)
        #expect(pkgs.count == 1)
        let p = try #require(pkgs.first)
        #expect(p.kind == .enigmaVirtualBox)
        #expect(p.source.lastPathComponent == "Game.EXE")
        #expect(p.hostDirectory == dir)
        #expect(try String(decoding: p.fs.contents(at: "/www/index.html"), as: UTF8.self) == "<html></html>")
        #expect(try EnigmaVBOpener().open(folder: dir.appending(path: "none")).isEmpty, "存在しないフォルダは該当なし")
    }

    /// `HATOBA_EVB_SAMPLES=<evbunpack>/tests` のときだけ動く (evbunpack 同梱の実 EVB exe)。
    @Test(.enabled(if: ProcessInfo.processInfo.environment["HATOBA_EVB_SAMPLES"] != nil))
    func evbunpackSamples() throws {
        let dir = URL(filePath: ProcessInfo.processInfo.environment["HATOBA_EVB_SAMPLES"]!)
        let pkgs = try EnigmaVBOpener().open(folder: dir)
        #expect(pkgs.count == 10, "packed の 10 本だけが開ける (元の PackerTestApp.exe 2 本は対象外)")
        for p in pkgs {
            #expect(try p.fs.list(.root) == ["README.txt"], "\(p.source.lastPathComponent)")
            #expect(try p.fs.contents(at: "/readme.TXT") == Data("Reading from EVB!".utf8), "\(p.source.lastPathComponent)")
            #expect(try p.fs.read(VirtualPath("/README.txt")!, range: 8..<12) == Data("from".utf8))
        }
    }
}
