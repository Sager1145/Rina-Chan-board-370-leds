import Foundation

/// Builds the text bitmap a stitched group uploads (BOARD_GROUP_SPEC.md
/// §1.4/§2): the text alone, the same bytes for every member. Where it shows
/// on each board is `ScrollPlayback` with the group's virtual width and the
/// board's `viewportX`.
public enum GroupScrollBitmap {
    public enum BuildError: Error, Equatable, Sendable {
        case emptyText
        case textTooLong
        /// `textWidth + virtualWidth + 1` would exceed `ScrollPlayback.maxFrameCount`.
        case tooManyFrames(frameCount: Int, limit: Int)
    }

    /// Normalises and truncates `text` the way `ScrollRasterizer.makeTimeline`
    /// does and rasterises it. Throws instead of truncating silently when the
    /// frame count on a display `virtualWidth` wide would exceed the limit.
    public static func build(
        text: String,
        font: ArkPixelFont,
        virtualWidth: Int,
        geometry: MatrixGeometry.Type = MatrixGeometry.self
    ) throws -> ScrollBitmap {
        let normalized = ScrollText.normalizeEmojiPresentation(text)
        let truncated = ScrollText.truncate(normalized, maxVisibleChars: ScrollRasterizer.maxTextChars)
        guard !truncated.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw BuildError.emptyText
        }
        guard !ScrollText.exceedsByteLimit(truncated, limit: ScrollRasterizer.maxTextBytes) else {
            throw BuildError.textTooLong
        }

        let bitmap = ScrollRasterizer.buildTextBitmap(text: truncated, font: font, geometry: geometry)
        let count = ScrollPlayback(textWidth: bitmap.width, virtualWidth: virtualWidth).frameCount
        guard count <= ScrollPlayback.maxFrameCount else {
            throw BuildError.tooManyFrames(frameCount: count, limit: ScrollPlayback.maxFrameCount)
        }
        return bitmap
    }
}

extension GroupScrollBitmap.BuildError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .emptyText:
            return NSLocalizedString("请输入要滚动显示的文字", comment: "empty scroll text")
        case .textTooLong:
            return NSLocalizedString("文本超过 4096 字节", comment: "scroll text too long")
        case .tooManyFrames(let frameCount, let limit):
            return String(
                format: NSLocalizedString("生成帧数过多（%lld 帧，上限 %lld 帧），请缩短文字", comment: "group scroll has too many frames: actual, limit"),
                frameCount, limit
            )
        }
    }
}
