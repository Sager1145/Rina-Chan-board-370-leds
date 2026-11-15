import SwiftUI

/// Column widths for layouts whose columns must be exactly the same width.
enum EqualColumns {
    /// `count` identical widths filling `total` after `gap` between columns.
    static func widths(total: CGFloat, count: Int, gap: CGFloat) -> [CGFloat] {
        guard count > 0 else { return [] }
        let each = max(0, (total - gap * CGFloat(count - 1)) / CGFloat(count))
        return Array(repeating: each, count: count)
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
        let widths = EqualColumns.widths(total: bounds.width, count: subviews.count, gap: gap)
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths) {
            subview.place(at: CGPoint(x: x, y: bounds.minY), anchor: .topLeading,
                          proposal: ProposedViewSize(width: width, height: bounds.height))
            x += width + gap
        }
    }
}
