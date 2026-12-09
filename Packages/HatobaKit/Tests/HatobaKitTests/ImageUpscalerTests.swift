import CoreGraphics
import CryptoKit
import Foundation
@testable import HatobaKit
import ImageIO
import Testing
import UniformTypeIdentifiers

struct ImageUpscalerTests {
    private func png(width: Int, height: Int, background: CGFloat = 0) throws -> Data {
        let ctx = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: background))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(red: 0.9, green: 0.4, blue: 0.2, alpha: 1))
        ctx.fillEllipse(in: CGRect(x: 4, y: 4, width: width - 8, height: height - 8))
        let data = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, try #require(ctx.makeImage()), nil)
        #expect(CGImageDestinationFinalize(dest))
        return data as Data
    }

    private func size(_ png: Data?) -> [Int] {
        guard let png, let s = CGImageSourceCreateWithData(png as CFData, nil),
              let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return [] }
        return [i.width, i.height]
    }

    /// 2 倍の PNG を返し、ファイルに覚えて 2 回目はそれを返す。同時に頼まれても 1 回だけ書く。
    @Test func upscalesAndCaches() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "hatoba-up-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let up = ImageUpscaler(directory: dir)
        let input = try png(width: 300, height: 220, background: 1)
        async let a = up.upscale(png: input, gameID: "g1")
        async let b = up.upscale(png: input, gameID: "g1")
        let (ra, rb) = await (a, b)
        #expect(size(ra) == [600, 440] && ra == rb)
        func pngs() throws -> [String] { try FileManager.default.subpathsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".png") }.sorted() }
        let name = "g1/noise0/" + "\(Insecure.SHA1.hash(data: input).map { String(format: "%02x", $0) }.joined()).png"
        #expect(try pngs() == [name])
        func modified() throws -> Date? { try dir.appending(path: name).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
        let written = try modified()
        #expect(await up.upscale(png: input, gameID: "g1") == ra)
        #expect(try modified() == written, "2 回目はファイルから (書き直さない)")
        #expect(await up.upscale(png: Data("not a png".utf8), gameID: "g1") == nil)
        // ノイズ除去の強さを変えると、別に作って別に覚える
        let none = await up.upscale(png: input, gameID: "g1", noise: -1)
        #expect(try size(none) == [600, 440] && none != ra && pngs().count == 2)
        #expect(up.cacheSize() > 0)
        try up.clearCache()
        #expect(up.cacheSize() == 0)
    }

    /// 幅か高さが 8192 を超える画像は展開しない。
    @Test func refusesHugeImages() throws {
        let wide = try png(width: 9000, height: 10)
        #expect(wide.count < 10_000 && CGImage.decode(wide) == nil)
        #expect(CGImage.decode(try png(width: 8192, height: 10)) != nil)
    }

    /// 透明を除くときは、透明のある画像だけ断る。
    @Test func skipsTransparentWhenAsked() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "hatoba-up-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let up = ImageUpscaler(directory: dir)
        #expect(await up.upscale(png: try png(width: 60, height: 40), gameID: "g", transparent: false) == nil)
        #expect(size(await up.upscale(png: try png(width: 60, height: 40, background: 1), gameID: "g", transparent: false)) == [120, 80])
        #expect(size(await up.upscale(png: try png(width: 60, height: 40), gameID: "g")) == [120, 80])
    }
}
