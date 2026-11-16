import Foundation

/// The 18-row scroll-text bitmap before it is windowed into per-offset
/// `PackedFrame`s. `rows[y][x]` is `true` when the pixel is lit.
public struct ScrollBitmap: Sendable {
    public let rows: [[Bool]]
    public let width: Int

    public init(rows: [[Bool]], width: Int) {
        self.rows = rows
        self.width = width
    }

    /// `ceil(width/8)` — the number of bytes per packed row (RINALINK_PROTOCOL_V1 §7.1).
    public var stride: Int { (width + 7) / 8 }

    /// Row-major packed bytes: row `y` occupies `[y*stride, (y+1)*stride)`;
    /// pixel `x` of row `y` is bit `(x & 7)` (LSB-first) of byte `y*stride + (x >> 3)`.
    public func packedBytes() -> Data {
        let s = stride
        var bytes = [UInt8](repeating: 0, count: s * rows.count)
        for y in 0..<rows.count {
            let row = rows[y]
            for x in 0..<min(width, row.count) where row[x] {
                bytes[y * s + (x >> 3)] |= UInt8(1 << (x & 7))
            }
        }
        return Data(bytes)
    }
}

/// A rasterised text ready to upload to one board: the text bitmap alone and
/// the playback rule that places it (`ScrollPlayback`, virtual width 22).
public struct ScrollTimeline: Sendable {
    /// The text itself, with no blank columns around it.
    public let bitmap: ScrollBitmap
    public let playback: ScrollPlayback
    public let text: String
    public let timelineId: String
    public let fps: Int
    public let intervalMs: Int

    public var frameCount: Int { playback.frameCount }

    /// What the board shows at frame `index`.
    public func frame(at index: Int) -> PackedFrame {
        playback.frame(of: bitmap, at: index)
    }
}

/// Rasterises text into the bitmap that is uploaded. Glyph placement is the
/// WebUI's (app.js `buildTextScrollBitmap`, `blitGlyphBitmap`); the blank
/// run-in and run-out are not part of the bitmap, `ScrollPlayback` adds them
/// at playback.
public enum ScrollRasterizer {
    public static let fontId = "ark_pixel_12px_fusion_bitmap_v4"
    /// Names the uploaded content: the text bitmap alone, placed by `ScrollPlayback`.
    public static let generatorVersion = "rina-textgen-7.0.0"
    public static let charSpacing = 0
    public static let spaceColumns = 6
    public static let maxTextChars = ScrollText.maxVisibleChars
    public static let maxTextBytes = ScrollText.maxTextBytes
    public static let maxFrames = 3072

    public enum RasterizerError: Error, Equatable {
        case emptyText
        case tooManyFrames(projected: Int)
        case textTooLong
    }

    /// Columns one character step moves static text: the advance of a Han
    /// character in the font plus the spacing between characters.
    public static func characterStepColumns(font: ArkPixelFont) -> Int {
        max(1, font.glyph(for: "\u{4E2D}").advance + charSpacing)
    }

    /// `textScrollVerticalOffset()` (app.js ~4095).
    public static func verticalOffset(
        font: ArkPixelFont, geometry: MatrixGeometry.Type = MatrixGeometry.self
    ) -> Int {
        let rows = geometry.rows
        let lineHeight = max(1, font.lineHeight)
        return min(max(0, rows - 1), max(0, (rows - lineHeight) / 2) + 2)
    }

    /// Rows a character is raised above the font's own placement: 1 for Han
    /// characters and kana, 0 for everything else (Latin letters, digits,
    /// punctuation, symbols, emoji). The font draws CJK one row lower than
    /// Latin text looks beside it, so mixed text reads as sagging without it.
    public static func verticalLift(for scalar: Unicode.Scalar) -> Int {
        switch scalar.value {
        case 0x3005...0x3007,       // 々 〆 〇
             0x3041...0x309F,       // Hiragana
             0x30A1...0x30FF,       // Katakana, incl. ー
             0x31F0...0x31FF,       // Katakana phonetic extensions
             0xFF66...0xFF9F,       // Halfwidth katakana
             0x3400...0x4DBF,       // CJK extension A
             0x4E00...0x9FFF,       // CJK unified ideographs
             0xF900...0xFAFF,       // CJK compatibility ideographs
             0x20000...0x323AF:     // CJK extensions B and later
            return 1
        default:
            return 0
        }
    }

    /// The text as a bitmap exactly as wide as its glyphs (app.js
    /// `buildTextScrollBitmap` ~12110 without its blank padding).
    public static func buildTextBitmap(
        text: String, font: ArkPixelFont, geometry: MatrixGeometry.Type = MatrixGeometry.self
    ) -> ScrollBitmap {
        let raw = text.isEmpty ? " " : text
        let chars = Array(raw.unicodeScalars.filter { !ScrollText.isEmojiFormatControl($0) })
        let glyphs = chars.map { font.glyph(for: $0) }

        var width = 0
        for i in 0..<glyphs.count {
            width += glyphs[i].advance
            if i + 1 < glyphs.count, !glyphs[i].isSpace, !glyphs[i + 1].isSpace {
                width += charSpacing
            }
        }
        var rows = [[Bool]](repeating: [Bool](repeating: false, count: width), count: geometry.rows)

        let vOffset = verticalOffset(font: font, geometry: geometry)
        var x = 0
        for i in 0..<glyphs.count {
            let g = glyphs[i]
            if !g.isSpace {
                blit(glyph: g, x0: x, verticalOffset: vOffset - verticalLift(for: chars[i]),
                     geometry: geometry, into: &rows, width: width)
            }
            x += g.advance
            if i + 1 < glyphs.count, !g.isSpace, !glyphs[i + 1].isSpace {
                x += charSpacing
            }
        }

        return ScrollBitmap(rows: rows, width: width)
    }

    /// `blitGlyphBitmap(bitmap, x0, glyph)` (app.js ~12238). JS `Math.round`
    /// rounds half toward +Infinity, hence `(x + 0.5).rounded(.down)`.
    private static func blit(
        glyph g: ArkGlyph, x0: Int, verticalOffset: Int, geometry: MatrixGeometry.Type,
        into rows: inout [[Bool]], width: Int
    ) {
        let baseY = verticalOffset + g.dstY + g.yOffset
        let baseX = Int((Double(x0) + Double(g.xOffset) + 0.5).rounded(.down))
        for gy in 0..<g.height {
            let y = baseY + gy
            guard y >= 0 && y < geometry.rows else { continue }
            guard gy < g.rows.count else { continue }
            let glyphRow = g.rows[gy]
            for gx in 0..<g.width {
                guard gx < glyphRow.count, glyphRow[gx] else { continue }
                let x = baseX + gx
                if x >= 0 && x < width {
                    rows[y][x] = true
                }
            }
        }
    }

    /// `fps -> intervalMs`: `max(1, round(1000/fps))` (app.js ~10908).
    public static func intervalMs(forFps fps: Int) -> Int {
        guard fps > 0 else { return 1000 }
        return max(1, Int((1000.0 / Double(fps) + 0.5).rounded(.down)))
    }

    /// `makeScrollTimelineId()` (app.js ~10884): `"scroll-" + base36(now) + "-" + 4 random base36 chars`.
    public static func makeTimelineId() -> String {
        let millis = Int(Date().timeIntervalSince1970 * 1000)
        let timePart = String(millis, radix: 36)
        let alphabet = Array("0123456789abcdefghijklmnopqrstuvwxyz")
        let randPart = String((0..<4).map { _ in alphabet.randomElement()! })
        return "scroll-\(timePart)-\(randPart)"
    }

    /// Full pipeline for one board: normalise -> truncate -> byte check ->
    /// build -> frame cap (app.js `prepareTextScrollTimeline`, ~11494-11556).
    public static func makeTimeline(
        text: String,
        font: ArkPixelFont,
        fps: Int,
        geometry: MatrixGeometry.Type = MatrixGeometry.self,
        maxFrames: Int = ScrollRasterizer.maxFrames
    ) throws -> ScrollTimeline {
        let normalized = ScrollText.normalizeEmojiPresentation(text)
        let truncated = ScrollText.truncate(normalized, maxVisibleChars: maxTextChars)

        guard !truncated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RasterizerError.emptyText
        }
        guard !ScrollText.exceedsByteLimit(truncated, limit: maxTextBytes) else {
            throw RasterizerError.textTooLong
        }

        let bitmap = buildTextBitmap(text: truncated, font: font, geometry: geometry)
        let playback = ScrollPlayback(textWidth: bitmap.width, virtualWidth: geometry.cols)
        guard playback.frameCount <= maxFrames else {
            throw RasterizerError.tooManyFrames(projected: playback.frameCount)
        }

        return ScrollTimeline(
            bitmap: bitmap,
            playback: playback,
            text: truncated,
            timelineId: makeTimelineId(),
            fps: fps,
            intervalMs: intervalMs(forFps: fps)
        )
    }
}

extension ScrollRasterizer.RasterizerError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .emptyText:
            return NSLocalizedString("请输入要滚动显示的文字", comment: "empty scroll text")
        case .textTooLong:
            return NSLocalizedString("文本超过 4096 字节", comment: "scroll text too long")
        case .tooManyFrames(let projected):
            return String(
                format: NSLocalizedString("生成帧数过多(%lld > 3072)，请缩短文字", comment: "too many scroll frames"),
                projected
            )
        }
    }
}
