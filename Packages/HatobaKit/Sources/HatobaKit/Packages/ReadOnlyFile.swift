import Foundation
import System

public extension PackageOpenerRegistry {
    static var standard: PackageOpenerRegistry {
        PackageOpenerRegistry([DirectoryOpener(), ZipOpener(), AsarOpener(), EnigmaVBOpener()])
    }
}

/// pread で読むので複数スレッドから同時に読んでよい。
final class ReadOnlyFile: Sendable {
    let url: URL
    let size: UInt64
    private let fd: FileDescriptor

    init(_ url: URL) throws(GameFSError) {
        do {
            let fd = try FileDescriptor.open(url.path(percentEncoded: false), .readOnly, options: .closeOnExec)
            do { size = UInt64(try fd.seek(offset: 0, from: .end)) } catch { try? fd.close(); throw error }
            self.fd = fd
        } catch {
            throw .io("\(url.lastPathComponent): \(Self.message(error))")
        }
        self.url = url
    }

    deinit { try? fd.close() }

    func read(at offset: UInt64, count: Int) throws(GameFSError) -> Data {
        guard count > 0 else { return Data() }
        var data = Data(count: count)
        var done = 0
        do {
            try data.withUnsafeMutableBytes { buf in
                while done < count {   // EINTR は read が再試行する
                    let n = try fd.read(fromAbsoluteOffset: Int64(offset) + Int64(done), into: UnsafeMutableRawBufferPointer(rebasing: buf[done...]))
                    if n == 0 { break }
                    done += n
                }
            }
        } catch {
            throw .io("\(url.lastPathComponent): \(Self.message(error))")
        }
        // 末尾を超える読みはアーカイブのオフセットが壊れている。
        guard done == count else { throw .corrupt("\(url.lastPathComponent): read past end of file") }
        return data
    }

    private static func message(_ error: any Error) -> String {
        (error as? Errno)?.description ?? "\(error)"
    }

    /// `range` は `base` からの `length` バイトの中で切り詰める。`nil` は全体。
    func read(base: UInt64, length: UInt64, range: Range<UInt64>?) throws(GameFSError) -> Data {
        let lo = min(range?.lowerBound ?? 0, length), hi = min(range?.upperBound ?? length, length)
        return lo < hi ? try read(at: base + lo, count: Int(hi - lo)) : Data()
    }
}

extension Data {
    /// 範囲の確認は呼び出し側で行う。
    func readLE<T: FixedWidthInteger>(_: T.Type, at offset: Int) -> T {
        var v: T = 0
        for i in 0..<MemoryLayout<T>.size { v |= T(self[startIndex + offset + i]) << (8 * i) }
        return v
    }
}

/// `match` には小文字にした名前を渡す。
func regularFiles(in folder: URL, _ match: (String) -> Bool) -> [URL] {
    ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [])
        .filter { match($0.lastPathComponent.lowercased()) && FileStat(disk: $0)?.kind == .file }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
}

/// `PathIndex` で引く FS (zip / asar / EVB / メモリ) の stat・list。
package protocol IndexedFileSystem: GameFileSystem {
    associatedtype Entry: Sendable
    var index: PathIndex<Entry> { get }
    /// `nil` なら存在しないとみなす。
    func size(of entry: Entry, at canonical: VirtualPath) -> UInt64?
}

extension IndexedFileSystem {
    package func stat(_ path: VirtualPath) -> FileStat? {
        guard let (n, canonical) = index.lookup(path) else { return nil }
        guard !n.isDirectory, let e = n.entry else { return FileStat(kind: .directory, size: 0) }
        return size(of: e, at: canonical).map { FileStat(kind: .file, size: $0) }
    }

    package func list(_ path: VirtualPath) throws(GameFSError) -> [String] {
        guard let (n, _) = index.lookup(path) else { throw .notFound(path) }
        guard n.isDirectory else { throw .notADirectory(path) }
        return Set(n.children.keys.filter { $0 != ".DS_Store" }.map(NameMatching.normalize)).sorted()
    }

    package func fileEntry(_ path: VirtualPath) throws(GameFSError) -> (entry: Entry, canonical: VirtualPath) {
        guard let (n, canonical) = index.lookup(path) else { throw .notFound(path) }
        guard !n.isDirectory, let e = n.entry else { throw .isADirectory(path) }
        return (e, canonical)
    }
}

extension Data {
    /// 末尾超過は切り詰め、`nil` は全体。
    package func slice(_ range: Range<UInt64>?) -> Data {
        guard let r = range else { return self }
        let lo = Int(clamping: Swift.min(r.lowerBound, UInt64(count)))
        let hi = Int(clamping: Swift.min(r.upperBound, UInt64(count)))
        return lo < hi ? subdata(in: (startIndex + lo)..<(startIndex + hi)) : Data()
    }
}
