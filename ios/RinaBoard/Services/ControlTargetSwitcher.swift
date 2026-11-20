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
    /// A group's run mode (拼接 / 同步), shown after the title.
    var detail: String? = nil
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
    /// The stitches the app is starting or playing, which name their boards too.
    private let engagedGroups: () -> [BoardGroup]
    /// Built on the first switch, as the control centre's own was.
    private(set) var connecting: ConnectionViewModel?

    init(boardStore: BoardStore, sessions: BoardSessionStore,
         groups: BoardGroupStore, selection: BoardSelectionStore,
         engagedGroups: @escaping () -> [BoardGroup] = { [] }) {
        self.engagedGroups = engagedGroups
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
        // Dismissing an alert must not build the model (and start its
        // Bonjour browse); only a switch does.
        set { if newValue == nil { connecting?.lastErrorMessage = nil } }
    }

    private var connectingModel: ConnectionViewModel {
        if let connecting { return connecting }
        // A saved-board dial rebuilds the endpoint from the saved record
        // and never reads browse results, so the switch starts no browse.
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        connecting = model
        return model
    }

    /// The saved record the active connection is on, by the id the saved
    /// boards use (a BLE UUID, a host, a hotspot storage id).
    var currentSavedBoardID: String? {
        let connection = sessions.active.connection
        let bleTransport = sessions.active.bleTransport
        switch connection.transportKind {
        case .bluetooth: return bleTransport.connectedPeripheralID?.uuidString
        case .wifi(let host, _):
            return boardStore.boards.first(where: { $0.lastHost == host || $0.id == host })?.id
        case .hotspot:
            // No apIP fallback: an unresolved/stale SSID must not silently
            // resolve to some other board's legacy shared-IP record. Prefer
            // this session's own expected SSID over the process-global
            // `lastJoinedSSID`, which a second board's session could have
            // overwritten since this one connected.
            let ssid = connection.expectedHotspotSSID ?? HotspotJoiner.lastJoinedSSID
            return ssid.map(KnownBoard.hotspotStorageID)
        case nil: return nil
        }
    }

    /// The choice that is the target now.
    var checkedChoice: ControlTargetChoice {
        if case .group(let id) = selection.resolvedTarget { return .group(id) }
        let rowID = ControlTargetBoardRows.selectedRowID(
            in: boardRows,
            activeSessionID: sessions.active.boardID == nil ? nil : sessions.active.id,
            currentBoardID: currentSavedBoardID
        )
        return rowID.map { .board($0) } ?? .currentSingle
    }

    /// A connected board that is not a saved one: it is the target with
    /// nothing checked among the saved rows, so the menu lists it as a line.
    private var unsavedConnectedBoardName: String? {
        let connection = sessions.active.connection
        guard connection.connectionState == .connected,
              !boardRows.contains(where: { $0.sessionID == sessions.active.id }),
              // A saved record of the same physical board is that board's row.
              !(connection.boardIdentity.map { identity in
                  boardRows.contains { $0.records.contains { $0.physicalBoardID == identity } }
              } ?? false) else { return nil }
        return connection.deviceName ?? String(localized: "当前面板")
    }

    /// The menu-bar menu's lines: every saved board (and a connected board
    /// that is not saved), then every group.
    var entries: [ControlTargetEntry] {
        Self.entries(rows: boardRows, groups: groups.groups, checked: checkedChoice,
                     unsavedBoardName: unsavedConnectedBoardName,
                     labelGroups: [selection.targetedGroup].compactMap { $0 } + engagedGroups())
    }

    nonisolated static func entries(rows: [ControlTargetBoardRow], groups: [BoardGroup],
                                    checked: ControlTargetChoice,
                                    unsavedBoardName: String? = nil,
                                    labelGroups: [BoardGroup] = []) -> [ControlTargetEntry] {
        let lines: [(ControlTargetChoice, String, String?)] =
            rows.map { row in
                let name = row.preferredBoard.name
                let label = BoardGroupLabel.membership(ofRecords: row.records, target: nil, engaged: labelGroups)
                return (.board(row.id), label?.text(boardName: name) ?? name, nil)
            }
            + (unsavedBoardName.map { [(.currentSingle, $0, nil)] } ?? [])
            + groups.map { (.group($0.id), $0.name, GroupRunMode.decide(for: $0, engaged: false, page: nil).labelText) }
        return lines.enumerated().map { index, line in
            ControlTargetEntry(choice: line.0, title: line.1, isChecked: line.0 == checked,
                               shortcutNumber: index < shortcutLimit ? index + 1 : nil, detail: line.2)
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
