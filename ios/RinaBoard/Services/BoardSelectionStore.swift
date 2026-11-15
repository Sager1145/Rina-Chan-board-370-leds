import Foundation
import RinaCore

/// Persists the scope: the boards the board-wide controls act on. Until the
/// board bar replaces the "控制对象" menu the scope has one of two shapes, the
/// current board or one saved group, and `target` is that shape.
@Observable
@MainActor
final class BoardSelectionStore {
    static let selectionKey = "boardSelection.v1"
    /// The previous version's key. It is still written, so that version
    /// lands on a sensible target after a downgrade.
    static let legacyTargetKey = "controlTarget.groupID"
    /// The targeted group's id, empty for a single board. The units cannot
    /// name a group on their own: two mirror groups may hold the same
    /// boards, and a group of one board looks like that board. Goes away
    /// with the "控制对象" menu.
    static let targetGroupKey = "boardSelection.targetGroup"

    /// The chosen target as stored: a group that was deleted since still
    /// reads as `.group` here until `validate()` runs.
    var target: ControlTarget {
        didSet {
            guard target != oldValue else { return }
            persistTarget()
            refresh(targetChanged: true)
        }
    }
    /// `target` as units, the form that is persisted.
    private(set) var selection: BoardSelection

    @ObservationIgnored private let groups: BoardGroupStore
    @ObservationIgnored private let sessions: BoardSessionStore
    @ObservationIgnored private let boards: BoardStore
    @ObservationIgnored private let defaults: UserDefaults
    /// The session the recorded single board belongs to; nil until the
    /// first refresh, when the restored record counts for whichever session
    /// is active at launch.
    @ObservationIgnored private var recordedSessionID: BoardSession.ID?

    /// - Parameter lastBoardID: the `physicalBoardID` of the board the
    ///   previous version would reconnect to, for the first launch after an
    ///   update.
    init(groups: BoardGroupStore, sessions: BoardSessionStore, boards: BoardStore,
         defaults: UserDefaults = .standard, lastBoardID: String?) {
        self.groups = groups
        self.sessions = sessions
        self.boards = boards
        self.defaults = defaults
        let legacy = defaults.string(forKey: Self.legacyTargetKey) ?? ""
        let stored = defaults.data(forKey: Self.selectionKey)
            .flatMap { try? JSONDecoder().decode(BoardSelection.self, from: $0) }
        // An old key that no longer matches what this version wrote beside
        // the selection means the previous version ran since and changed
        // the target, so its choice is the newer one.
        let restored: BoardSelection
        let targetGroup: String
        if let stored, SelectionMigration.legacyTarget(for: stored) == legacy {
            restored = stored
            targetGroup = defaults.string(forKey: Self.targetGroupKey) ?? ""
        } else {
            targetGroup = legacy
            restored = SelectionMigration.migrate(
                legacyTarget: legacy,
                groups: groups.groups.map {
                    .init(id: $0.id, isStitched: $0.mode == .stitched, memberIDs: $0.members.map(\.physicalBoardID))
                },
                lastBoardID: lastBoardID
            ).selection
        }
        selection = restored
        if let id = UUID(uuidString: targetGroup), groups.groups.contains(where: { $0.id == id }) {
            target = .group(id)
        } else {
            target = .single
        }
        persist()
        persistTarget()
        track()
    }

    /// `target`, with a group that no longer exists read as `.single`.
    var resolvedTarget: ControlTarget {
        guard case .group(let id) = target, groups.groups.contains(where: { $0.id == id }) else { return .single }
        return target
    }

    /// The saved group the scope is; nil for a single board.
    var targetedGroup: BoardGroup? {
        guard case .group(let id) = resolvedTarget else { return nil }
        return groups.groups.first { $0.id == id }
    }

    /// The link the board in scope `boardID` is reached by now. The one
    /// current board is in scope also before it has said who it is.
    func connection(forBoard boardID: String) -> BoardConnection? {
        if resolvedTarget == .single { return sessions.active.connection }
        return sessions.session(matchingGroupMember: boardID)?.connection
    }

    /// The boards in scope, as what an output started now is bound to. The
    /// current board is bound by its link, so a later change of the current
    /// board does not move the output; a group's boards are bound by
    /// identity, so one that returns over another link is still a member.
    var outputMembers: [OutputGroup.Member] {
        guard case .group(let id) = resolvedTarget, let group = groups.groups.first(where: { $0.id == id }) else {
            return [OutputGroup.Member(sessions.active.connection)]
        }
        return group.members.map { member in
            OutputGroup.Member(id: member.physicalBoardID) { [sessions] in
                sessions.session(matchingGroupMember: member.physicalBoardID)?.connection
            }
        }
    }

    /// Resets a target whose group was deleted. Changes observed state, so
    /// it must not be called from a view's `body`.
    func validate() {
        target = resolvedTarget
    }

    /// The units that stand for `target`. A group that can play as a stitch
    /// is one unit, any other group is its boards, and a single board is the
    /// active one. `previous` is returned for a single board whose identity
    /// is not known yet.
    static func selection(
        for target: ControlTarget, groups: [BoardGroup], activeBoardID: String?, previous: BoardSelection
    ) -> BoardSelection {
        if case .group(let id) = target, let group = groups.first(where: { $0.id == id }) {
            let members = group.members.map(\.physicalBoardID)
            if group.mode == .stitched, members.count >= EngagedStitch.minMembers {
                return BoardSelection(units: [.stitch(id)], stitches: [EngagedStitch(id: id, memberIDs: members)])
            }
            return BoardSelection(units: members.map(SelectionUnit.board), stitches: [])
        }
        if let activeBoardID {
            return BoardSelection(units: [.board(activeBoardID)], stitches: [])
        }
        return previous
    }

    /// Follows group edits, the active board and its saved record, which
    /// change the units of an unchanged target.
    private func track() {
        withObservationTracking {
            refresh(targetChanged: false)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.track() }
        }
    }

    private func refresh(targetChanged: Bool) {
        let active = sessions.active
        // A board that has not answered yet has no identity: the board
        // recorded before stands in for it, unless that record belongs to
        // the target just left or to another session.
        let keptBoard: BoardSelection
        if !targetChanged, recordedSessionID == nil || recordedSessionID == active.id,
           selection.units.count == 1, case .board = selection.units[0] {
            keptBoard = selection
        } else {
            keptBoard = .empty
        }
        recordedSessionID = active.id
        let derived = Self.selection(
            for: target, groups: groups.groups,
            activeBoardID: active.connection.boardIdentity ?? active.connection.lastKnownBoardIdentity
                ?? savedIdentity(of: active),
            previous: keptBoard
        )
        guard derived != selection else { return }
        selection = derived
        persist()
    }

    /// The name the board `physicalBoardID` was saved under, for a board that is offline.
    func savedName(forBoard physicalBoardID: String) -> String? {
        boards.boards.first { $0.physicalBoardID == physicalBoardID }?.name
    }

    /// The identity saved with the board `session` was opened for, which is
    /// known before that board answers.
    private func savedIdentity(of session: BoardSession) -> String? {
        let ids = Set(session.knownIdentifiers)
        return boards.boards.lazy.filter { ids.contains($0.id) }.compactMap(\.physicalBoardID).first
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(selection) else { return }
        if defaults.data(forKey: Self.selectionKey) != data {
            defaults.set(data, forKey: Self.selectionKey)
        }
        let legacy = SelectionMigration.legacyTarget(for: selection)
        if defaults.string(forKey: Self.legacyTargetKey) ?? "" != legacy {
            defaults.set(legacy, forKey: Self.legacyTargetKey)
        }
    }

    private func persistTarget() {
        let stored: String
        if case .group(let id) = target { stored = id.uuidString } else { stored = "" }
        if defaults.string(forKey: Self.targetGroupKey) ?? "" != stored {
            defaults.set(stored, forKey: Self.targetGroupKey)
        }
    }
}
