import Foundation
import Testing
@testable import HatobaKit
import HatobaTestSupport
@testable import HatobaWeb

/// `HATOBA_NETWORK_TESTS=1` のときだけ、本物のサーバー (api.github.com) で「許すと通る」も確かめる。
nonisolated private let online = ProcessInfo.processInfo.environment["HATOBA_NETWORK_TESTS"] == "1"

@Suite struct NetworkTests {
    /// fetch・XHR・画像・WebSocket の結果を 1 つの文字列にする。ゲームのファイル (hatoba:) は常に読める。
    static let probe = """
        const url = 'https://api.github.com/zen';
        const r = [];
        r.push(await fetch(url, { cache: 'no-store' }).then(x => 'fetch ' + x.status, () => 'fetch blocked'));
        r.push(await new Promise(res => { const x = new XMLHttpRequest(); x.open('GET', url); x.onload = () => res('xhr ' + x.status); x.onerror = () => res('xhr blocked'); x.send(); }));
        r.push(await new Promise(res => { const i = new Image(); i.onload = () => res('img ok'); i.onerror = () => res('img blocked'); i.src = 'https://github.githubassets.com/favicons/favicon.png?' + Math.random(); }));
        r.push(await new Promise(res => { const w = new WebSocket('wss://echo.websocket.org/'); w.onopen = () => { w.close(); res('ws open'); }; w.onerror = () => res('ws blocked'); setTimeout(() => res('ws timeout'), 8000); }));
        r.push(await fetch('data/System.json').then(x => 'game ' + x.status));
        return r.join(',');
        """

    @Test func blocksOutsideRequests() async throws {
        let (game, _) = try makeNetGame()
        defer { game.stop() }
        try await game.setAllowsNetwork(false)
        #expect(await waitUntil(10) { await pageLoaded(game) })
        let blocked = try await game.page.callJavaScript(Self.probe) as? String
        #expect(blocked == "fetch blocked,xhr blocked,img blocked,ws blocked,game 200")
        #expect(!game.allowsNetwork)
    }

    /// 遊んでいる途中で切り替えてもすぐ効く。
    @Test(.enabled(if: online)) func togglesWhilePlaying() async throws {
        let (game, _) = try makeNetGame()
        defer { game.stop() }
        #expect(await waitUntil(10) { await pageLoaded(game) })
        #expect(try await game.page.callJavaScript(Self.probe) as? String == "fetch 200,xhr 200,img ok,ws open,game 200")
        try await game.setAllowsNetwork(false)
        #expect(try await game.page.callJavaScript(Self.probe) as? String == "fetch blocked,xhr blocked,img blocked,ws blocked,game 200")
        try await game.setAllowsNetwork(true)
        #expect(try await game.page.callJavaScript(Self.probe) as? String == "fetch 200,xhr 200,img ok,ws open,game 200")
    }

    private func makeNetGame() throws -> (WebGame, MessageLog) {
        let tmp = FileManager.default.temporaryDirectory.appending(path: "hatoba-net-\(UUID().uuidString)")
        let manifest = #"{"main":"www/index.html"}"#
        return try makeGame(fs: InMemoryFileSystem(text: ["/package.json": manifest, "/www/index.html": "<html></html>", "/www/data/System.json": "{}"]),
                            entry: "/www/index.html", saveVirtual: "/www/save", saveReal: tmp, manifest: manifest)
    }
}
