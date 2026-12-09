import Foundation
import Testing
@testable import HatobaKit
import HatobaTestSupport

@Suite struct EntryFormTests {
    let launcher = GameLauncher(locator: GameLocator(openers: .standard), engines: .standard)

    private func write(_ files: [String: String], under dir: URL) throws {
        for (p, text) in files {
            let u = dir.appending(path: String(p.dropFirst()))
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: u)
        }
    }

    @Test(arguments: ["", "Game", "作品名/Game"])
    func gameFolderAtDepth(_ rel: String) throws {
        let top = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: top) }
        try write(["/readme.txt": "", "/launcher.exe": ""], under: top)
        let game = top.appending(path: rel)
        try write(Fixture.mvWww(), under: game)

        let g = try launcher.resolve(folder: top)
        #expect(g.engineName == "mv")
        #expect(g.package.source.pathComponents == game.pathComponents)
        let plan = try g.makeLaunchPlan(context: LaunchContext(appSupportDirectory: top))
        #expect(plan.writePolicy.resolve(VirtualPath("/www/save/file1.rpgsave")!)?.url.path(percentEncoded: false)
            == game.appending(path: "www/save/file1.rpgsave").path(percentEncoded: false))
        #expect(plan.profile.process.execPath == "/Game.exe")
    }

    /// 親 (package.json がある) から開いたのと同じになる。
    @Test func wwwSpecified() throws {
        let top = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: top) }
        try write(Fixture.mvWww(), under: top)
        let expectedSave = top.appending(path: "www/save/file1.rpgsave").path(percentEncoded: false)

        for folder in [top, top.appending(path: "www")] {
            let plan = try launcher.resolve(folder: folder).makeLaunchPlan(context: LaunchContext(appSupportDirectory: top))
            #expect(plan.profile.entry == VirtualPath("/www/index.html"))
            #expect(plan.writePolicy.resolve(VirtualPath("/www/save/file1.rpgsave")!)?.url.path(percentEncoded: false) == expectedSave)
        }
    }

    /// gameID は実パスから作る。
    @Test func linkedFolderOpensAtRealPath() throws {
        let top = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: top) }
        let real = top.appending(path: "real")
        try write(Fixture.mvWww(), under: real)
        let link = top.appending(path: "link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        // /var を通るパス (/var → /private/var) からでも同じになる
        let viaVar = URL(filePath: link.path(percentEncoded: false).replacingOccurrences(of: "/private/var/", with: "/var/"))
        for folder in [link, viaVar] {
            let g = try launcher.resolve(folder: folder)
            #expect(g.engineName == "mv")
            #expect(g.package.source.pathComponents == real.pathComponents)
        }
    }

    /// 浅い段で誤検出すると下の段の MZ に届かない。
    @Test func shallowLauncherDoesNotHideGame() throws {
        let top = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: top) }
        try write(["/Setup.exe": "", "/Game.ini": "", "/data/readme.txt": "", "/engine/x.txt": ""], under: top)
        try write(Fixture.mz(), under: top.appending(path: "本編"))
        #expect(try launcher.resolve(folder: top).engineName == "mz")
    }
}

/// 書き換え許可: 素のフォルダは退避して元を書き換え、梱包形式は次の起動でパッケージを入れ替える。
@Suite struct FileRewriteTests {
    @Test func folderIsRewrittenWithBackup() throws {
        let top = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: top) }
        for (p, t) in Fixture.mvWww() {
            let u = top.appending(path: String(p.dropFirst()))
            try FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(t.utf8).write(to: u)
        }
        let g = try GameLauncher(locator: GameLocator(openers: .standard), engines: .standard).resolve(folder: top)
        let plan = try g.makeLaunchPlan(context: LaunchContext(appSupportDirectory: top.appending(path: "support"), allowsFileRewrite: true))
        let backup = RecordingBackup()
        let b = FSBridge(fs: plan.fs, policy: plan.writePolicy, backup: backup, gameID: plan.gameID)
        #expect(b.handle(op: "write", query: ["p": "/www/js/main.js"], body: Data("x".utf8)).status == 200)
        #expect(try String(contentsOf: top.appending(path: "www/js/main.js"), encoding: .utf8) == "x")
        #expect(b.handle(op: "read", query: ["p": "/www/js/main.js"], body: Data()).body == Data("x".utf8))
        #expect(b.handle(op: "write", query: ["p": "/www/js/new.js"], body: Data("n".utf8)).status == 200)
        #expect(b.handle(op: "read", query: ["p": "/www/js/new.js"], body: Data()).body == Data("n".utf8))
        #expect(backup.calls == ["/www/js/main.js"], "上書きの前だけ退避する")
    }

    @Test func packageFileIsReplacedOnNextLaunch() throws {
        let host = try Fixture.tempDir()
        defer { try? FileManager.default.removeItem(at: host) }
        let exe = host.appending(path: "Evening.exe"), support = host.appending(path: "support")
        try Data("old".utf8).write(to: exe)
        let g = try #require(EngineRegistry.standard.resolve([Fixture.package(Fixture.mz(), kind: .zip, source: exe, host: host)]))
        let off = LaunchContext(appSupportDirectory: support), on = LaunchContext(appSupportDirectory: support, allowsFileRewrite: true)

        // 許可していなければ上書き領域へ入り、入れ替えない
        let p0 = try g.makeLaunchPlan(context: off)
        #expect(FSBridge(fs: p0.fs, policy: p0.writePolicy, backup: NoSaveBackup(), gameID: p0.gameID)
            .handle(op: "write", query: ["p": "/Evening.exe"], body: Data("new".utf8)).status == 200)
        #expect(try g.applyPendingReplacement(context: on) == false)

        let plan = try g.makeLaunchPlan(context: on)
        let b = FSBridge(fs: plan.fs, policy: plan.writePolicy, backup: NoSaveBackup(), gameID: plan.gameID)
        #expect(b.handle(op: "write", query: ["p": "/Evening.exe.tmp"], body: Data("new".utf8)).status == 200)
        #expect(b.handle(op: "rename", query: ["p": "/Evening.exe.tmp", "to": "/Evening.exe"], body: Data()).status == 200)
        #expect(try String(contentsOf: exe, encoding: .utf8) == "old", "遊んでいる間は入れ替えない")
        #expect(try g.applyPendingReplacement(context: off) == false, "許可を外したら入れ替えない")
        #expect(try g.applyPendingReplacement(context: on))
        #expect(try String(contentsOf: exe, encoding: .utf8) == "new")
        let saved = try FileManager.default.contentsOfDirectory(at: support.appending(path: "Backups/\(g.gameID)"), includingPropertiesForKeys: nil)
        #expect(saved.count == 1 && (try? String(contentsOf: saved[0], encoding: .utf8)) == "old")
        #expect(try g.applyPendingReplacement(context: on) == false, "入れ替えたら待機は消える")
        #expect(FileManager.default.fileExists(atPath: host.appending(path: ".hatoba-new-Evening.exe").path(percentEncoded: false)) == false)
    }
}
