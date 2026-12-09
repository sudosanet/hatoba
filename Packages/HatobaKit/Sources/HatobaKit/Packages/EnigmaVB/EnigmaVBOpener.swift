import Foundation

/// `.enigma1` セクションに `EVB\0` がある exe を開く。
struct EnigmaVBOpener: PackageOpener {
    var kind: PackageKind { .enigmaVirtualBox }

    func open(folder: URL) throws -> [OpenedPackage] {
        var out: [OpenedPackage] = []
        for exe in regularFiles(in: folder, { $0.hasSuffix(".exe") }) {
            do {
                guard let m = try EnigmaVBFS.locateMagic(in: exe) else { continue }
                let fs = try EnigmaVBFS(url: exe, magicOffset: m)
                out.append(OpenedPackage(kind: kind, fs: fs, source: exe, hostDirectory: folder))
            } catch .io {
                continue   // 読めない exe は該当なしとする
            }
        }
        return out
    }
}
