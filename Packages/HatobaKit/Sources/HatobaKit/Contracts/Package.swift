import Foundation

enum PackageKind: String, Sendable {
    case directory
    /// exe 末尾の zip / package.nw
    case zip
    case enigmaVirtualBox
    case asar
}

struct OpenedPackage: Sendable {
    var kind: PackageKind
    /// ルートはパッケージのルート (アプリルートとは限らない)。
    package var fs: any GameFileSystem
    var source: URL
    /// exe のあるフォルダ。`WritePolicy` の書き込み先はこの配下。
    var hostDirectory: URL
}

/// 目印ファイルとヘッダーだけ読み (アセットを走査しない)、フォルダを変更しない。壊れている場合だけ throw。
protocol PackageOpener: Sendable {
    var kind: PackageKind { get }
    /// 直下だけ見る (再帰しない)。
    func open(folder: URL) throws -> [OpenedPackage]
}

public struct PackageOpenerRegistry: Sendable {
    let openers: [any PackageOpener]

    init(_ openers: [any PackageOpener]) { self.openers = openers }

    /// 1 つが失敗しても他は続ける。
    func open(folder: URL) -> (packages: [OpenedPackage], failures: [(PackageKind, any Error)]) {
        var pkgs: [OpenedPackage] = []
        var fails: [(PackageKind, any Error)] = []
        for o in openers {
            do { pkgs += try o.open(folder: folder) } catch { fails.append((o.kind, error)) }
        }
        return (pkgs, fails)
    }
}
