import SwiftUI

@Observable @MainActor
final class AppRouter {
    var selectedTab: AppTab = .initialSelection()

    // The group sheets (新建/编辑/管理多板组 and the editor's add-board list).
    // They are app state, not state of the view that presents them: the
    // control centre's copies ride a lazy list row that a status refresh
    // rebuilds, and the add-board sheet closed by itself on Mac. Only the host
    // that was asked (`groupSheetHost`) presents them: the root view's
    // (`windowSheetHost`) for the embedded control centre, a sheet's own
    // for a control centre that is a sheet itself.
    static let windowSheetHost = UUID()
    var groupSheetHost: UUID?
    var isManagingGroups = false
    /// The group "新建多板组…" just created, being edited in a sheet.
    var newGroupID: UUID?
    /// Read back by the new-group sheet's `onDismiss`, after `newGroupID` is nil.
    var pendingNewGroupID: UUID?
    /// The numbered default name that group was created with, so the
    /// dismissal can tell it is still untouched.
    var pendingNewGroupName: String?
    var editingGroupID: UUID?
    /// The editor (one live instance, not just a group: a group can be open in
    /// two editors) that has its add-board list up, and the group it edits.
    struct AddingMember: Equatable {
        let editor: UUID
        let group: UUID
    }
    var addingMember: AddingMember?

    /// What the control centre's 编辑组, 新建多板组… and 管理 do: asks one
    /// host to present the group sheet.
    func presentGroupSheet(host: UUID, manage: Bool = false, newGroup: BoardGroup? = nil, editing: UUID? = nil) {
        groupSheetHost = host
        isManagingGroups = manage
        pendingNewGroupID = newGroup?.id
        pendingNewGroupName = newGroup?.name
        newGroupID = newGroup?.id
        editingGroupID = editing
    }

    func closeGroupSheets() {
        isManagingGroups = false
        newGroupID = nil
        editingGroupID = nil
        addingMember = nil
    }
    var hasGroupSheet: Bool { isManagingGroups || newGroupID != nil || editingGroupID != nil }

    /// One-shot launch gate (user requirement: "刚打开app同步时，完成同步再显示预览画面，不要
    /// 让预览画面闪一下"): the boot loader never waits for the board, and
    /// `autoReconnect` only starts after drafts restore, so every board
    /// preview would otherwise draw a local frame first — a default face, a
    /// restored draft, or the Text tab's stitched-draft/caption preview — and
    /// then visibly swap to the board's real frame once `BoardSyncCoordinator`
    /// finishes. While this is `true`, preview rows hold a blank frame
    /// instead. Armed once at launch (only when a board is known, so a
    /// fresh install with nothing to reconnect to never gates anything), and
    /// released the first time that first sync ends, fails, or times out —
    /// never re-armed later in the run.
    private(set) var launchPreviewPending = false
    private var launchGateUsed = false

    /// Arms the gate for at most `timeout` before releasing it unconditionally,
    /// so a board that never answers (out of range, powered off) cannot leave
    /// every preview blank for the rest of the session. No-op if the gate is
    /// already armed, or was already used and released earlier this launch.
    func armLaunchPreviewGate(timeout: Duration = .seconds(8)) {
        guard !launchGateUsed, !launchPreviewPending else { return }
        launchGateUsed = true
        launchPreviewPending = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: timeout)
            self?.releaseLaunchPreviewGate()
        }
    }

    /// Idempotent: safe to call from every early-return path that should open
    /// the gate, and safe to call again once the timeout races a real release.
    func releaseLaunchPreviewGate() {
        launchPreviewPending = false
    }

    func showBoardMode(_ mode: BoardResumeMode) {
        switch mode {
        case .control: selectedTab = .control
        case .text: selectedTab = .text
        case .lipSync: selectedTab = .lipSync
        case .performance, .video:
            let page: PerformanceTabMode = mode == .video ? .video : .performance
            UserDefaults.standard.set(page.rawValue, forKey: PerformanceTabMode.storageKey)
            selectedTab = .presetLive
        }
    }
}
