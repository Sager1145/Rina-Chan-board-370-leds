import SwiftUI

extension View {
    /// Presents the app's one pending confirmation here. The root view
    /// carries it, so no embedded panel owns it and a layout change cannot
    /// drop it; a sheet carries its own (`overSheet`), because a dialog
    /// cannot come up from under a sheet.
    func confirmationHost(overSheet: Bool = false) -> some View {
        modifier(ConfirmationHost(overSheet: overSheet))
    }
}

private struct ConfirmationHost: ViewModifier {
    let overSheet: Bool

    @Environment(ConfirmationPresenter.self) private var presenter: ConfirmationPresenter?

    func body(content: Content) -> some View {
        if let presenter {
            dialog(on: content, presenter: presenter)
                .errorAlert(Binding(
                    get: { isFront(presenter) ? presenter.notice : nil },
                    set: { presenter.notice = $0 }
                ))
                .onAppear { if overSheet { presenter.sheetHosts += 1 } }
                .onDisappear { if overSheet { presenter.sheetHosts -= 1 } }
        } else {
            content
        }
    }

    /// The host on top presents: the sheet's while one is up, the root's
    /// otherwise.
    private func isFront(_ presenter: ConfirmationPresenter) -> Bool {
        overSheet || presenter.sheetHosts == 0
    }

    private func isPresented(_ presenter: ConfirmationPresenter) -> Binding<Bool> {
        Binding(get: { presenter.pending != nil && isFront(presenter) },
                set: { if !$0 { presenter.cancel() } })
    }

    @ViewBuilder
    private func dialog(on content: Content, presenter: ConfirmationPresenter) -> some View {
        #if targetEnvironment(macCatalyst)
        // A native alert can come up blank on Catalyst (see `errorAlert`),
        // so the Mac hosts the same question in a sheet.
        // `item:` keeps the question's content (and its fitted size) on screen
        // while the sheet closes, so it does not grow to a form sheet then.
        content.sheet(item: Binding(
            get: { isFront(presenter) ? presenter.pending : nil },
            set: { if $0 == nil { presenter.cancel() } }
        )) { pending in
                VStack(alignment: .leading, spacing: 16) {
                    Text(verbatim: pending.title).font(.headline)
                    Text(verbatim: pending.message)
                    if ConfirmationButtonLayout.stacks(answers: pending.answerCount) {
                        // Two answers beside Cancel do not fit one row with
                        // every title on one line: stacked, the safe default
                        // on top and Cancel last.
                        VStack(alignment: .trailing, spacing: 10) {
                            answers(pending, presenter: presenter)
                            cancelButton(presenter)
                        }
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .lineLimit(1)
                        // Each title keeps its full width, so the fitted
                        // sheet widens (up to its maximum) rather than cut it.
                        .fixedSize(horizontal: true, vertical: false)
                    } else {
                        HStack {
                            cancelButton(presenter)
                            Spacer()
                            answers(pending, presenter: presenter)
                        }
                        .lineLimit(1)
                    }
                }
                .padding(24)
                .frame(minWidth: 320, idealWidth: 420, maxWidth: 520)
                .dialogSheetSizing()
        }
        #else
        content.alert(presenter.pending?.title ?? "", isPresented: isPresented(presenter),
                      presenting: presenter.pending) { pending in
            if let leave = pending.leaveTitle {
                Button(leave) { presenter.confirm(.onlyTheseBoardsLeave) }
                    .keyboardShortcut(.defaultAction)
            }
            Button(pending.proceedTitle, role: pending.stopsStitch ? .destructive : nil) {
                presenter.confirm(.proceed)
            }
            if let onlyOthers = pending.onlyOthersTitle {
                Button(onlyOthers) { presenter.confirm(.onlyOtherBoards) }
            }
            Button("取消", role: .cancel) { presenter.cancel() }
        } message: { pending in
            Text(verbatim: pending.message)
        }
        #endif
    }

    #if targetEnvironment(macCatalyst)
    /// Esc always cancels.
    private func cancelButton(_ presenter: ConfirmationPresenter) -> some View {
        Button("取消", role: .cancel) { presenter.cancel() }
            .keyboardShortcut(.cancelAction)
    }

    /// The answers other than Cancel. When going ahead would stop a
    /// protected stitch or take another device's run, no button is the
    /// Return key's.
    @ViewBuilder
    private func answers(_ pending: ConfirmationPresenter.Pending, presenter: ConfirmationPresenter) -> some View {
        if let leave = pending.leaveTitle {
            // "Only this board leaves" is the safe default.
            Button(leave) { presenter.confirm(.onlyTheseBoardsLeave) }
                .keyboardShortcut(.defaultAction)
            Button(pending.proceedTitle, role: .destructive) { presenter.confirm(.proceed) }
        } else if pending.proceedIsSafeDefault {
            Button(pending.proceedTitle) { presenter.confirm(.proceed) }
                .keyboardShortcut(.defaultAction)
        } else {
            Button(pending.proceedTitle, role: pending.stopsStitch ? .destructive : nil) {
                presenter.confirm(.proceed)
            }
        }
        if let onlyOthers = pending.onlyOthersTitle {
            Button(onlyOthers) { presenter.confirm(.onlyOtherBoards) }
        }
    }
    #endif
}

/// How the Mac confirmation lays out its buttons (owner, R6: "Stop the whole
/// stitch" wrapped onto two lines beside two other answers). Cancel and one
/// answer share a row; two or more answers stack, so every title stays on
/// one line in every language.
enum ConfirmationButtonLayout {
    static func stacks(answers: Int) -> Bool {
        answers > 1
    }
}
