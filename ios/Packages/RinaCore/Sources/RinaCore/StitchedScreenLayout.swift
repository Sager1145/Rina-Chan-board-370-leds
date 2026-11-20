import Foundation

/// Left-to-right layout of 1...5 boards stitched into one virtual screen
/// (BOARD_GROUP_SPEC.md §2). Board width is always `MatrixGeometry.cols`
/// (22); a "gap" is the number of blank virtual columns between one board's
/// right edge and the next board's left edge.
///
/// Given `slotCount` in `1...5` and `gapsAfter` each in `0...maxGap` (22, one
/// board width: 5 boards with four maximum gaps are exactly 198 wide),
/// `virtualWidth` is always in `22...200`, matching the `get_info`/
/// `scroll_bitmap` `virtualWidth` bound (BOARD_GROUP_SPEC.md §1.1/§1.4) — no
/// extra clamping is needed here.
public struct StitchedScreenLayout: Sendable, Equatable {
    /// Largest gap between two adjacent boards. 22 is one board width and the
    /// largest per-gap value that is valid with 5 boards (5*22 + 4*22 = 198,
    /// under the 200 column firmware limit; 23 would give 202).
    public static let maxGap = 22
    /// Gap a new stitched group puts between boards.
    public static let defaultGap = 10

    /// Number of boards in the stitched screen.
    public let slotCount: Int
    /// Gap (in virtual columns) after slot `i`, for `i` in `0..<slotCount-1`.
    public let gapsAfter: [Int]
    /// Total width of the stitched virtual screen, in virtual columns.
    public let virtualWidth: Int

    private let offsets: [Int]

    public enum LayoutError: Error, Equatable, Sendable {
        case invalidSlotCount(Int)
        case invalidGapsCount(expected: Int, got: Int)
        case invalidGap(index: Int, value: Int)
    }

    public init(slotCount: Int, gapsAfter: [Int]) throws {
        guard (1...5).contains(slotCount) else {
            throw LayoutError.invalidSlotCount(slotCount)
        }
        guard gapsAfter.count == slotCount - 1 else {
            throw LayoutError.invalidGapsCount(expected: slotCount - 1, got: gapsAfter.count)
        }
        for (index, gap) in gapsAfter.enumerated() where !(0...Self.maxGap).contains(gap) {
            throw LayoutError.invalidGap(index: index, value: gap)
        }

        var offsets = [Int](repeating: 0, count: slotCount)
        var x = 0
        for slot in 0..<slotCount {
            offsets[slot] = x
            x += MatrixGeometry.cols
            if slot < gapsAfter.count {
                x += gapsAfter[slot]
            }
        }

        self.slotCount = slotCount
        self.gapsAfter = gapsAfter
        self.offsets = offsets
        self.virtualWidth = x
    }

    /// This slot's left edge inside the virtual screen (`viewportX`,
    /// BOARD_GROUP_SPEC.md §1.4). `slot` must be `0..<slotCount`.
    public func viewportX(slot: Int) -> Int {
        precondition(slot >= 0 && slot < slotCount, "slot \(slot) out of range 0..<\(slotCount)")
        return offsets[slot]
    }

    /// Width the boards show when the gaps between them are ignored.
    public var gaplessWidth: Int { slotCount * MatrixGeometry.cols }

    /// This slot's left edge when the gaps between boards are ignored: the
    /// boards show consecutive columns, so text is not hidden behind a gap.
    public func gaplessViewportX(slot: Int) -> Int {
        precondition(slot >= 0 && slot < slotCount, "slot \(slot) out of range 0..<\(slotCount)")
        return slot * MatrixGeometry.cols
    }
}

extension StitchedScreenLayout.LayoutError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidSlotCount(let count):
            return String(
                format: NSLocalizedString("拼接屏需要 1 到 5 块面板，当前是 %lld 块", comment: "stitched screen slot count out of range; argument is the actual count"),
                count
            )
        case .invalidGapsCount(let expected, let got):
            return String(
                format: NSLocalizedString("拼接屏的间隔数量不对：需要 %lld 个，实际是 %lld 个", comment: "stitched screen gap list has the wrong length: expected, actual"),
                expected, got
            )
        case .invalidGap(let index, let value):
            return String(
                format: NSLocalizedString("拼接屏第 %lld 个间隔无效：%lld（应在 0 到 %lld 之间）", comment: "stitched screen gap out of range: 1-based gap position, value, maximum"),
                index + 1, value, StitchedScreenLayout.maxGap
            )
        }
    }
}
