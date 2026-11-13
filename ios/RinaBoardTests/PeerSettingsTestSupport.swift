import Foundation
@testable import RinaBoard

/// A Control Center model whose brightness, colour and auto interval go to
/// every member of `group`, as in the app while that group is the control
/// target.
@MainActor
func groupControlCenterModel(
    group: UUID, sessions: BoardSessionStore, groups: BoardGroupStore, defaults: UserDefaults
) -> BoardControlCenterModel {
    let selection = BoardSelectionStore(
        groups: groups, sessions: sessions, boards: BoardStore(defaults: defaults),
        defaults: defaults, lastBoardID: nil
    )
    selection.target = .group(group)
    let controls = BoardControlCenterModel()
    controls.peerSettings = PeerSettingsDispatcher(
        sessions: sessions, groups: groups, selection: selection, defaults: defaults
    )
    return controls
}
