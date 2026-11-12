import Foundation

/// Turns the old single "control target" into the selection model, without
/// touching the old data: the group list and the old key stay readable by
/// the previous app version.
public enum SelectionMigration {
    /// A saved group as the old model stored it.
    public struct LegacyGroup: Equatable, Sendable {
        public var id: UUID
        /// `true` for a stitched group, `false` for a mirror group.
        public var isStitched: Bool
        /// `physicalBoardID`s in slot order.
        public var memberIDs: [String]

        public init(id: UUID, isStitched: Bool, memberIDs: [String]) {
            self.id = id
            self.isStitched = isStitched
            self.memberIDs = memberIDs
        }
    }

    public struct Result: Equatable, Sendable {
        public var selection: BoardSelection
        /// Groups to mark as engaged stitches.
        public var engagedStitchIDs: [UUID]

        public init(selection: BoardSelection, engagedStitchIDs: [UUID]) {
            self.selection = selection
            self.engagedStitchIDs = engagedStitchIDs
        }
    }

    /// - Parameters:
    ///   - legacyTarget: the stored `controlTarget.groupID` string; empty
    ///     meant "single board".
    ///   - groups: every saved group.
    ///   - lastBoardID: the `physicalBoardID` of the board that was current
    ///     when the old version last ran, if known.
    public static func migrate(legacyTarget: String, groups: [LegacyGroup], lastBoardID: String?) -> Result {
        guard let id = UUID(uuidString: legacyTarget), let group = groups.first(where: { $0.id == id }) else {
            // No group target, or one whose group was deleted.
            let units = lastBoardID.map { [SelectionUnit.board($0)] } ?? []
            return Result(selection: BoardSelection(units: units, stitches: []), engagedStitchIDs: [])
        }
        // The old target only had to name an existing group, so a stitched
        // one may have lost members since; too few to play is not a stitch.
        if group.isStitched, group.memberIDs.count >= EngagedStitch.minMembers {
            let stitch = EngagedStitch(id: group.id, memberIDs: group.memberIDs)
            return Result(
                selection: BoardSelection(units: [.stitch(group.id)], stitches: [stitch]),
                engagedStitchIDs: [group.id]
            )
        }
        // Otherwise the group is only a saved combination: select its
        // boards, or the last board when it has none left.
        let boards = group.memberIDs.isEmpty ? lastBoardID.map { [$0] } ?? [] : group.memberIDs
        return Result(
            selection: BoardSelection(units: boards.map(SelectionUnit.board), stitches: []),
            engagedStitchIDs: []
        )
    }

    /// The value to keep writing under the old key, so a downgrade lands on
    /// a sensible target: the stitch's id when the selection is exactly one
    /// stitch, otherwise empty ("single board").
    public static func legacyTarget(for selection: BoardSelection) -> String {
        guard selection.units.count == 1, case .stitch(let id) = selection.units[0] else { return "" }
        return id.uuidString
    }
}
