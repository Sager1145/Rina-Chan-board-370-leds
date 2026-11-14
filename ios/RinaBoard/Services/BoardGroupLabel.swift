import Foundation

/// F1: where a board sits in the group it is shown under, so every item that
/// names a grouped board can say which group it belongs to.
///
/// The group that counts is the one the control target names; failing that,
/// one this app is running (preparing, playing or paused). Several can be
/// engaged at once, so the lookup takes a list. A board in none of them is
/// shown by its own name.
struct BoardGroupLabel: Equatable, Sendable {
    let groupName: String
    /// 1-based place of the board in the group.
    let slot: Int
    let size: Int
    let isStitched: Bool

    /// The first of `groups` that `slotIn` places the board in.
    static func membership(groups: [BoardGroup], slotIn: (BoardGroup) -> Int?) -> BoardGroupLabel? {
        for group in groups {
            if let index = slotIn(group) { return BoardGroupLabel(group: group, slotIndex: index) }
        }
        return nil
    }

    /// The group `boardID` is shown under, or nil.
    static func membership(ofBoard boardID: String, target: BoardGroup?, engaged: [BoardGroup]) -> BoardGroupLabel? {
        for group in ([target].compactMap { $0 } + engaged) {
            if let label = label(ofBoard: boardID, in: group) { return label }
        }
        return nil
    }

    /// The same for a saved board known by its records: its verified identity,
    /// or a record id the group remembers it by.
    static func membership(ofRecords records: [KnownBoard], target: BoardGroup?, engaged: [BoardGroup]) -> BoardGroupLabel? {
        let identities = Set(records.compactMap { $0.physicalBoardID?.uppercased() })
        let ids = Set(records.map(\.id))
        for group in ([target].compactMap { $0 } + engaged) {
            guard let index = group.members.firstIndex(where: {
                identities.contains($0.physicalBoardID.uppercased()) || !ids.isDisjoint(with: $0.knownBoardIDs)
            }) else { continue }
            return BoardGroupLabel(groupName: group.name, slot: index + 1, size: group.members.count,
                                   isStitched: group.mode == .stitched)
        }
        return nil
    }

    static func label(ofBoard boardID: String, in group: BoardGroup) -> BoardGroupLabel? {
        guard let index = group.members.firstIndex(where: {
            $0.physicalBoardID.caseInsensitiveCompare(boardID) == .orderedSame
        }) else { return nil }
        return BoardGroupLabel(groupName: group.name, slot: index + 1, size: group.members.count,
                               isStitched: group.mode == .stitched)
    }

    /// "Rina-48E09 · Living room 1/2" for a stitch, "Rina-48E09 · Living room"
    /// for a mirror.
    func text(boardName: String) -> String {
        if isStitched {
            return String(format: NSLocalizedString("%1$@ · %2$@ %3$lld/%4$lld",
                                                    comment: "board name, its stitched group, its place and the group size"),
                          boardName, groupName, Int64(slot), Int64(size))
        }
        return String(format: NSLocalizedString("%1$@ · %2$@", comment: "board name, its mirror group"),
                      boardName, groupName)
    }
}

extension BoardGroupLabel {
    /// The label of the board with 0-based place `slotIndex` in `group`.
    init(group: BoardGroup, slotIndex: Int) {
        self.init(groupName: group.name, slot: slotIndex + 1, size: group.members.count,
                  isStitched: group.mode == .stitched)
    }
}
