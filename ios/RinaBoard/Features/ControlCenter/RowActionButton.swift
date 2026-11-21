import SwiftUI

/// A text action at the trailing end of a list row ("断开", "连接", "取消"),
/// with a standard-size tap target: the button's hit area is at least
/// `AppLayout.minimumTapTarget` wide and tall, in the row's own text size.
///
/// Only the hit area is that large. The button lays out at its text's size,
/// so a row holding one is no taller (and a row whose button comes and goes
/// does not change height) than the same row without it; the hit area reaches
/// into the row's own insets.
struct RowActionButton: View {
    let title: LocalizedStringKey
    var role: ButtonRole?
    let action: () -> Void

    /// The smallest width and height of the button's tap target.
    nonisolated static let minimumSize = AppLayout.minimumTapTarget

    /// The tap target for a label of `label` size: never smaller than the
    /// standard size, never smaller than the label. Nonisolated: the hit-area
    /// layout calls it from `Layout.placeSubviews`.
    nonisolated static func hitSize(for label: CGSize) -> CGSize {
        CGSize(width: max(label.width, minimumSize), height: max(label.height, minimumSize))
    }

    init(_ title: LocalizedStringKey, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            HitAreaLayout {
                Text(title)
                Color.clear.contentShape(Rectangle())
            }
        }
        .buttonStyle(.borderless)
        .fixedSize()
    }
}

/// Lays out at the first subview's size, and gives the second (the hit area)
/// the standard tap-target size centred on it, overflowing the layout.
private struct HitAreaLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews[0].sizeThatFits(.unspecified)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let label = subviews[0].sizeThatFits(.unspecified)
        let center = CGPoint(x: bounds.midX, y: bounds.midY)
        subviews[0].place(at: center, anchor: .center, proposal: ProposedViewSize(label))
        let hit = RowActionButton.hitSize(for: label)
        subviews[1].place(at: center, anchor: .center, proposal: ProposedViewSize(hit))
    }
}
