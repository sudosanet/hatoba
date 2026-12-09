import Foundation

/// 上書き・削除・rename の前にセーブをコンテナ内へ退避する。失敗したら throw し、FSBridge は書き込みを中止する。
public protocol SaveBackup: Sendable {
    func backup(_ file: URL, gameID: String, virtualPath: VirtualPath) throws
}
