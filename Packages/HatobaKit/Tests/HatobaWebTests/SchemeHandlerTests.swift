import Foundation
@testable import HatobaKit
import HatobaTestSupport
import Synchronization
import Testing
import WebKit
@testable import HatobaWeb

/// `events` は届いた順。
struct Reply {
    var events: [String] = []
    var response: HTTPURLResponse?
    var body = Data()
}

func request(_ url: String, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) -> URLRequest {
    var r = URLRequest(url: URL(string: url)!)
    r.httpMethod = method
    r.httpBody = body
    for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
    return r
}

final class ThreadRecordingFS: GameFileSystem {
    let base = InMemoryFileSystem(text: ["/index.html": "<html></html>", "/a.bin": "0123456789"])
    private let onMain = Mutex<[Bool]>([])
    var readsOnMain: [Bool] { onMain.withLock { $0 } }
    func stat(_ path: VirtualPath) -> FileStat? { base.stat(path) }
    func list(_ path: VirtualPath) throws(GameFSError) -> [String] { try base.list(path) }
    func read(_ path: VirtualPath, range: Range<UInt64>?) throws(GameFSError) -> Data {
        onMain.withLock { $0.append(Thread.isMainThread) }
        return try base.read(path, range: range)
    }
}

@Suite struct SchemeHandlerTests {
    let fs = ThreadRecordingFS()
    let tmp = FileManager.default.temporaryDirectory.appending(path: "hatoba-sh-\(UUID().uuidString)")

    func handler() -> SchemeHandler {
        let policy = WritePolicy(rules: [.init(virtualPrefix: VirtualPath("/save")!, scope: .subtree, realDirectory: tmp)])
        return SchemeHandler(router: BridgeRouter(gameID: "g1", fs: fs, writePolicy: policy, backup: NoSaveBackup()))
    }

    func run(_ h: SchemeHandler, _ r: URLRequest) async -> Reply {
        var out = Reply()
        do {
            for try await x in h.reply(for: r) {
                switch x {
                case .response(let resp): out.response = resp as? HTTPURLResponse; out.events.append("response")
                case .data(let d): out.body.append(d); out.events.append("data")
                @unknown default: out.events.append("?")
                }
            }
            out.events.append("finish")
        } catch {
            out.events.append("fail")
        }
        return out
    }

    @Test func servesOnceOffMain() async {
        let t = await run(handler(), request("hatoba://g1/index.html"))
        #expect(t.events == ["response", "data", "finish"])
        #expect(t.response?.statusCode == 200)
        #expect(t.response?.value(forHTTPHeaderField: "Content-Length") == "13")
        #expect(fs.readsOnMain == [false], "I/O はメインの外")
    }

    @Test func everyPathResponds() async {
        let h = handler()
        let urls = ["hatoba://g1/missing", "hatoba://other/index.html", "hatoba://g1/__fs/read?p=%2F..%2Fx",
                    "hatoba://g1/__fs/chmod?p=%2F", "hatoba://g1/__native/nope", "hatoba://g1/__native/hash?alg=x",
                    "hatoba://g1/__fs/write?p=%2Findex.html", "hatoba://g1/"]
        for u in urls {
            let t = await run(h, request(u))
            #expect(t.events == ["response", "data", "finish"], "\(u)")
        }
        // URL のない要求でも失敗を返す
        var r = URLRequest(url: URL(string: "x:")!)
        r.url = nil
        #expect(await run(h, r).events == ["fail"])
    }

    @Test func rangeAndPost() async throws {
        let h = handler()
        let t = await run(h, request("hatoba://g1/a.bin", headers: ["Range": "bytes=2-4"]))
        #expect(t.response?.statusCode == 206)
        #expect(t.body == Data("234".utf8))

        let w = await run(h, request("hatoba://g1/__fs/write?p=%2Fsave%2Fx.txt", method: "POST", body: Data("hello".utf8)))
        #expect(w.response?.statusCode == 200)
        #expect(try String(contentsOf: tmp.appending(path: "x.txt"), encoding: .utf8) == "hello")
        try? FileManager.default.removeItem(at: tmp)
    }

    @Test func mutatingRequiresPost() async {
        let h = handler()
        for u in ["hatoba://g1/__fs/write?p=%2Fsave%2Fx", "hatoba://g1/__fs/unlink?p=%2Fsave%2Fx", "hatoba://g1/__native/hash?alg=md5"] {
            let t = await run(h, request(u, method: "GET"))
            #expect(t.response?.value(forHTTPHeaderField: bridgeErrorHeader) == "EACCES", "GET \(u)")
        }
        let ok = await run(h, request("hatoba://g1/__fs/exists?p=%2Findex.html"))
        #expect(ok.body == Data("1".utf8))
    }
}
