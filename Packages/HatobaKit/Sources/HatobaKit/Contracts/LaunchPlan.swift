import Foundation

public struct LaunchPlan: Sendable {
    /// URL のホスト名にも使うので英小文字・数字のみ。ゲームのフォルダの実パスから作る。
    public var gameID: String
    public var title: String
    /// ルートはアプリルート。
    package var fs: any GameFileSystem
    package var writePolicy: WritePolicy
    package var profile: WebRuntimeProfile
    public var source: URL

    static func makeGameID(for source: URL) -> String {
        String(StableHash.hex(source.standardizedFileURL.path(percentEncoded: false)).prefix(16))
    }
}

/// 規則は前から順に照合し、一致しない書き込みは拒否する (`EROFS`)。SaveBackup は呼び出し側が通す。
package struct WritePolicy: Sendable, Equatable {
    enum Scope: Sendable, Equatable {
        /// MV/MZ の save/**
        case subtree
        /// TyranoScript の /*.sav
        case directChildren(extensions: Set<String>)
    }

    struct Rule: Sendable, Equatable {
        var virtualPrefix: VirtualPath
        var scope: Scope
        var realDirectory: URL
        /// 上書き・削除の前に SaveBackup を通す (セーブだけ。上書き領域は通さない)。
        var backsUp = true
        /// 元の FS にもあるパスで書き込み先を優先して読む (`false` だとゲームが自分のファイルを書き換えても効かない)。
        var shadowsBase = true

        func realURL(for path: VirtualPath) -> URL? {
            guard let rel = path.relative(to: virtualPrefix), !rel.isRoot else {
                // プレフィックス自体 (ディレクトリ) は subtree のときだけ対応先を返す
                return path == virtualPrefix && scope == .subtree ? realDirectory : nil
            }
            switch scope {
            case .subtree:
                break
            case .directChildren(let exts):
                guard rel.components.count == 1, exts.contains(rel.pathExtension) else { return nil }
            }
            return rel.components.reduce(realDirectory) { $0.appending(path: $1, directoryHint: .notDirectory) }
        }
    }

    var rules: [Rule]

    /// 元のフォルダは変えず、セーブの外への書き込みをコンテナ内のゲームごとのフォルダで受ける (Windows ではゲームフォルダに書けるため)。
    static func overlayRule(appSupportDirectory: URL, gameID: String) -> Rule {
        Rule(virtualPrefix: .root, scope: .subtree,
             realDirectory: appSupportDirectory.appending(path: "Overlays/\(gameID)", directoryHint: .isDirectory),
             backsUp: false, shadowsBase: false)
    }
}
