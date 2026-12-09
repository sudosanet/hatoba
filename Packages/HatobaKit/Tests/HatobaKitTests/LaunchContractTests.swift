import Foundation
import Testing
@testable import HatobaKit
import HatobaTestSupport

// レジストリへの登録だけで検出から起動計画まで通ること。

/// フォルダ直下に `dummy.game` があればパッケージとして開く。
private struct DummyOpener: PackageOpener {
    var kind: PackageKind { .directory }
    func open(folder: URL) throws -> [OpenedPackage] {
        let marker = folder.appending(path: "dummy.game")
        guard let text = try? String(contentsOf: marker, encoding: .utf8) else { return [] }
        if text == "broken" { throw LaunchError.invalidPackage("broken") }
        let fs = InMemoryFileSystem(text: ["/dummy.game": text])
        return [OpenedPackage(kind: kind, fs: fs, source: marker, hostDirectory: folder)]
    }
}

private struct DummyEngine: GameEngine {
    func detect(_ package: OpenedPackage) -> Detection? {
        guard let d = try? package.fs.contents(at: "/dummy.game") else { return nil }
        return Detection(confidence: 90, title: String(decoding: d, as: UTF8.self))
    }
    func preflight(_ package: OpenedPackage, _ detection: Detection) -> [PreflightIssue] {
        [PreflightIssue(id: "dummy", severity: .info)]
    }
    func makeLaunchPlan(_ package: OpenedPackage, _ detection: Detection, context: LaunchContext) throws -> LaunchPlan {
        let profile = WebRuntimeProfile(entry: VirtualPath(components: ["dummy.game"]), host: .nwjs,
                                        process: ProcessEmulation(mainModule: "/dummy.game"), manifestJSON: nil,
                                        saveDirectory: .root, initialSize: PixelSize(width: 1, height: 1))
        return LaunchPlan(gameID: LaunchPlan.makeGameID(for: package.source), title: detection.title ?? "",
                          fs: package.fs, writePolicy: WritePolicy(rules: []), profile: profile, source: package.source)
    }
}

@Suite struct LaunchContractTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "hatoba-launch-" + UUID().uuidString)

    private func makeFolder(_ rel: String, marker: String) throws -> URL {
        let dir = root.appending(path: rel)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(marker.utf8).write(to: dir.appending(path: "dummy.game"))
        return dir
    }

    private var launcher: GameLauncher {
        GameLauncher(locator: GameLocator(openers: PackageOpenerRegistry([DummyOpener()])),
                     engines: EngineRegistry([DummyEngine()]))
    }

    @Test func registrationAloneLaunches() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try makeFolder("作品名/Game", marker: "My Game")   // 2 段下

        let game = try launcher.resolve(folder: root)
        #expect(game.engine is DummyEngine)
        #expect(game.preflight().map(\.id) == ["dummy"])

        let plan = try game.makeLaunchPlan(context: LaunchContext(appSupportDirectory: root))
        #expect(plan.title == "My Game")
        #expect(plan.gameID.count == 16)
        #expect(LaunchPlan.makeGameID(for: URL(filePath: "/games/MV")) == "97fae8dfc27f7ae4", "ゲームごとの設定のキーなので変えない")
    }

    /// どのフォルダでも受け付ける opener がいても、エンジンが検出できる段まで降りる。
    @Test func openerThatAcceptsEveryFolder() throws {
        struct AnyFolderOpener: PackageOpener {
            var kind: PackageKind { .directory }
            func open(folder: URL) throws -> [OpenedPackage] {
                let marker = folder.appending(path: "dummy.game")
                let files = (try? String(contentsOf: marker, encoding: .utf8)).map { ["/dummy.game": $0] } ?? [:]
                return [OpenedPackage(kind: kind, fs: InMemoryFileSystem(text: files), source: folder, hostDirectory: folder)]
            }
        }
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try makeFolder("作品名/Game", marker: "deep")
        let l = GameLauncher(locator: GameLocator(openers: PackageOpenerRegistry([AnyFolderOpener()])), engines: EngineRegistry([DummyEngine()]))
        #expect(try l.resolve(folder: root).detection.title == "deep")
    }

    @Test func locatorDepthAndFailures() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        _ = try makeFolder("a/b/c", marker: "too deep")
        #expect(throws: LaunchError.noGameFound) { try launcher.resolve(folder: root) }
        _ = try makeFolder("z", marker: "broken")
        #expect(throws: LaunchError.self) { try launcher.resolve(folder: root) }
        _ = try makeFolder("a", marker: "shallow")
        #expect(try launcher.resolve(folder: root).detection.title == "shallow", "浅い段を優先")
    }
}
