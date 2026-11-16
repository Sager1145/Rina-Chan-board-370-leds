import Foundation

/// Where uploaded text sits on the display (RINALINK_PROTOCOL_V1 §7.1).
///
/// The uploaded content is the text bitmap alone, `textWidth` columns wide,
/// with no blank columns around it. Everything else is a playback parameter:
///
///     frameCount = textWidth + virtualWidth + 1
///     text column at board cell x = frame - virtualWidth + viewportX + x
///
/// `virtualWidth` (V) is the width of the whole display: 22 for one board,
/// the stitched width with its gaps for a group. `viewportX` (X) is the left
/// edge of one board inside it. Frame 0 has the text just off the right edge,
/// frame V has its first column at the left edge (`homeFrame`), and the last
/// frame has it just off the left edge. Scrolling runs through all frames;
/// static text is the same cursor held on one frame of `staticRange`.
///
/// The firmware renders with the same rule (`group_math.h`
/// `scrollTextColumnFor`), so the app preview needs only the frame index.
public struct ScrollPlayback: Sendable, Equatable {
    /// Upper bound of `frameCount` (firmware `MAX_SCROLL_FRAMES`).
    public static let maxFrameCount = RinaLinkConstants.maxScrollFrames

    /// Width of the uploaded text bitmap in columns (W).
    public let textWidth: Int
    /// Width of the display the text runs across, in columns (V).
    public let virtualWidth: Int

    public init(textWidth: Int, virtualWidth: Int) {
        self.textWidth = max(0, textWidth)
        self.virtualWidth = max(0, virtualWidth)
    }

    public var frameCount: Int { textWidth + virtualWidth + 1 }

    /// The frame that shows the text from its first column at the left edge.
    public var homeFrame: Int { virtualWidth }

    /// The text column a board cell shows, or nil where the cell is dark.
    public func textColumn(frame: Int, viewportX: Int, boardX: Int) -> Int? {
        let column = frame - virtualWidth + viewportX + boardX
        return column >= 0 && column < textWidth ? column : nil
    }

    // MARK: Static text

    /// The frames static text may be held on, for a display that shows
    /// `visibleWidth` columns from its left edge. Text longer than that moves
    /// between "starts at the left edge" and "ends at the right edge"; text
    /// that fits moves between left-aligned and right-aligned, so it is never
    /// pushed partly off the display. `homeFrame` is always inside.
    public func staticRange(visibleWidth: Int) -> ClosedRange<Int> {
        let slack = textWidth - max(1, visibleWidth)
        return (homeFrame + min(0, slack))...(homeFrame + max(0, slack))
    }

    /// `frame` moved into `staticRange`.
    public func staticFrame(clamping frame: Int, visibleWidth: Int) -> Int {
        let range = staticRange(visibleWidth: visibleWidth)
        return min(range.upperBound, max(range.lowerBound, frame))
    }

    /// `frame` moved by `columns` (positive: forward, the text moves left)
    /// and held inside `staticRange`: a step that would pass an end stops on it.
    public func staticFrame(from frame: Int, movedBy columns: Int, visibleWidth: Int) -> Int {
        staticFrame(clamping: staticFrame(clamping: frame, visibleWidth: visibleWidth) + columns,
                    visibleWidth: visibleWidth)
    }

    // MARK: Frames

    /// One board's frame: cell `(x, y)` shows text pixel
    /// `(frame - virtualWidth + viewportX + x, y)`, dark outside the text.
    /// LED order and packing follow `MatrixGeometry` (valid x range per row,
    /// rows concatenated).
    public func frame(
        of bitmap: ScrollBitmap, at frame: Int, viewportX: Int = 0,
        geometry: MatrixGeometry.Type = MatrixGeometry.self
    ) -> PackedFrame {
        var result = PackedFrame()
        let width = min(textWidth, bitmap.width)
        let origin = frame - virtualWidth + viewportX
        var rowBase = 0
        for y in 0..<geometry.rows {
            defer { rowBase += geometry.rowLengths[y] }
            guard let range = geometry.validXRange(row: y), y < bitmap.rows.count else { continue }
            let srcRow = bitmap.rows[y]
            for x in range {
                let srcX = origin + x
                result[rowBase + (x - range.lowerBound)] = srcX >= 0 && srcX < width && srcRow[srcX]
            }
        }
        return result
    }

    /// The whole display at `frame` as a `visibleWidth × rows` canvas:
    /// column `c` shows text column `frame - virtualWidth + c`.
    public func canvas(
        of bitmap: ScrollBitmap, at frame: Int, visibleWidth: Int? = nil,
        geometry: MatrixGeometry.Type = MatrixGeometry.self
    ) -> ScrollBitmap {
        let canvasWidth = visibleWidth ?? virtualWidth
        let width = min(textWidth, bitmap.width)
        let origin = frame - virtualWidth
        var rows = [[Bool]](repeating: [Bool](repeating: false, count: canvasWidth), count: geometry.rows)
        for y in 0..<min(geometry.rows, bitmap.rows.count) {
            for c in 0..<canvasWidth {
                let srcX = origin + c
                rows[y][c] = srcX >= 0 && srcX < width && bitmap.rows[y][srcX]
            }
        }
        return ScrollBitmap(rows: rows, width: canvasWidth)
    }
}
