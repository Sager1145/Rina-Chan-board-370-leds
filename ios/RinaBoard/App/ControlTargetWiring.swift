import SwiftUI

/// Feeds `BoardSelectionStore.target` to the services that act on it. A
/// modifier of its own, rather than part of the `App` body, so a test can
/// mount exactly what the app mounts.
struct ControlTargetWiring: ViewModifier {
    let selection: BoardSelectionStore
    let sessions: BoardSessionStore
    let groups: BoardGroupStore
    let autoConnector: GroupAutoConnector
    let autoCycle: SyncedAutoCycle
    let editor: ControlViewModel
    /// Distinguishes the launch-time restore of `selection.target` (the
    /// `onChange(initial: true)` first call) from every later, genuine
    /// change.
    @State private var hasRestoredControlTarget = false

    /// What the pages look at: the target and, for a single board, which
    /// board is current.
    private struct Scope: Equatable {
        let target: ControlTarget
        let board: ObjectIdentifier
        /// The session the app starts with, before any board is known. Going
        /// from it to the first board is not the person changing the scope.
        let isUnbound: Bool
    }

    func body(content: Content) -> some View {
        content
        // Looking at other boards sends nothing and ends no output. The one
        // thing that ends is the editor's live preview, which was turned on
        // for the boards looked at before.
        .onChange(of: Scope(target: selection.target, board: ObjectIdentifier(sessions.active),
                            isUnbound: sessions.active.boardID == nil)) { old, _ in
            if !old.isUnbound { editor.scopeChanged() }
        }
        .onChange(of: selection.target, initial: true) { oldTarget, newTarget in
            // The very first call (`initial: true`) is a launch-time
            // restore of the persisted target, not a user choice. Every
            // later call is a real change to the stored value, i.e. an
            // explicit selection.
            let isExplicitChange = hasRestoredControlTarget
            hasRestoredControlTarget = true
            // Choosing another target turns the synced cycle off, so the
            // mode control never shows "manual" over boards still cycling.
            if oldTarget != newTarget { autoCycle.stop() }
            if isExplicitChange { showMember(of: newTarget) }
            // Auto-connect every member of a freshly-targeted group —
            // both an explicit "控制对象" choice and this launch-time
            // restore (requirement: "切换到多板组时自动连接多个板子" and "on
            // app launch/foreground when the persisted target is a
            // group"). Only an explicit change clears user-
            // disconnect blocks and retry caps.
            if !MacHardwareTestLaunch.isActive {
                autoConnector.setTarget(newTarget, isExplicit: isExplicitChange)
            }
        }
    }

    /// The pages show the current board. Choosing a group it is not a
    /// connected member of moves them to a member that is, so they show a
    /// board the choice is about. Nothing is sent, no output ends, and the
    /// board shown has no part in what the group's boards receive. A
    /// launch-time restore never moves the pages (only explicit choices do).
    private func showMember(of target: ControlTarget) {
        guard case .group(let id) = target, let group = groups.groups.first(where: { $0.id == id }) else { return }
        let connected = group.members
            .compactMap { sessions.session(matchingGroupMember: $0.physicalBoardID) }
            .filter { $0.connection.connectionState == .connected }
        guard let first = connected.first, !connected.contains(where: { $0 === sessions.active }) else { return }
        sessions.select(first)
    }
}
