import Foundation
import HatobaKit
import HatobaWeb
import OSLog

private let log = Logger(subsystem: SettingsKey.subsystem, category: "preflight")

@MainActor
enum GameStarter {
    enum Failure: LocalizedError {
        case blocked([PreflightIssue])
        var errorDescription: String? {
            switch self {
            case .blocked(let issues): issues.map(GameStarter.message).joined(separator: "\n")
            }
        }
    }

    nonisolated static let launcher = GameLauncher(locator: GameLocator(openers: .standard), engines: .standard)

    /// 警告を `confirm` に渡し、取りやめなら `CancellationError` を投げる。
    static func start(_ dir: URL, confirm: (String) async -> Bool) async throws -> (WebGame, [String]) {
        let support = URL.applicationSupportDirectory   // サンドボックスのコンテナ内なのでアプリ専用
        var (game, issues) = try await inspect(dir)
        let context = LaunchContext(appSupportDirectory: support,
                                    allowsFileRewrite: UserDefaults.standard.bool(forKey: SettingsKey.allowsFileRewrite))
        var notes: [String] = []
        do {
            if try await applyPending(game, context) { (game, issues) = try await inspect(dir) }
        } catch {
            // 待機中のものは次の起動で再試行する
            log.error("can't replace the game file: \(error, privacy: .public)")
            notes.append(String(localized: "The game's update could not be applied. Hatoba will try again next time.") + "\n" + error.localizedDescription)
        }
        let report = issues.map { "\($0.severity.rawValue) \($0.id) \($0.details.joined(separator: ", "))" }
        for line in report { log.notice("\(line, privacy: .public)") }
        let blocking = issues.filter { $0.severity == .blocking }
        if !blocking.isEmpty { throw Failure.blocked(blocking) }
        let warnings = issues.filter { $0.severity == .warning }.map(message) + notes
        if !warnings.isEmpty, await !confirm(warnings.joined(separator: "\n\n")) { throw CancellationError() }
        let plan = try await makePlan(game, context)
        var language: String?
        if TranslationModel.shared.isActive {
            language = await detectLanguage(plan)
            log.notice("game language: \(language ?? "unknown", privacy: .public)")
        }
        return (try WebGame(plan: plan, backup: FileSaveBackup(appSupportDirectory: support), isInspectable: SettingsKey.isDeveloper(),
                            translation: TranslationModel.shared.gameTranslation(language: language),
                            upscale: Upscale.game, retina: Upscale.retina), report)
    }

    /// ネットワークドライブでは遅いのでメインの外で読む。
    @concurrent
    nonisolated private static func inspect(_ dir: URL) async throws -> (ResolvedGame, [PreflightIssue]) {
        let game = try launcher.resolve(folder: dir)
        return (game, game.preflight())
    }

    @concurrent
    nonisolated private static func applyPending(_ game: ResolvedGame, _ context: LaunchContext) async throws -> Bool {
        try game.applyPendingReplacement(context: context)
    }

    @concurrent
    nonisolated private static func makePlan(_ game: ResolvedGame, _ context: LaunchContext) async throws -> LaunchPlan {
        try game.makeLaunchPlan(context: context)
    }

    /// ゲームの言語。ネットワークドライブでは遅いのでメインの外で読む。
    @concurrent
    nonisolated private static func detectLanguage(_ plan: LaunchPlan) async -> String? {
        GameLanguage.detect(plan)
    }

    nonisolated static func message(_ issue: PreflightIssue) -> String {
        let text = switch issue.id {
        case "missing-file": String(localized: "Some files the game needs are missing. Extract the game again from the original zip file:")
        case "missing-plugin": String(localized: "Some enabled plugins are missing. The game may not work correctly:")
        case "unknown-core-version": String(localized: "The engine version could not be identified. The game may not work correctly:")
        case "child-process": String(localized: "These plugins try to run external commands. Hatoba always blocks them:")
        case "save-not-writable": String(localized: "Hatoba can't write to the save folder. Saving will fail:")
        default: issue.id
        }
        return issue.details.isEmpty ? text : text + "\n" + issue.details.joined(separator: "\n")
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case LaunchError.noGameFound:
            String(localized: "No game was found in this folder.")
        case LaunchError.invalidPackage(let s):
            String(localized: "The game files are damaged or unsupported.") + "\n" + s
        default:
            error.localizedDescription
        }
    }
}
