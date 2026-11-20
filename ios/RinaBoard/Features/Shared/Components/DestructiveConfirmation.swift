import SwiftUI

extension View {
    /// A confirmation for something that cannot be taken back, with its own
    /// Cancel in every presentation.
    ///
    /// `confirmationDialog` becomes a popover wherever the system has room
    /// for one, and a popover drops its `.cancel` button, leaving only the
    /// destructive action to tap. An alert always shows its Cancel, so this
    /// is one. `actions` holds the confirming button(s) only.
    func destructiveConfirmation<A: View, M: View>(
        _ title: String,
        isPresented: Binding<Bool>,
        @ViewBuilder actions: () -> A,
        @ViewBuilder message: () -> M
    ) -> some View {
        alert(title, isPresented: isPresented) {
            actions()
            Button("取消", role: .cancel) {}
        } message: {
            message()
        }
    }

    /// The same, for a confirmation about `data` (shown while it is non-nil).
    func destructiveConfirmation<T, A: View, M: View>(
        _ title: String,
        isPresented: Binding<Bool>,
        presenting data: T?,
        @ViewBuilder actions: (T) -> A,
        @ViewBuilder message: (T) -> M
    ) -> some View {
        alert(title, isPresented: isPresented, presenting: data) { data in
            actions(data)
            Button("取消", role: .cancel) {}
        } message: { data in
            message(data)
        }
    }

    func destructiveConfirmation<A: View>(
        _ title: String,
        isPresented: Binding<Bool>,
        @ViewBuilder actions: () -> A
    ) -> some View {
        destructiveConfirmation(title, isPresented: isPresented, actions: actions) { EmptyView() }
    }
}
