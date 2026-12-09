import Foundation

/// JS 側へは `window.__hatoba` として渡る (bridge.md §6)。
public struct WebRuntimeProfile: Sendable, Equatable {
    /// アプリルート基準。
    public var entry: VirtualPath
    package var host: ShimHost
    package var process: ProcessEmulation
    /// package.json の内容。
    package var manifestJSON: String?
    /// `nw.App.dataPath` や `os.homedir()` に使う。
    package var saveDirectory: VirtualPath
    /// 解像度の通知が来るまでの仮の値。
    public var initialSize: PixelSize
}

package enum ShimHost: String, Sendable, Encodable {
    case nwjs
    case electron
}

/// `argv` は持たない (常に空。`test` 引数での起動を防ぐ)。
package struct ProcessEmulation: Sendable, Equatable {
    package var mainModule: String
    /// プラグインが cwd 基準で data/ を読むので "/" にする。
    package var cwd = "/"
    package var execPath = "/"
    package var platform = "darwin"
    package var env: [String: String] = [:]
}
