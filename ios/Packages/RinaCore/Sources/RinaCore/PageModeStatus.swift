import Foundation

/// What every page shows about the boards it looks at (R1): the mode each
/// selected unit is in, and whether this page's main action would switch
/// any of them. A stitched set is one unit. Computed from what the boards
/// report; it sends nothing and takes nothing.
public struct PageModeStatus: Equatable, Sendable {
    public struct Board: Equatable, Sendable {
        public var id: String
        public var name: String
        public var mode: OutputArbitration.BoardMode
        public var autoIntervalMs: Int?
        /// The face cycle is the app's device-clock one, not the firmware's.
        public var isSyncedCycle: Bool
        /// How many boards the stitch this board plays in has.
        public var stitchSize: Int?

        public init(id: String, name: String, mode: OutputArbitration.BoardMode, autoIntervalMs: Int? = nil,
                    isSyncedCycle: Bool = false, stitchSize: Int? = nil) {
            self.id = id
            self.name = name
            self.mode = mode
            self.autoIntervalMs = autoIntervalMs
            self.isSyncedCycle = isSyncedCycle
            self.stitchSize = stitchSize
        }

        /// What the board is doing, in the words of the banner.
        public var activity: BoardActivity {
            BoardActivity(mode: mode, isSyncedCycle: isSyncedCycle, stitchSize: stitchSize,
                          autoIntervalMs: autoIntervalMs)
        }
    }

    /// A board, or a stitched set of boards, as one entry of the scope.
    public struct Unit: Equatable, Sendable {
        public var id: String
        public var name: String
        /// A stitch's members' ids in slot order, otherwise just the board.
        public var boardIDs: [String]
        public var isStitch: Bool
        /// The unit's mode. A stitch's is its first linked member's, with the slot
        /// dropped so equal stitches compare equal.
        public var mode: OutputArbitration.BoardMode
        public var autoIntervalMs: Int?
        /// This page's main action would take the unit out of this mode.
        public var willSwitch: Bool
        /// A stitch whose linked members are not all doing the same thing.
        public var isMixed: Bool
        public var isSyncedCycle: Bool
        public var stitchSize: Int?
    }

    public enum Summary: Equatable, Sendable {
        case empty
        /// One unit: its mode is shown by name.
        case single
        /// Several units, all in one mode.
        case same
        /// Several units in different modes.
        case mixed
    }

    public var page: ContentPage
    public var units: [Unit]
    public var summary: Summary

    /// The units the page's main action would switch from another mode.
    public var switching: [Unit] { units.filter(\.willSwitch) }
    /// A clear notice is due: some unit is in another mode than the page's.
    public var mismatch: Bool { !switching.isEmpty }

    public static func resolve(page: ContentPage, boards: [Board],
                               stitches: [(stitch: EngagedStitch, name: String)] = []) -> PageModeStatus {
        var units: [Unit] = []
        var placed = Set<String>()
        for board in boards where !placed.contains(board.id) {
            let set = stitches.first { entry in
                entry.stitch.memberIDs.contains(board.id)
                    && entry.stitch.memberIDs.allSatisfy { id in boards.contains { $0.id == id } }
            }
            let members: [Board]
            if let set {
                members = set.stitch.memberIDs.compactMap { id in boards.first { $0.id == id } }
            } else {
                members = [board]
            }
            placed.formUnion(members.map(\.id))
            // A member that dropped says nothing about the set: its mode is
            // the first member that is still linked, and the page's action
            // switches the set if it would switch any linked member.
            let first = members.first { $0.mode != .offline } ?? members[0]
            var mode = first.mode
            if set != nil, case .stitched(_, let phase) = mode { mode = .stitched(slot: 0, phase: phase) }
            let willSwitch = members.contains {
                let access = PageRelation.access(to: $0.mode, from: page)
                return access == .modeSwitch || access == .stitchConfirm
            }
            // Members that are away say nothing; the linked ones must agree.
            let linked = members.filter { $0.mode != .offline }
            let isMixed = set != nil && Set(linked.map { $0.activity.kind }).count > 1
            units.append(Unit(
                id: set.map { $0.stitch.id.uuidString } ?? board.id,
                name: set?.name ?? board.name,
                boardIDs: members.map(\.id), isStitch: set != nil, mode: mode,
                autoIntervalMs: first.autoIntervalMs,
                willSwitch: willSwitch, isMixed: isMixed,
                isSyncedCycle: first.isSyncedCycle, stitchSize: set?.stitch.memberIDs.count ?? first.stitchSize))
        }
        let summary: Summary
        switch units.count {
        case 0: summary = .empty
        case 1: summary = .single
        default: summary = units.allSatisfy { $0.mode == units[0].mode } ? .same : .mixed
        }
        return PageModeStatus(page: page, units: units, summary: summary)
    }
}
