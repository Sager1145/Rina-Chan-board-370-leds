import Foundation
import RinaCore

/// One board as Settings lists it: its saved records (several when it was
/// saved under more than one address, e.g. BLE and then Wi-Fi), its live
/// session, or both.
@MainActor
struct SettingsBoard: Identifiable {
    /// The first saved record's id, or the session's board id when the board
    /// was never saved. Stable across launches, unlike `BoardSession.id`.
    let id: String
    var records: [KnownBoard]
    let session: BoardSession?

    var saved: KnownBoard? { records.first }

    var isConnected: Bool { session?.connection.connectionState == .connected }

    var name: String {
        (isConnected ? session?.connection.deviceName : nil) ?? saved?.name ?? session?.name ?? ""
    }

    /// F1: the board's name, with its group and place when it is in one of `groups`.
    func labelledName(in groups: [BoardGroup]) -> String {
        BoardGroupLabel.membership(groups: groups) { slot(in: $0) }?.text(boardName: name) ?? name
    }

    /// The board's 0-based place in `group`, or `nil` when it is not a member.
    func slot(in group: BoardGroup) -> Int? {
        guard let identity = session?.connection.boardIdentity ?? session?.connection.lastKnownBoardIdentity
            ?? records.compactMap(\.physicalBoardID).first else { return nil }
        return group.members.firstIndex { $0.physicalBoardID == identity }
    }
}

/// Which board the Settings pages under "此璃奈板" show and change: the
/// "config board".
///
/// It is Settings' own choice, kept apart from the board the other pages
/// control. Choosing a config board only stores an id here: it never selects
/// a session, so nothing a board is showing is interrupted, and nothing here
/// follows the control target after the first run.
@Observable @MainActor
final class SettingsBoardStore {
    static let defaultsKey = "settings.configBoard.v1"

    /// The chosen board's id; `nil` until the first board is known.
    private(set) var storedID: String? {
        didSet { defaults.set(storedID, forKey: Self.defaultsKey) }
    }

    @ObservationIgnored private let sessions: BoardSessionStore
    @ObservationIgnored private let boardStore: BoardStore
    @ObservationIgnored private let defaults: UserDefaults
    /// Stands in for a board with no session yet (saved, not dialled since
    /// launch), so its pages show an ordinary disconnected board. Making a
    /// session for it here would claim the app's empty first session and so
    /// change what the other pages control.
    @ObservationIgnored private let detachedConnection = BoardConnection()

    init(sessions: BoardSessionStore, boardStore: BoardStore, defaults: UserDefaults = .standard) {
        self.sessions = sessions
        self.boardStore = boardStore
        self.defaults = defaults
        storedID = defaults.string(forKey: Self.defaultsKey)
    }

    // MARK: Boards

    /// Saved boards in their saved order, then any live board session that no
    /// saved board accounts for — one entry per board.
    var boards: [SettingsBoard] {
        var boards: [SettingsBoard] = []
        var indexForSession: [UUID: Int] = [:]
        for record in boardStore.boards {
            let session = sessions.existingSession(for: record.id)
            if let session, let index = indexForSession[session.id] {
                boards[index].records.append(record)
                continue
            }
            if let session { indexForSession[session.id] = boards.count }
            boards.append(SettingsBoard(id: record.id, records: [record], session: session))
        }
        for session in sessions.sessions where indexForSession[session.id] == nil {
            guard let boardID = session.boardID else { continue }
            boards.append(SettingsBoard(id: boardID, records: [], session: session))
        }
        return boards
    }

    var connected: [SettingsBoard] { boards.filter(\.isConnected) }
    var offline: [SettingsBoard] { boards.filter { !$0.isConnected } }

    // MARK: Config board

    /// The board being configured, or `nil` when no board is known. A board
    /// that goes offline stays the config board.
    var current: SettingsBoard? {
        let boards = boards
        return chosenBoard(in: boards) ?? defaultBoard(in: boards)
    }

    /// The config board's connection. Every per-board Settings page reads
    /// and writes through this, never through the controlled board's.
    var connection: BoardConnection { current?.session?.connection ?? detachedConnection }

    func choose(_ board: SettingsBoard) {
        if storedID != board.id { storedID = board.id }
    }

    /// Chooses the listed board `id`; `false` when it is no longer known.
    @discardableResult
    func choose(id: String) -> Bool {
        guard let board = boards.first(where: { $0.id == id }) else { return false }
        choose(board)
        return true
    }

    /// The config board's name for the "正在设置" rows: F1 labelled with its
    /// group and place when it is in one of `labelGroups`, or the empty-state text.
    func configBoardName(labelGroups: [BoardGroup]) -> String {
        current?.labelledName(in: labelGroups) ?? String(localized: "还没有璃奈板")
    }

    /// What the board page lists, built from one pass over the boards: plain
    /// values, so the rows do no lookups of their own. `groups` are the saved
    /// groups, for the membership text.
    func rowSnapshots(groups: [BoardGroup]) -> [SettingsBoardRowSnapshot] {
        let boards = boards
        let currentID = (chosenBoard(in: boards) ?? defaultBoard(in: boards))?.id
        return boards.map { board in
            let state = board.session?.connection.connectionState
            let link: SettingsBoardRowSnapshot.Link = board.isConnected ? .online
                : (state?.isInProgress == true ? .connecting : .offline)
            let membership = BoardGroupLabel.membership(groups: groups) { board.slot(in: $0) }
            return SettingsBoardRowSnapshot(
                id: board.id, name: board.name, link: link,
                kind: link == .offline ? nil : board.session?.connection.transportKind?.linkLabel,
                group: membership.map { $0.isStitched ? "\($0.groupName) \($0.slot)/\($0.size)" : $0.groupName },
                isCurrent: board.id == currentID)
        }
    }

    /// Writes down the board `current` falls back to, so that it stops
    /// following the fallback rule: the first time a board is controlled, and
    /// after the chosen board was forgotten. Also re-keys the choice when a
    /// saved board's id changed under it (a board first saved by address
    /// takes its Bluetooth id once that is known).
    ///
    /// The first-run default waits until the app controls a board. Settings
    /// can be on screen before the launch reconnect has claimed a session,
    /// and writing the first known board down then would keep it for good
    /// in place of the board the app goes on to control.
    func settle() {
        if storedID == nil, controlledBoardID == nil { return }
        guard let board = current, storedID != board.id else { return }
        storedID = board.id
    }

    /// The id of the board the other pages control; `nil` while the app is
    /// still on its empty first session.
    var controlledBoardID: String? { sessions.active.boardID }

    private func chosenBoard(in boards: [SettingsBoard]) -> SettingsBoard? {
        guard let storedID else { return nil }
        if let board = boards.first(where: { board in
            board.id == storedID || board.records.contains { $0.id == storedID }
        }) { return board }
        // A live session still answers to an id its saved record gave up.
        guard let session = sessions.existingSession(for: storedID) else { return nil }
        return boards.first { $0.session === session }
    }

    /// Never chosen: the board the app was controlling, which is what the
    /// per-board pages showed before Settings had its own choice. Otherwise,
    /// and after the chosen board was forgotten, the first known board.
    private func defaultBoard(in boards: [SettingsBoard]) -> SettingsBoard? {
        if storedID == nil, let controlled = boards.first(where: { $0.session === sessions.active }) {
            return controlled
        }
        return boards.first
    }

    // MARK: Control scope

    /// Whether the other pages currently control `board`. Read-only: Settings
    /// shows it as a hint and never changes it.
    func isControlled(_ board: SettingsBoard, target: ControlTarget, groups: [BoardGroup]) -> Bool {
        switch target {
        case .single:
            return board.session === sessions.active
        case .group(let id):
            guard let group = groups.first(where: { $0.id == id }) else { return false }
            return board.slot(in: group) != nil
        }
    }
}

/// One row of the board page as plain values.
struct SettingsBoardRowSnapshot: Identifiable, Equatable {
    enum Link: Equatable { case online, connecting, offline }

    let id: String
    let name: String
    let link: Link
    /// "蓝牙" / "家庭 Wi-Fi" / "热点直连" while the board has a link.
    let kind: String?
    /// The group the board is in, with its place in a stitch.
    let group: String?
    let isCurrent: Bool

    /// "已连接 · 蓝牙 · 客厅 1/2".
    var detail: String {
        let state: String
        switch link {
        case .online: state = String(localized: "已连接")
        case .connecting: state = String(localized: "连接中…")
        case .offline: state = String(localized: "未连接")
        }
        return [state, kind, group].compactMap { $0 }.joined(separator: " · ")
    }
}
