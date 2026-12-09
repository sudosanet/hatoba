import CoreGraphics
import CoreText
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import HatobaKit

/// ピクチャの UI に似た画像を作る (左上が原点で描く)。
func makePNG(width: Int, height: Int, draw: (CGContext) -> Void) -> Data {
    let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.translateBy(x: 0, y: CGFloat(height))
    ctx.scaleBy(x: 1, y: -1)
    draw(ctx)
    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

/// `text` を (x, y) を左上にして描く。`outline` なら縁取り。
func drawText(_ ctx: CGContext, _ text: String, x: CGFloat, y: CGFloat, size: CGFloat, color: CGColor, outline: CGColor? = nil, font name: String = "Hiragino Sans W6") {
    let font = CTFontCreateWithName(name as CFString, size, nil)
    var attrs: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): color]
    if let outline {
        attrs[.init(kCTStrokeColorAttributeName as String)] = outline
        attrs[.init(kCTStrokeWidthAttributeName as String)] = -4
    }
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
    ctx.saveGState()
    ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
    ctx.textPosition = CGPoint(x: x, y: y + size)
    CTLineDraw(line, ctx)
    ctx.restoreGState()
}

let white = CGColor(red: 1, green: 1, blue: 1, alpha: 1), black = CGColor(red: 0, green: 0, blue: 0, alpha: 1)

@Suite struct ImageTextTests {
    @Test func plainButton() async throws {
        let png = makePNG(width: 320, height: 80) { c in
            c.setFillColor(CGColor(red: 0.1, green: 0.3, blue: 0.7, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 320, height: 80))
            drawText(c, "はじめから", x: 60, y: 18, size: 40, color: white)
        }
        let lines = await ImageText.lines(png: png, target: "en")
        let l = try #require(lines.first, "\(lines)")
        #expect(lines.count == 1 && l.text == "はじめから")
        #expect(l.x >= 50 && l.x <= 70 && l.w >= 180 && l.w <= 230, "\(l)")
        let bg = l.background.dropFirst(5).dropLast().split(separator: ",").compactMap { Double($0) }
        #expect(bg.count == 4 && bg[2] > 150 && bg[0] < 60 && bg[3] == 1, "青い背景: \(l)")   // 色空間の変換で少しずれる
        #expect(l.color.hasPrefix("rgba(25") || l.color.hasPrefix("rgba(24"), "白い文字: \(l)")
    }

    @Test func gradientOutlinedAndTwoLines() async {
        let png = makePNG(width: 640, height: 360) { c in
            let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [CGColor(red: 0.9, green: 0.6, blue: 0.2, alpha: 1), CGColor(red: 0.6, green: 0.2, blue: 0.1, alpha: 1)] as CFArray, locations: nil)!
            c.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: 360), options: [])
            drawText(c, "つづきから", x: 40, y: 20, size: 36, color: white)
            drawText(c, "冒険の書", x: 40, y: 100, size: 64, color: white, outline: black)
            drawText(c, "宝箱を開けると", x: 40, y: 220, size: 28, color: black)
            drawText(c, "アイテムが手に入ります", x: 40, y: 270, size: 28, color: black)
        }
        let texts = Set(await ImageText.lines(png: png, target: "en").map(\.text))
        // OCR は読み間違えるので、行の数とはっきりした行だけ見る
        #expect(texts.count == 4 && texts.isSuperset(of: ["つづきから", "冒険の書", "アイテムが手に入ります"]), "\(texts)")
    }

    @Test func skipsPicturesAndTargetLanguage() async {
        let noise = makePNG(width: 200, height: 200) { c in
            for i in 0..<400 {
                c.setFillColor(CGColor(red: CGFloat(i % 7) / 7, green: CGFloat(i % 5) / 5, blue: CGFloat(i % 3) / 3, alpha: 1))
                c.fillEllipse(in: CGRect(x: (i * 37) % 200, y: (i * 53) % 200, width: 12, height: 12))
            }
        }
        #expect(await ImageText.lines(png: noise, target: "en").isEmpty)
        let english = makePNG(width: 320, height: 80) { c in
            c.setFillColor(black); c.fill(CGRect(x: 0, y: 0, width: 320, height: 80))
            drawText(c, "New Game", x: 40, y: 18, size: 40, color: white)
        }
        #expect(await ImageText.lines(png: english, target: "en").isEmpty, "訳す先の言語の文字は訳さない")
        #expect(await ImageText.lines(png: english, target: "ja").map(\.text) == ["New Game"], "英語のゲームを日本語に訳すとき")
    }

    @Test func styleAndParagraphs() async throws {
        let png = makePNG(width: 600, height: 320) { c in
            c.setFillColor(CGColor(red: 0.1, green: 0.1, blue: 0.2, alpha: 1)); c.fill(CGRect(x: 0, y: 0, width: 600, height: 320))
            drawText(c, "宝箱を開けると", x: 30, y: 20, size: 28, color: white, font: "Hiragino Sans W3")
            drawText(c, "アイテムが手に入ります", x: 30, y: 60, size: 28, color: white, font: "Hiragino Sans W3")
            c.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.8, alpha: 1)); c.fill(CGRect(x: 30, y: 200, width: 240, height: 70))
            drawText(c, "はじめる", x: 94, y: 215, size: 28, color: white)   // ボタンの真ん中に太字
            c.setFillColor(CGColor(red: 0.8, green: 0.3, blue: 0.3, alpha: 1)); c.fill(CGRect(x: 330, y: 200, width: 240, height: 70))
            drawText(c, "やめる", x: 408, y: 215, size: 28, color: white)
        }
        let lines = await ImageText.lines(png: png, target: "en")
        let blocks = ImageText.blocks(lines)
        // 細い字は読み違えるので、まとまり方だけ見る
        #expect(blocks.count == 3 && blocks[0].lines.count == 2 && blocks[0].text.hasSuffix("を開けるとアイテムが手に入ります")
                && blocks.dropFirst().map(\.text) == ["はじめる", "やめる"], "説明文は 1 つ、ボタンは別々: \(blocks.map(\.text))")
        let text = try #require(blocks.first?.lines.first), button = try #require(blocks.dropFirst().first?.lines.first)
        #expect(abs(text.size - 28) <= 3 && abs(button.size - 28) <= 3, "大きさ: \(text.size) \(button.size)")
        #expect(!text.bold && button.bold, "太さ: W3 \(text.bold) W6 \(button.bold)")
        #expect(!text.centered && button.centered && button.room > 20, "揃え方: \(text) \(button)")
    }

    /// 結果をディスクに残して 2 回目は読み直さない (閉じて開き直しても)。
    @Test func translatedImagesAreCached() async throws {
        let png = makePNG(width: 320, height: 80) { c in
            c.setFillColor(black); c.fill(CGRect(x: 0, y: 0, width: 320, height: 80))
            drawText(c, "冒険の書", x: 60, y: 18, size: 40, color: white)
        }
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fake = FakeEngine()
        let s = TranslationService(dataDirectory: dir) { fake.engine }
        let first = await s.translateImage(png: png, gameID: "g", target: "en")
        #expect(first.count == 1 && first[0].text != "冒険の書" && fake.texts == ["冒険の書"], "\(first) \(fake.texts)")
        await s.close(gameID: "g")   // 閉じるときに書く
        let file = dir.appending(path: "g/images-en.json")
        #expect(FileManager.default.fileExists(atPath: file.path))
        let again = TranslationService(dataDirectory: dir) { fake.engine }   // 起動し直してもディスクから
        #expect(await again.translateImage(png: png, gameID: "g", target: "en") == first)
        #expect(fake.texts.count == 1)
        await again.close(gameID: "g")
        #expect(await again.translateImage(png: png, gameID: "g", target: "en") == first)
        #expect(fake.texts.count == 1)
    }

    /// 楕円のボタン (外は透明) でも、背景は楕円の色、文字は黒になる (透明の穴を開けない)。
    @Test func ellipseButton() async throws {
        let png = makePNG(width: 300, height: 60) { c in
            c.setFillColor(white); c.fillEllipse(in: CGRect(x: 0, y: 10, width: 300, height: 40))   // 文字ぎりぎりの高さ
            drawText(c, "つづきから", x: 50, y: 6, size: 40, color: black)
        }
        let l = try #require(await ImageText.lines(png: png, target: "en").first)
        #expect(l.background == "rgba(255,255,255,1.0)" && l.color.hasPrefix("rgba(0,0,0"), "\(l)")
    }
}
