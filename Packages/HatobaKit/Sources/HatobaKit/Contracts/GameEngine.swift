import Foundation

/// ゲームの論理解像度。
public struct PixelSize: Hashable, Sendable, Codable {
    public var width: Int
    public var height: Int
}

struct Detection: Sendable {
    /// 0〜100。決定的な目印 = 90、状況証拠のみ = 50。
    var confidence: Int
    var version: String?
    var title: String?
    /// NW.js なら package.json の場所。
    var appRoot: VirtualPath = .root
    var resolutionHint: PixelSize?
}

/// `detect` は目印ファイルだけを読む。WebGame はエンジンを知らないので起動情報はすべて `LaunchPlan` に詰める。
protocol GameEngine: Sendable {
    func detect(_ package: OpenedPackage) -> Detection?
    func preflight(_ package: OpenedPackage, _ detection: Detection) -> [PreflightIssue]
    func makeLaunchPlan(_ package: OpenedPackage, _ detection: Detection, context: LaunchContext) throws -> LaunchPlan
}

extension GameEngine {
    func preflight(_ package: OpenedPackage, _ detection: Detection) -> [PreflightIssue] { [] }
}

public struct LaunchContext: Sendable {
    /// バックアップなどの書き込み先 (アプリのコンテナ内)。
    var appSupportDirectory: URL
    /// ユーザーがこのゲームに「ファイルの書き換えを許可」した。元のフォルダ (梱包形式ならパッケージのファイル丸ごと) を書き換える。
    var allowsFileRewrite: Bool

    public init(appSupportDirectory: URL, allowsFileRewrite: Bool = false) {
        self.appSupportDirectory = appSupportDirectory
        self.allowsFileRewrite = allowsFileRewrite
    }
}

public enum LaunchError: Error, Sendable, Equatable {
    case noGameFound
    case invalidPackage(String)
}

public struct PreflightIssue: Sendable, Equatable {
    public enum Severity: String, Sendable { case info, warning, blocking }

    public var id: String
    public var severity: Severity
    public var details: [String] = []
}

public struct ResolvedGame: Sendable {
    var package: OpenedPackage
    var engine: any GameEngine
    var detection: Detection
}

public struct EngineRegistry: Sendable {
    let engines: [any GameEngine]

    init(_ engines: [any GameEngine]) { self.engines = engines }

    /// 信頼度が最も高い組。同点はパッケージの並び順、次にエンジンの登録順。
    func resolve(_ packages: [OpenedPackage]) -> ResolvedGame? {
        var best: (ResolvedGame, rank: (Int, Int, Int))?
        for (pi, p) in packages.enumerated() {
            for (ei, e) in engines.enumerated() {
                guard let d = e.detect(p) else { continue }
                let rank = (d.confidence, -pi, -ei)
                if best == nil || rank > best!.rank {
                    best = (ResolvedGame(package: p, engine: e, detection: d), rank)
                }
            }
        }
        return best?.0
    }
}

public extension EngineRegistry {
    /// MV/MZ と TyranoScript だけ。ほかのエンジンは検出しない。
    static var standard: EngineRegistry {
        EngineRegistry([NWjsRPGMakerEngine.mv, NWjsRPGMakerEngine.mz, TyranoScriptEngine()])
    }
}
