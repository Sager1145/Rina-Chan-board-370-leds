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
        /// The interval an auto cycle runs at, for "自动 2.5 秒".
        var autoIntervalMs: Int?
        /// The face cycle is the app's synced one, not the firmware's.
        var isSyncedCycle = false
        /// How many boards the stitch this board plays in has.
        var stitchSize: Int?
    }

    /// How long a connected board that has not said what it is doing is
    /// waited for (R11).
    @ObservationIgnored var readingTimeout: TimeInterval = 2

    /// The boards an output started from a page goes to.
    private(set) var boards: [Board] = []

    /// When each connected board that has not said what it is doing was
    /// first seen so, by board id.
    @ObservationIgnored private var unreadSince: [String: Date] = [:]
    /// Changes when a wait for an unread board runs out, so what reads
    /// `isReading` is evaluated again.
    private var readingRevision = 0

    @ObservationIgnored private let selection: BoardSelectionStore
    @ObservationIgnored private let sessions: BoardSessionStore
    @ObservationIgnored private let runtimes: BoardRuntimeStore

    init(selection: BoardSelectionStore, sessions: BoardSessionStore, runtimes: BoardRuntimeStore) {
        self.selection = selection
        self.sessions = sessions
        self.runtimes = runtimes
        track()
    }

    /// How many boards are connected now, saved or offline ones not
    /// counted (R2). With exactly one, a mode switch can surprise nobody,
    /// so its labelled button is the confirmation. A board reached over two
    /// links for a moment counts once.
    var connectedBoardCount: Int {
        var identities = Set<String>()
        for session in sessions.sessions + [sessions.active] where session.connection.connectionState == .connected {
            let connection = session.connection
            identities.insert(connection.boardIdentity ?? "link:\(ObjectIdentifier(connection).hashValue)")
        }
        return max(identities.count, boards.filter { $0.mode != .offline }.count)
    }

    /// What `page` shows about the boards in scope: each unit's mode, and
    /// whether the page's action would switch any of them. A stitched set
    /// is one unit. Reading it sends nothing.
    func modeStatus(for page: ContentPage) -> PageModeStatus {
        var stitches: [(stitch: EngagedStitch, name: String)] = []
        if let group = selection.targetedGroup, group.mode == .stitched,
           group.members.count >= EngagedStitch.minMembers {
            stitches = [(EngagedStitch(id: group.id, memberIDs: group.members.map(\.physicalBoardID)), group.name)]
        }
        return PageModeStatus.resolve(
            page: page,
            boards: statusBoards,
            stitches: stitches)
    }

    private var statusBoards: [PageModeStatus.Board] {
        boards.map { PageModeStatus.Board(id: $0.id, name: $0.name, mode: $0.mode,
                                          autoIntervalMs: $0.autoIntervalMs,
                                          isSyncedCycle: $0.isSyncedCycle, stitchSize: $0.stitchSize) }
    }

    /// The banner `page` shows: its tone and what each board is doing.
    func banner(for page: ContentPage) -> ModeBanner {
        ModeBanner.resolve(page: page, boards: statusBoards)
    }

    /// The stitch this app is preparing, playing or holding paused.
    func engagedStitches() -> [EngagedStitch] { runtimes.engagedStitches() }

    /// Stops the whole stitch `id` (the confirmation's "停止整个拼接").
    func stopStitch(_ id: UUID) async { await runtimes.stopStitch(id) }

    /// Whether the target is a group (mirror or stitched).
    var targetsGroup: Bool { selection.targetedGroup != nil }

    /// How `page` draws the boards in scope (A9).
    func previewKind(for page: ContentPage) -> PagePreviewKind {
        PagePreviewKind.resolve(page: page, targetIsStitched: selection.targetedGroup?.mode == .stitched
                                    || viewedBoardPlaysAStitch)
    }

    /// Sending text to the scope would take some, not all, of the members out
    /// of a stitch this app plays. Asked of the arbitration itself, so the
    /// button's title and the dialog cannot disagree: a whole stitch whose
    /// member has already left is restarted without a question.
    var holdsPartOfAStitch: Bool {
        let known = boards.filter { $0.mode != .unknown }.map(\.id)
        guard case .confirm(let conflict) = OutputArbitration.decide(
            .content(.text, boards: known), by: .user, in: arbitrationContext()) else { return false }
        return conflict.options.contains(.onlyTheseBoardsLeave)
    }

    /// The boards' modes as they are: a stitch this app plays and a
    /// timeline another device runs are protected, so they ask even with one
    /// connected board.
    func arbitrationContext() -> OutputArbitration.Context {
        var modes: [String: OutputArbitration.BoardMode] = [:]
        for board in boards where board.mode != .unknown { modes[board.id] = board.mode }
        return OutputArbitration.Context(modes: modes, stitches: engagedStitches(),
                                         connectedBoardCount: connectedBoardCount)
    }

    /// The one board in view is a member of a stitch this app plays: the
    /// text page then shows that stitch (B8) instead of an empty single board.
    private var viewedBoardPlaysAStitch: Bool {
        boards.contains { board in
            if case .stitched(_, let phase) = board.mode { return phase.locksOutput }
            return false
        }
    }

    /// At least one board of the scope has a link: the pages' output
    /// controls work then, not only while the board they are bound to is up.
    var anyBoardConnected: Bool {
        sessions.arbiter.anyConnected(around: sessions.active.connection)
    }

    func relation(for page: ContentPage) -> PageRelation.Resolution {
        PageRelation.resolve(page: page, boards: boards.map { ($0.id, $0.mode) })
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
        let engaged = runtimes.engagedGroups()
        let current = members.map { member -> Board in
            let connection = member.connection()
            let name = group?.members.first { $0.physicalBoardID == member.id }?.displayName
            let boardName = connection?.deviceName ?? name ?? active.name
            // F1: a board of the targeted or a running group says which.
            let label = BoardGroupLabel.membership(ofBoard: member.id, target: group, engaged: engaged)
            return board(id: member.id, name: label?.text(boardName: boardName) ?? boardName, connection: connection)
        }
        if current != boards { boards = current }
        trackUnread(current)
    }

    /// A connected board whose status is not known is asked once more (a
    /// read, which sends nothing that changes it) and waited for only for
    /// `readingTimeout`: a board that never answers must not lock the scope.
    private func trackUnread(_ current: [Board]) {
        let unread = current.filter { $0.mode == .unknown }.map(\.id)
        unreadSince = unreadSince.filter { unread.contains($0.key) }
        let fresh = unread.filter { unreadSince[$0] == nil }
        guard !fresh.isEmpty else { return }
        let now = Date()
        for id in fresh {
            unreadSince[id] = now
            guard let connection = connection(of: id) else { continue }
            Task { [weak self] in
                _ = try? await connection.getStatus()
                self?.refresh()
            }
        }
        let wait = readingTimeout
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            self?.readingRevision += 1
        }
    }

    /// A connected board in scope has not said what it is doing yet, and
    /// has been waited for for less than `readingTimeout`. A page's start
    /// action waits for it.
    func isReading(for page: ContentPage) -> Bool {
        guard relation(for: page).summary == .reading else { return false }
        _ = readingRevision
        let now = Date()
        return boards.contains {
            $0.mode == .unknown && now.timeIntervalSince(unreadSince[$0.id] ?? now) < readingTimeout
        }
    }

    private static let currentBoardID = "current"

    private func board(id: String, name: String, connection: BoardConnection?) -> Board {
        let runtime = id.isEmpty
            ? connection.map { runtimes.runtime(on: $0) } ?? BoardRuntime(physicalBoardID: id, mode: .offline)
            : runtimes.runtime(for: id)
        return Board(id: id.isEmpty ? Self.currentBoardID : id, name: name, mode: runtime.mode,
                     autoIntervalMs: runtime.autoIntervalMs, isSyncedCycle: runtime.isSyncedCycle,
                     stitchSize: runtime.stitchSize)
    }

    private func track() {
        withObservationTracking {
            refresh()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.track() }
        }
    }
}
