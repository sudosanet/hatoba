import Foundation

/// 上書き・削除の前にコピーで退避する。`Backups/<gameID>/<仮想パスのフォルダ>/<日時>_<ファイル名>`。
public struct FileSaveBackup: SaveBackup {
    let directory: URL
    let generations: Int

    public init(appSupportDirectory: URL, generations: Int = 20) {
        self.directory = appSupportDirectory.appending(path: "Backups", directoryHint: .isDirectory)
        self.generations = max(1, generations)
    }

    /// ゲームの退避先のフォルダ。
    public func folder(gameID: String) -> URL { directory.appending(path: gameID, directoryHint: .isDirectory) }

    public func backup(_ file: URL, gameID: String, virtualPath: VirtualPath) throws {
        try backup(file, gameID: gameID, virtualPath: virtualPath, at: Date())
    }

    func backup(_ file: URL, gameID: String, virtualPath: VirtualPath, at date: Date) throws {
        let fm = FileManager.default
        guard gameID.wholeMatch(of: #/[a-z0-9]+/#) != nil else { throw GameFSError.outOfRoot("gameID: " + gameID) }
        guard !virtualPath.components.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." || $0.contains("/") || $0.contains("\0") })
        else { throw GameFSError.outOfRoot(virtualPath.string) }
        guard FileStat(disk: file)?.kind == .file, !virtualPath.isRoot else { return }
        let dir = virtualPath.parent.components.reduce(folder(gameID: gameID)) { $0.appending(path: $1, directoryHint: .isDirectory) }
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let name = virtualPath.name
        let stamp = Self.stamp(date)
        // 同じミリ秒なら連番。空いた番号は再利用しない (新しい退避が古い側に並ぶ)。
        let sameStamp = Self.generations(of: name, in: Self.names(in: dir))
            .map { $0.dropLast(name.count + 1) }.filter { $0.hasPrefix(stamp) }
        var n = sameStamp.compactMap { $0 == stamp ? 0 : Int($0.dropFirst(stamp.count + 1)) }.max().map { $0 + 1 } ?? 0
        func destination() -> URL {
            dir.appending(path: n == 0 ? "\(stamp)_\(name)" : "\(stamp)-\(String(format: "%03d", n))_\(name)")
        }
        var dest = destination()
        while (try? dest.checkResourceIsReachable()) == true { n += 1; dest = destination() }
        try fm.copyItem(at: file, to: dest)

        // 退避は済んでいるので、古い世代の削除に失敗しても throw しない。
        let old = Self.generations(of: name, in: Self.names(in: dir))
        for g in old.dropLast(generations) { try? fm.removeItem(at: dir.appending(path: g)) }
    }

    private static func names(in dir: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).map(\.lastPathComponent)
    }

    /// 古い順。日時は数字と `-` だけなので `a_file1` と `file1` の世代は混ざらない。
    static func generations(of name: String, in entries: [String]) -> [String] {
        entries.filter { e in
            guard e.hasSuffix("_" + name) else { return false }
            let stamp = e.dropLast(name.count + 1)
            return !stamp.isEmpty && stamp.allSatisfy { $0.isNumber || $0 == "-" }
        }.sorted { $0.dropLast(name.count + 1) < $1.dropLast(name.count + 1) }
    }

    /// 夏時間・タイムゾーン移動でも並びが単調になるよう UTC。
    static func stamp(_ date: Date) -> String {
        date.formatted(stampStyle)
    }

    private static let stampStyle = Date.VerbatimFormatStyle(
        format: "\(year: .defaultDigits)\(month: .twoDigits)\(day: .twoDigits)-\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased))\(minute: .twoDigits)\(second: .twoDigits)-\(secondFraction: .fractional(3))",
        timeZone: .gmt, calendar: Calendar(identifier: .gregorian))
}
