import Foundation
import RinaCore

/// The boards the pages are looking at, and what each is doing: the input
/// of `PageRelation`. Reading it sends nothing and takes no board.
///
/// `boards` changes only when a board's name or mode really changes, so a
/// page that reads it is not redrawn for every preview sample a board
/// reports while it plays.
@Observable
@MainActor
final class PageScope {
    struct Board: Equatable, Sendable {
        /// The board's `physicalBoardID`, or a stand-in for the one current
        /// board while it has not said who it is.
        let id: String
        let name: String
        let mode: OutputArbitration.BoardMode
    }

    /// The boards an output started from a page goes to.
    private(set) var boards: [Board] = []
    /// The targeted group's boards, which is where the text page plays even
    /// when the current board is not one of them. Nil with a single board.
    private(set) var groupBoards: [Board]?

    @ObservationIgnored private let selection: BoardSelectionStore
    @ObservationIgnored private let sessions: BoardSessionStore
    @ObservationIgnored private let runtimes: BoardRuntimeStore
    @ObservationIgnored private let knownBoards: BoardStore

    init(selection: BoardSelectionStore, sessions: BoardSessionStore,
         runtimes: BoardRuntimeStore, knownBoards: BoardStore) {
        self.selection = selection
        self.sessions = sessions
        self.runtimes = runtimes
        self.knownBoards = knownBoards
        track()
    }

    /// With one known board a mode switch can surprise nobody, so its
    /// labelled button is the confirmation.
    var knownBoardCount: Int {
        max(knownBoards.boards.count, sessions.sessions.count, boards.count, groupBoards?.count ?? 0)
    }

    func boards(for page: ContentPage) -> [Board] {
        page == .text ? groupBoards ?? boards : boards
    }

    func relation(for page: ContentPage) -> PageRelation.Resolution {
        PageRelation.resolve(page: page, boards: boards(for: page).map { ($0.id, $0.mode) })
    }

    /// The link board `id` of the scope is reached by now.
    func connection(of id: String) -> BoardConnection? {
        if id == Self.currentBoardID { return sessions.active.connection }
        return sessions.session(matchingGroupMember: id)?.connection
    }

    /// Reads the scope now. `boards` follows by itself a moment later; a
    /// decision that must not be a moment late asks here.
    func refresh() {
        let active = sessions.active
        let members = sessions.arbiter.members(around: active.connection, limited: false)
        let group = selection.targetedGroup
        let current = members.map { member -> Board in
            let connection = member.connection()
            let name = group?.members.first { $0.physicalBoardID == member.id }?.displayName
            return board(id: member.id, name: connection?.deviceName ?? name ?? active.name, connection: connection)
        }
        let targeted = group?.members.map { member in
            let connection = sessions.session(matchingGroupMember: member.physicalBoardID)?.connection
            return board(id: member.physicalBoardID, name: connection?.deviceName ?? member.displayName,
                         connection: connection)
        }
        if current != boards { boards = current }
        if targeted != groupBoards { groupBoards = targeted }
    }

    private static let currentBoardID = "current"

    private func board(id: String, name: String, connection: BoardConnection?) -> Board {
        let mode = id.isEmpty
            ? connection.map { runtimes.runtime(on: $0).mode } ?? .offline
            : runtimes.runtime(for: id).mode
        return Board(id: id.isEmpty ? Self.currentBoardID : id, name: name, mode: mode)
    }

    private func track() {
        withObservationTracking {
            refresh()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.track() }
        }
    }
}
