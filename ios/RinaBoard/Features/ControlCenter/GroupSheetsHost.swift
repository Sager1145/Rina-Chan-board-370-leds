import SwiftUI
import RinaCore

extension View {
    /// Presents the group sheets (管理多板组, 新建多板组, 编辑组) that
    /// `AppRouter` says `hostID` should present. The window's one host sits on
    /// the root view (`AppRouter.windowSheetHost`); a control centre that is
    /// itself a sheet or pushed page hosts its own, because a sheet cannot
    /// come up from under another sheet.
    func groupSheetsHost(id hostID: UUID, onPlayed: @escaping () -> Void = {}) -> some View {
        modifier(GroupSheetsHost(hostID: hostID, onPlayed: onPlayed))
    }
}

private struct GroupSheetTarget: Identifiable {
    let id: UUID
}

private struct GroupSheetsHost: ViewModifier {
    let hostID: UUID
    let onPlayed: () -> Void

    @Environment(AppRouter.self) private var router
    @Environment(BoardGroupStore.self) private var groupStore
    @Environment(BoardSelectionStore.self) private var selectionStore

    private func binding<T>(get: @escaping () -> T, set: @escaping (T) -> Void, off: T) -> Binding<T> {
        Binding(get: { router.groupSheetHost == hostID ? get() : off },
                set: { newValue in
                    guard router.groupSheetHost == hostID else { return }
                    set(newValue)
                })
    }

    private var isManaging: Binding<Bool> {
        binding(get: { router.isManagingGroups }, set: { router.isManagingGroups = $0 }, off: false)
    }

    private var newGroupTarget: Binding<GroupSheetTarget?> {
        binding(get: { router.newGroupID.map(GroupSheetTarget.init) },
                set: { router.newGroupID = $0?.id }, off: nil)
    }

    private var editingTarget: Binding<GroupSheetTarget?> {
        binding(get: { router.editingGroupID.map(GroupSheetTarget.init) },
                set: { router.editingGroupID = $0?.id }, off: nil)
    }

    private func played() {
        router.closeGroupSheets()
        onPlayed()
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: groupStore.groups) { _, _ in
                // A group deleted out from under the current target must not
                // keep the control menu (and the Text tab) pointed at a dead id.
                selectionStore.validate()
            }
            .sheet(isPresented: isManaging) {
                NavigationStack { BoardGroupListView(onPlayed: played).sheetDoneButton() }
            }
            .sheet(item: newGroupTarget, onDismiss: { dismissed(cleanup: true) }) { target in
                NavigationStack { BoardGroupEditorView(groupID: target.id, onPlayed: played).sheetDoneButton() }
            }
            .sheet(item: editingTarget, onDismiss: { dismissed(cleanup: false) }) { target in
                NavigationStack { BoardGroupEditorView(groupID: target.id, onPlayed: played).sheetDoneButton() }
            }
            .onDisappear {
                // A host that goes away takes its sheets with it without
                // running their dismissal; leave no flag behind.
                guard router.groupSheetHost == hostID, router.hasGroupSheet else { return }
                router.closeGroupSheets()
                dismissed(cleanup: true)
            }
    }

    /// "新建多板组…" creates the group immediately (so the editor has an id to
    /// work with) but the user may simply dismiss without naming or adding a
    /// member. If the sheet closes and the group is still exactly that — no
    /// members, default name — delete it rather than leave an empty phantom
    /// group in "管理多板组…".
    private func dismissed(cleanup: Bool) {
        // The editor's add-board list went with its sheet.
        router.addingMember = nil
        guard cleanup, let id = router.pendingNewGroupID else { return }
        router.pendingNewGroupID = nil
        guard let group = groupStore.groups.first(where: { $0.id == id }) else { return }
        guard group.members.isEmpty, group.name == BoardGroupStore.defaultNewGroupName else { return }
        groupStore.remove(id: id)
        if selectionStore.target == .group(id) {
            selectionStore.target = .single
        }
    }
}

/// A 完成 button for the group sheets opened from the Control Center, so
/// they close without a swipe (pointer and keyboard on iPad, VoiceOver).
private struct SheetDoneButton: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.toolbar {
            MenuToolbarItem(placement: .confirmationAction) {
                Button("完成") { dismiss() }
            }
        }
    }
}

private extension View {
    func sheetDoneButton() -> some View { modifier(SheetDoneButton()) }
}

extension BoardGroupStore {
    /// The name "新建多板组…" gives the group it creates.
    static var defaultNewGroupName: String { String(localized: "多板组") }
}
