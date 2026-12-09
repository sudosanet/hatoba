import Foundation

/// 正規化済みの仮想パス。ルートより上には出られず、`\` は `/` として扱う (Unicode 正規化はしない)。
public struct VirtualPath: Hashable, Sendable, CustomStringConvertible {
    let components: [String]

    static let root = VirtualPath(components: [])

    init(components: [String]) {
        self.components = components
    }

    /// ルートの外を指すなら `nil`。
    package init?(_ raw: String) {
        var out: [String] = []
        for part in raw.replacing("\\", with: "/").split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..":
                guard !out.isEmpty else { return nil }
                out.removeLast()
            default:
                if part.contains("\0") { return nil }
                out.append(String(part))
            }
        }
        self.components = out
    }

    public var string: String { "/" + components.joined(separator: "/") }
    public var description: String { string }

    /// "a/b"。ルートは ""。
    var relativeString: String { components.joined(separator: "/") }

    var isRoot: Bool { components.isEmpty }
    var name: String { components.last ?? "" }
    var parent: VirtualPath { isRoot ? self : VirtualPath(components: Array(components.dropLast())) }

    /// 小文字、ドットなし。
    var pathExtension: String {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return "" }
        return name[name.index(after: dot)...].lowercased()
    }

    /// ルートの外を指すなら `nil`。
    func appending(_ relative: String) -> VirtualPath? {
        VirtualPath(string + "/" + relative)
    }

    func appending(component: String) -> VirtualPath {
        VirtualPath(components: components + [component])
    }

    /// `prefix` 自身も含む。
    func hasPrefix(_ prefix: VirtualPath) -> Bool {
        components.count >= prefix.components.count && Array(components.prefix(prefix.components.count)) == prefix.components
    }

    func relative(to prefix: VirtualPath) -> VirtualPath? {
        hasPrefix(prefix) ? VirtualPath(components: Array(components.dropFirst(prefix.components.count))) : nil
    }
}
