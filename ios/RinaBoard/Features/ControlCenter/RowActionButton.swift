import SwiftUI

/// A text action at the trailing end of a list row ("断开", "连接", "取消"),
/// with a standard-size tap target: at least `AppLayout.minimumTapTarget`
/// wide and tall, in the row's own text size. Put it where it can use the
/// row's height (beside the row's content, not inside one of its lines), so
/// the row is no taller than its content needs.
struct RowActionButton: View {
    let title: LocalizedStringKey
    var role: ButtonRole?
    let action: () -> Void

    /// The smallest width and height of the button's tap target.
    static let minimumSize = AppLayout.minimumTapTarget

    init(_ title: LocalizedStringKey, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(title, role: role, action: action)
            .buttonStyle(.borderless)
            .fixedSize()
            .frame(minWidth: Self.minimumSize, minHeight: Self.minimumSize)
            .contentShape(Rectangle())
    }
}
