import SwiftUI

/// Column widths for layouts whose columns must be exactly the same width.
enum EqualColumns {
    /// `count` identical widths filling `total` after `gap` between columns.
    static func widths(total: CGFloat, count: Int, gap: CGFloat) -> [CGFloat] {
        guard count > 0 else { return [] }
        let each = max(0, (total - gap * CGFloat(count - 1)) / CGFloat(count))
        return Array(repeating: each, count: count)
    }

    /// The x origin and width of each column inside `bounds`: identical
    /// widths, `gap` between them, the first starting at `bounds.minX` and
    /// the last ending exactly at `bounds.maxX` (so the trailing margin is
    /// whatever the container leaves, never negative and never past the edge).
    static func frames(in bounds: CGRect, count: Int, gap: CGFloat) -> [(x: CGFloat, width: CGFloat)] {
        let widths = widths(total: bounds.width, count: count, gap: gap)
        var x = bounds.minX
        return widths.map { width in
            defer { x += width + gap }
            return (x, width)
        }
    }
}

/// Places its subviews side by side at `EqualColumns` widths, measured from
/// the space this layout is given, so no column's content, list or scroll
/// indicator can make one wider than another.
struct EqualColumnsLayout: Layout {
    var gap: CGFloat = 0

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        // A nil dimension is an ideal-size query: report the content's size
        // (equal columns as wide as the widest subview) instead of collapsing.
        let ideals = subviews.map { $0.sizeThatFits(.unspecified) }
        let idealWidth = (ideals.map(\.width).max() ?? 0) * CGFloat(subviews.count)
            + gap * CGFloat(max(0, subviews.count - 1))
        return CGSize(width: proposal.width ?? idealWidth,
                      height: proposal.height ?? (ideals.map(\.height).max() ?? 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = EqualColumns.frames(in: bounds, count: subviews.count, gap: gap)
        for (subview, frame) in zip(subviews, frames) {
            subview.place(at: CGPoint(x: frame.x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: frame.width, height: bounds.height))
        }
    }
}
