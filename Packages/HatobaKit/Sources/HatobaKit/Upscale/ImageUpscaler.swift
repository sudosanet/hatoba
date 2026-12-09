import CryptoKit
import Foundation
import ImageIO
import OSLog
import UniformTypeIdentifiers
import Waifu2x

nonisolated private let log = Logger(subsystem: "net.sudosan.hatoba", category: "upscale")

/// 1 つのゲームでの拡大のしかた (開いたときに決まり、遊んでいる間は変えない)。
public struct GameUpscale: Sendable {
    /// 拡大する画像の種類 (bridge.md §9)。
    public enum Kind: String, CaseIterable, Sendable, Codable {
        /// MV/MZ の img/pictures
        case pictures
        /// MV/MZ の img/titles1・titles2
        case titles
        /// MV/MZ の img/parallaxes・battlebacks1・battlebacks2、Tyrano の data/bgimage
        case backgrounds
        /// MV/MZ の img/enemies・sv_enemies
        case enemies
        /// Tyrano の data/fgimage (立ち絵)
        case characters
    }

    public let upscaler: ImageUpscaler
    /// ノイズ除去の強さ。-1 はなし、0〜3 は弱い順。
    public var noise: Int
    /// 透明なところがある画像も拡大する。
    public var transparent: Bool
    public var kinds: Set<Kind>
    /// MV/MZ で、拡大が終わるまで (長くても ``waitLimit`` 秒) 画像を出さずに待つ。
    public var wait: Bool
    public static let waitLimit = 1.0

    public init(upscaler: ImageUpscaler, noise: Int = 0, transparent: Bool = true, kinds: Set<Kind> = Set(Kind.allCases), wait: Bool = false) {
        (self.upscaler, self.noise, self.transparent, self.kinds, self.wait) = (upscaler, noise, transparent, kinds, wait)
    }
}

/// ゲームの画像を waifu2x (Neural Engine) で 2 倍にする (試験的)。結果は画像ごとにファイルで覚える。
/// ponytail: キャッシュは設定で消すまで増える。上限が要るなら古いものから消す
public actor ImageUpscaler {
    private let directory: URL
    private let modelDirectory: URL
    private var models: [Waifu2x.Noise: Task<Waifu2x, any Error>] = [:]
    private var running: [String: Task<Data?, Never>] = [:]
    /// 最後に頼んだ処理。1 枚ずつ順に処理する (Neural Engine とメモリを取り合わない)。
    private var last: Task<Data?, Never>?
    /// 待たせておく数の上限 (超えたら断る)。
    static let maxQueued = 32

    /// アプリに入れたモデル (swift-waifu2x-coreai 0.2.0 のリリースの zip の中身、5 つで約 5.5 MB)。
    public static let bundledModels = Bundle.module.url(forResource: "Waifu2xModels", withExtension: nil)!

    /// - Parameters:
    ///   - directory: キャッシュを置く場所 (`<directory>/<gameID>/<SHA-1>.png`)。
    ///   - models: モデルのフォルダ (`art-*.aimodel` が並ぶ)。
    public init(directory: URL, models: URL = bundledModels) {
        (self.directory, self.modelDirectory) = (directory, models)
    }

    /// キャッシュの大きさ (バイト)。
    public nonisolated func cacheSize() -> Int {
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey])
        return (files?.allObjects as? [URL] ?? []).reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0) }
    }

    public nonisolated func clearCache() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    /// 透明 (アルファが 255 でない画素) があるか。
    nonisolated static func hasTransparency(_ image: CGImage) -> Bool {
        if [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) { return false }
        let w = image.width, h = image.height
        var raw = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = raw.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn && stride(from: 3, to: raw.count, by: 4).contains { raw[$0] < 255 }
    }

    /// 2 倍にした PNG を返す。読めない画像、モデルが使えないとき、`transparent` が偽で透明があるとき、待ちが多いときは nil。
    /// 同じ画像を同時に頼まれたら 1 回だけ処理する。呼んだ側が取りやめると、まだ始まっていなければ処理しない。
    /// - Parameter noise: ノイズ除去の強さ (-1 はなし、0〜3)。
    public func upscale(png: Data, gameID: String, noise: Int = 0, transparent: Bool = true) async -> Data? {
        let level = Waifu2x.Noise.allCases[min(max(noise, -1), 3) + 1]
        guard let image = CGImage.decode(png) else { return nil }
        if !transparent, Self.hasTransparency(image) { return nil }
        let key = level.rawValue + "/" + StableHash.hex(Insecure.SHA1.hash(data: png))
        let file = directory.appending(path: gameID).appending(path: key + ".png")
        if let task = running[key], !task.isCancelled { return await Self.value(task) }   // 読み直したページは取りやめたものに乗らない
        if let cached = try? Data(contentsOf: file) { return cached }
        guard running.count < Self.maxQueued else { return nil }
        let model = models[level] ?? Task { [modelDirectory] in try await Waifu2x(modelDirectory: modelDirectory, noise: level) }
        models[level] = model
        let previous = last
        let task = Task<Data?, Never> {
            _ = await previous?.value
            if Task.isCancelled { return nil }
            let waifu2x: Waifu2x
            do { waifu2x = try await model.value } catch {
                log.error("can't load the upscale model: \(error, privacy: .public)")
                if models[level] == model { models[level] = nil }   // 次の要求で読み直す
                return nil
            }
            do {
                let out = try await waifu2x.upscale(image)
                let data = NSMutableData()
                guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
                CGImageDestinationAddImage(dest, out, nil)
                guard CGImageDestinationFinalize(dest) else { return nil }
                try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try? (data as Data).write(to: file, options: .atomic)
                return data as Data
            } catch {
                log.error("upscale failed: \(error, privacy: .public)")
                return nil
            }
        }
        running[key] = task
        last = task
        defer { if running[key] == task { running[key] = nil } }
        return await Self.value(task)
    }

    /// 待っている側が取りやめたら処理も取りやめる。
    /// ponytail: 同じ画像を同時に待つほかの要求も nil になる (取りやめはページを離れるか読み直したときなので困らない)
    private static func value(_ task: Task<Data?, Never>) async -> Data? {
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }
}
