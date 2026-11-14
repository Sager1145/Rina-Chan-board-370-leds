import Foundation
import RinaCore

/// One choice of the "控制对象" target: a saved board's row, whatever board
/// is connected when none is saved, or a multi-board group.
enum ControlTargetChoice: Hashable {
    case board(String)
    /// Single-board mode on whatever board is connected (or none), for when
    /// that board is not a saved one, so "单板" is always a choice.
    case currentSingle
    case group(UUID)
}

/// One line of the menu-bar "面板" menu.
struct ControlTargetEntry: Identifiable, Equatable {
    let choice: ControlTargetChoice
    let title: String
    let isChecked: Bool
    /// 1...5 for the first five entries, boards before groups; ⌘ plus this
    /// digit picks the entry from the keyboard.
    let shortcutNumber: Int?
    var id: ControlTargetChoice { choice }
}

/// Changes what the pages look at: the one place the "控制对象" menu and the
/// menu-bar "面板" menu share. Choosing only changes the target (and dials a
/// saved board that is not connected, as any connection does); it never
/// sends a board anything, which the pages' own sends and confirmations do.
@Observable
@MainActor
final class ControlTargetSwitcher {
    nonisolated static let shortcutLimit = 5

    private let boardStore: BoardStore
    private let sessions: BoardSessionStore
    private let groups: BoardGroupStore
    private let selection: BoardSelectionStore
    /// Built on the first switch, as the control centre's own was.
    private var connecting: ConnectionViewModel?

    init(boardStore: BoardStore, sessions: BoardSessionStore,
         groups: BoardGroupStore, selection: BoardSelectionStore) {
        self.boardStore = boardStore
        self.sessions = sessions
        self.groups = groups
        self.selection = selection
    }

    /// The saved boards, one row per physical board.
    var boardRows: [ControlTargetBoardRow] {
        ControlTargetBoardRows.make(boards: boardStore.boards) {
            sessions.existingSession(for: $0)?.id
        }
    }

    /// The saved board a switch from here is connecting, if any.
    var connectingSavedBoardID: String? { connecting?.connectingSavedBoardID }

    /// Only a switch started here locks the menus. The selected board being
    /// out of range and retrying must not trap the user there.
    var isSwitching: Bool { connectingSavedBoardID != nil }

    var lastErrorMessage: String? {
        get { connecting?.lastErrorMessage }
        set { connectingModel.lastErrorMessage = newValue }
    }

    private var connectingModel: ConnectionViewModel {
        if let connecting { return connecting }
        let model = ConnectionViewModel()
        connecting = model
        return model
    }

    /// The choice that is the target now.
    var checkedChoice: ControlTargetChoice {
        if case .group(let id) = selection.resolvedTarget { return .group(id) }
        let rowID = ControlTargetBoardRows.selectedRowID(
            in: boardRows,
            activeSessionID: sessions.active.boardID == nil ? nil : sessions.active.id,
            currentBoardID: sessions.active.connection.boardKey
        )
        return rowID.map { .board($0) } ?? .currentSingle
    }

    /// A connected board that is not a saved one: it is the target with
    /// nothing checked among the saved rows, so the menu lists it as a line.
    private var unsavedConnectedBoardName: String? {
        let connection = sessions.active.connection
        guard connection.connectionState == .connected,
              !boardRows.contains(where: { $0.sessionID == sessions.active.id }) else { return nil }
        return connection.deviceName ?? String(localized: "当前面板")
    }

    /// The menu-bar menu's lines: every saved board (and a connected board
    /// that is not saved), then every group.
    var entries: [ControlTargetEntry] {
        Self.entries(rows: boardRows, groups: groups.groups, checked: checkedChoice,
                     unsavedBoardName: unsavedConnectedBoardName)
    }

    nonisolated static func entries(rows: [ControlTargetBoardRow], groups: [BoardGroup],
                                    checked: ControlTargetChoice,
                                    unsavedBoardName: String? = nil) -> [ControlTargetEntry] {
        let lines: [(ControlTargetChoice, String)] =
            rows.map { (.board($0.id), $0.preferredBoard.name) }
            + (unsavedBoardName.map { [(.currentSingle, $0)] } ?? [])
            + groups.map { (.group($0.id), $0.name) }
        return lines.enumerated().map { index, line in
            ControlTargetEntry(choice: line.0, title: line.1, isChecked: line.0 == checked,
                               shortcutNumber: index < shortcutLimit ? index + 1 : nil)
        }
    }

    func select(_ choice: ControlTargetChoice) {
        switch choice {
        case .board(let id):
            guard let board = boardStore.boards.first(where: { $0.id == id }) else { return }
            selection.target = .single
            switchBoard(to: board)
        case .currentSingle:
            selection.target = .single
        case .group(let id):
            selection.target = .group(id)
        }
    }

    private func switchBoard(to board: KnownBoard) {
        guard !isSwitching else { return }
        let switcher = connectingModel
        let sessions = sessions, boardStore = boardStore
        Task {
            await switcher.connectSavedBoard(board, sessions: sessions, boardStore: boardStore)
        }
    }
}
