import CoreGraphics
import Foundation
import ImageIO
import Vision

/// 画像の中の文字を Vision で (Mac の中だけで) 読む。
public enum ImageText {
    /// 読めた 1 行。座標は画像の画素 (左上が原点)。色は `rgba(r,g,b,a)`。
    public struct Line: Codable, Sendable, Equatable {
        public var x: Int, y: Int, w: Int, h: Int
        public var text: String
        /// 文字のまわりの色 (消すときに塗る)
        public var background: String
        public var color: String
        /// 元の文字の大きさ (px)。塗られた範囲の高さから出す
        public var size: Int
        /// 太字か (線の幅が文字の大きさの 13% より太い)
        public var bold: Bool
        /// 背景の枠の中で真ん中に置かれているか (ボタン)。違えば左揃え
        public var centered: Bool
        /// 訳文が長いときに広げてよい幅 (背景が続く長さまで。端に余白を残す)
        public var room: Int
    }

    /// まとめて訳す段落。`lines` は消す元の行、`text` は訳す文 (訳したあとは訳文)。
    public struct Block: Codable, Sendable, Equatable {
        public var lines: [Line]
        public var text: String
    }

    /// 左端・大きさ・色がそろい、上下に続く行を 1 つの段落にする (1 行ずつ訳すと文が切れるので)。
    public static func blocks(_ lines: [Line]) -> [Block] {
        var out: [Block] = []
        for l in lines.sorted(by: { ($0.y, $0.x) < ($1.y, $1.x) }) {
            if let i = out.lastIndex(where: { b in
                let p = b.lines.last!
                return !p.centered && !l.centered && abs(l.x - p.x) <= p.size && abs(l.size - p.size) <= p.size / 5 && near(l.color, p.color)
                    && l.y >= p.y + p.h / 2 && l.y - (p.y + p.h) <= p.size * 6 / 5
            }) {
                let cjk = l.text.unicodeScalars.contains { (0x3040...0x9FFF).contains($0.value) }
                out[i].lines.append(l)
                out[i].text += (cjk ? "" : " ") + l.text
            } else {
                out.append(Block(lines: [l], text: l.text))
            }
        }
        return out
    }

    static func translate(png: Data, gameID: String, target: String, with t: some GameTranslating) async -> [Block] {
        var out: [Block] = []
        for var b in blocks(await lines(png: png, target: target)) {
            let r = TranslationRequest(gameID: gameID, text: b.text, context: "Text in a game image, such as a button or a title", target: target, kind: .label)
            var last: String?
            do { for try await p in t.translate(r) { last = p } } catch { continue }
            guard let last, !last.isEmpty else { continue }
            b.text = last
            out.append(b)
        }
        return out
    }

    /// 訳す先の言語でない文字の行だけを返す。読めない画像は空。
    @concurrent
    public static func lines(png: Data, target: String) async -> [Line] {
        guard let image = CGImage.decode(png), let pixels = Pixels(image) else { return [] }
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = [Locale.Language(identifier: "ja-JP"), Locale.Language(identifier: "en-US")]
        guard let observations = try? await request.perform(on: image) else { return [] }
        let size = CGSize(width: image.width, height: image.height)
        return observations.compactMap { o in
            guard let c = o.topCandidates(1).first, c.confidence >= 0.5, needsTranslation(c.string, target: target) else { return nil }
            let r = o.boundingBox.toImageCoordinates(size, origin: .upperLeft).integral
            let box = r.intersection(CGRect(origin: .zero, size: size))
            guard box.width >= 4, box.height >= 4 else { return nil }
            let bg = pixels.ringMedian(box)
            let ink = pixels.ink(box, background: bg)
            // 枠の外にはみ出た塗り (L や g の先) も消すよう、塗られた行まで広げる
            let cover = box.union(CGRect(x: box.minX, y: CGFloat(ink.top), width: box.width, height: CGFloat(ink.height)))
            let size = Int((Double(ink.height) / inkRatio(c.string)).rounded())
            let m = pixels.margins(box, background: bg)
            let centered = abs(m.left - m.right) <= max(4, (m.left + m.right) / 5)
            return Line(x: Int(cover.minX), y: Int(cover.minY), w: Int(cover.width), h: Int(cover.height), text: c.string,
                        background: css(bg), color: css(pixels.inkMedian(box, background: bg)), size: max(size, 8),
                        bold: (Double(ink.stroke) - 0.5) / Double(max(size, 8)) > 0.13,
                        centered: centered, room: max(0, min(centered ? min(m.left, m.right) - size / 2 : m.right - m.left, Int(box.width))))
        }
    }

    /// ponytail: 文字の種類だけで決め、ほかの言語のゲームの画像は訳さない。必要なら言語判定を足す。
    static func needsTranslation(_ s: String, target: String) -> Bool {
        let cjk = s.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) }
        let latin = s.unicodeScalars.filter { ("A"..."Z").contains($0) || ("a"..."z").contains($0) }.count
        return target.hasPrefix("ja") || target.hasPrefix("zh") ? !cjk && latin >= 2 : cjk
    }

    /// 色が近い (細い文字はふちの中間色で測り値が少しずれる)。
    static func near(_ a: String, _ b: String) -> Bool {
        func rgb(_ s: String) -> [Double] { s.dropFirst(5).dropLast().split(separator: ",").compactMap { Double($0) } }
        return zip(rgb(a), rgb(b)).prefix(3).map { abs($0 - $1) }.reduce(0, +) < 60
    }

    /// 塗られた範囲の高さ ÷ 文字の大きさ (ponytail: よくある書体の平均。書体ごとには測らない)。
    static func inkRatio(_ s: String) -> Double {
        if s.unicodeScalars.contains(where: { (0x3040...0x9FFF).contains($0.value) }) { return 0.95 }
        let descender = s.contains { "gjpqy".contains($0) }, ascender = s.contains { $0.isUppercase || $0.isNumber || "bdfhklt".contains($0) }
        return (ascender ? 0.78 : 0.56) + (descender ? 0.23 : 0)
    }

    static func css(_ p: [UInt8]) -> String { "rgba(\(p[0]),\(p[1]),\(p[2]),\(Double(p[3]) / 255))" }
}

extension CGImage {
    /// 幅か高さが 8192 を超える画像は展開しない (ページから送られた画像でメモリを使い切らない)。
    static func decode(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int, let h = props[kCGImagePropertyPixelHeight] as? Int,
              w <= 8192, h <= 8192 else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
}

/// RGBA (premultiplied でない) の画素。
private struct Pixels {
    let width: Int, height: Int
    let data: [UInt8]

    init?(_ image: CGImage) {
        let w = image.width, h = image.height
        (width, height) = (w, h)
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let ok = buf.withUnsafeMutableBytes { raw -> Bool in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        for i in stride(from: 0, to: buf.count, by: 4) where buf[i + 3] > 0 && buf[i + 3] < 255 {
            let a = Int(buf[i + 3])
            for k in 0..<3 { buf[i + k] = UInt8(min(255, Int(buf[i + k]) * 255 / a)) }
        }
        data = buf
    }

    func at(_ x: Int, _ y: Int) -> [UInt8] {
        let i = (min(max(y, 0), height - 1) * width + min(max(x, 0), width - 1)) * 4
        return Array(data[i..<i + 4])
    }

    /// 枠のすぐ外の輪の中央値 (背景の色)。
    func ringMedian(_ r: CGRect) -> [UInt8] {
        let x0 = Int(r.minX) - 2, x1 = Int(r.maxX) + 1, y0 = Int(r.minY) - 2, y1 = Int(r.maxY) + 1
        var ps: [[UInt8]] = []
        for x in stride(from: x0, through: x1, by: 2) { ps.append(at(x, y0)); ps.append(at(x, y1)) }
        for y in stride(from: y0, through: y1, by: 2) { ps.append(at(x0, y)); ps.append(at(x1, y)) }
        // 形の中の画素が 1/4 以上あればそれだけで、ほとんど外なら枠の中でいちばん多い色で決める (楕円のボタンなど)。
        let opaque = ps.filter { $0[3] > 0 }
        return opaque.count * 4 >= ps.count ? median(opaque) : mostCommon(r)
    }

    /// 枠の中で背景から遠い画素の中央値 (文字の色)。
    func inkMedian(_ r: CGRect, background bg: [UInt8]) -> [UInt8] {
        var ps: [[UInt8]] = []
        for y in stride(from: Int(r.minY), to: Int(r.maxY), by: 1) {
            for x in stride(from: Int(r.minX), to: Int(r.maxX), by: 1) {
                let p = at(x, y)
                if isInk(p, bg) { ps.append(p) }
            }
        }
        if ps.isEmpty { return bg.prefix(3).reduce(0, { $0 + Int($1) }) > 384 ? [0, 0, 0, 255] : [255, 255, 255, 255] }
        return median(ps)
    }

    private func distance(_ p: [UInt8], _ bg: [UInt8]) -> Int {
        abs(Int(p[0]) - Int(bg[0])) + abs(Int(p[1]) - Int(bg[1])) + abs(Int(p[2]) - Int(bg[2])) + abs(Int(p[3]) - Int(bg[3]))
    }

    /// 文字の塗りか。背景のある画像の透明なところ (ボタンの外) は文字ではない。
    private func isInk(_ p: [UInt8], _ bg: [UInt8]) -> Bool {
        distance(p, bg) > 150 && (p[3] > 0 || bg[3] == 0)
    }

    /// 枠 (と少し外) で文字が塗られている行の高さと、線の幅 (横に続く塗りの長さの 30 パーセンタイル)。
    func ink(_ r: CGRect, background bg: [UInt8]) -> (top: Int, height: Int, stroke: Int) {
        var top = Int.max, bottom = Int.min, runs: [Int] = []
        for y in Int(r.minY) - 3..<Int(r.maxY) + 3 {
            var run = 0
            for x in Int(r.minX)..<Int(r.maxX) + 1 {
                if x < Int(r.maxX), isInk(at(x, y), bg) {
                    run += 1
                    (top, bottom) = (min(top, y), max(bottom, y))
                } else if run > 0 {
                    runs.append(run)
                    run = 0
                }
            }
        }
        guard top <= bottom else { return (Int(r.minY), Int(r.height), 0) }
        return (top, bottom - top + 1, runs.sorted()[runs.count * 3 / 10])   // 横の線の長い区間を避けて細い側を見る
    }

    /// 文字の行の真ん中の高さで、枠から左右へ背景の色が続く長さ (画像の端か、透明・別の色まで)。
    func margins(_ r: CGRect, background bg: [UInt8]) -> (left: Int, right: Int) {
        let y = Int(r.midY)
        func run(_ from: Int, _ step: Int) -> Int {
            var x = from, n = 0
            while x >= 0, x < width, distance(at(x, y), bg) <= 60, n < width { x += step; n += 1 }
            return n
        }
        return (run(Int(r.minX) - 1, -1), run(Int(r.maxX), 1))
    }

    /// 枠の中でいちばん多い色 (近い色をまとめて数え、その中の中央値)。
    private func mostCommon(_ r: CGRect) -> [UInt8] {
        var bins: [Int: [[UInt8]]] = [:]
        for y in Int(r.minY)..<Int(r.maxY) {
            for x in Int(r.minX)..<Int(r.maxX) {
                let p = at(x, y)
                bins[Int(p[0] >> 4) << 12 | Int(p[1] >> 4) << 8 | Int(p[2] >> 4) << 4 | Int(p[3] >> 6), default: []].append(p)
            }
        }
        return median(bins.values.max { $0.count < $1.count } ?? [[0, 0, 0, 0]])
    }

    private func median(_ ps: [[UInt8]]) -> [UInt8] {
        (0..<4).map { k in ps.map { $0[k] }.sorted()[ps.count / 2] }
    }
}
