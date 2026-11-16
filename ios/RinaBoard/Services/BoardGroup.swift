import Foundation
import RinaCore

/// A saved multi-board layout (BOARD_GROUP_SPEC.md §3). Members are stored
/// left-to-right by `physicalBoardID` — the handshake `BoardConnection.
/// boardIdentity` — never by BLE UUID, host, or Bonjour name, so a group
/// survives a board reconnecting over a different transport.
public struct BoardGroup: Codable, Equatable, Identifiable, Sendable {
    /// One member's saved slot: the board UUID and a snapshot of its name
    /// for display while the board is offline; a connected board's live name
    /// always wins. `GroupAutoConnector` finds the saved records to dial by
    /// `KnownBoard.physicalBoardID`.
    public struct Member: Codable, Equatable, Sendable {
        public var physicalBoardID: String
        public var displayName: String

        public init(physicalBoardID: String, displayName: String) {
            self.physicalBoardID = physicalBoardID
            self.displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public enum Mode: String, Codable, Sendable {
        case stitched, mirror
    }

    public var id: UUID
    public var name: String
    /// Ordered left→right.
    public var members: [Member]
    /// Gap (virtual columns) after member `i`, for `i` in `0..<members.count-1`.
    public var gapsAfter: [Int]
    public var mode: Mode
    /// Bumped on any change to `members`/`gapsAfter`/`mode` order or shape
    /// (BOARD_GROUP_SPEC §3) — a running `BoardGroupCoordinator.play` aborts
    /// rather than write to a group whose layout moved under it.
    public var layoutRevision: Int

    public init(id: UUID = UUID(), name: String, members: [Member] = [], gapsAfter: [Int] = [],
                mode: Mode = .stitched, layoutRevision: Int = 0) {
        self.id = id
        self.name = name
        self.members = members
        self.gapsAfter = gapsAfter
        self.mode = mode
        self.layoutRevision = layoutRevision
    }

    public static let maxMembers = 5
    public static let minMembersToPlay = 2
    public static let maxGap = StitchedScreenLayout.maxGap
    public static let defaultGap = StitchedScreenLayout.defaultGap

    /// The `StitchedScreenLayout` this group's current members/gaps describe,
    /// or `nil` when `members` is empty (no layout to build).
    public var stitchedLayout: StitchedScreenLayout? {
        guard !members.isEmpty else { return nil }
        return try? StitchedScreenLayout(slotCount: members.count, gapsAfter: gapsAfter)
    }
}

/// Persists `BoardGroup`s as one JSON array in `UserDefaults` (matching
/// `BoardStore`'s whole-document-replace shape). Decode failure keeps the
/// existing in-memory list (and the persisted key) untouched rather than
/// silently discarding saved groups.
@Observable
@MainActor
public final class BoardGroupStore {
    private static let defaultsKey = "com.rinachan.board.groups"

    public private(set) var groups: [BoardGroup] = []

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        load()
    }

    private func load() {
        guard let data = defaults.data(forKey: Self.defaultsKey) else { return }
        guard let decoded = try? JSONDecoder().decode([BoardGroup].self, from: data) else { return }
        groups = decoded
        if deduplicateNames() { persist() }
    }

    // MARK: - Names

    /// Whitespace-, case- and width-insensitive identity of a group name.
    nonisolated static func nameKey(_ name: String) -> String {
        String(name.unicodeScalars.filter { !$0.properties.isWhitespace })
            .folding(options: [.caseInsensitive, .widthInsensitive], locale: nil)
    }

    /// A group name within `RinaLinkConstants.maxGroupNameChars` characters
    /// (grapheme clusters), trimmed.
    nonisolated static func limitedName(_ name: String) -> String {
        clampedName(name, maxCharacters: RinaLinkConstants.maxGroupNameChars)
    }

    /// `base` + " n", with `base` cut first so the result stays within the limit.
    nonisolated static func suffixedName(_ base: String, _ number: Int) -> String {
        let suffix = " \(number)"
        let cut = clampedName(base, maxCharacters: max(RinaLinkConstants.maxGroupNameChars - suffix.count, 0))
        return cut.isEmpty ? String(number) : cut + suffix
    }

    private nonisolated static func clampedName(_ name: String, maxCharacters: Int) -> String {
        String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxCharacters))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    nonisolated static func defaultName(_ number: Int) -> String {
        String(format: NSLocalizedString("面板组 %lld", comment: "default name of a new board group; argument is its number"), Int64(number))
    }

    /// Whether another group (not `excluding`) already has `name`.
    public func isNameTaken(_ name: String, excluding id: UUID? = nil) -> Bool {
        let key = Self.nameKey(name)
        return groups.contains { $0.id != id && Self.nameKey($0.name) == key }
    }

    /// The lowest numbered default name nobody uses yet.
    public func nextDefaultName() -> String {
        var n = 1
        while isNameTaken(Self.defaultName(n)) { n += 1 }
        return Self.defaultName(n)
    }

    /// The first group with a name keeps it; later ones get the lowest free
    /// numeric suffix (blank names get a default name). Returns whether
    /// anything changed.
    private func deduplicateNames() -> Bool {
        var changed = false
        var used = Set<String>()
        for index in groups.indices {
            let trimmed = Self.limitedName(groups[index].name)
            if trimmed.isEmpty { continue }
            used.insert(Self.nameKey(trimmed))
        }
        var seen = Set<String>()
        for index in groups.indices {
            let trimmed = Self.limitedName(groups[index].name)
            var name = trimmed
            if trimmed.isEmpty {
                var n = 1
                while used.contains(Self.nameKey(Self.defaultName(n))) { n += 1 }
                name = Self.defaultName(n)
                used.insert(Self.nameKey(name))
            } else if seen.contains(Self.nameKey(trimmed)) {
                var n = 2
                while used.contains(Self.nameKey(Self.suffixedName(trimmed, n))) { n += 1 }
                name = Self.suffixedName(trimmed, n)
                used.insert(Self.nameKey(name))
            }
            seen.insert(Self.nameKey(name))
            if name != groups[index].name { groups[index].name = name; changed = true }
        }
        return changed
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(groups) else { return }
        defaults.set(data, forKey: Self.defaultsKey)
    }

    // MARK: - Played layout

    /// The slice of the group bitmap each board was last uploaded, and for
    /// which timeline. `GET_SCROLL_META` reports neither `viewportX` nor
    /// `virtualWidth`, so after a relaunch this record is the only evidence
    /// of what the boards are showing: `BoardGroupCoordinator` takes a
    /// running scroll over without re-uploading only while the group's
    /// current layout still gives every member the viewport recorded here.
    public struct PlayedLayout: Codable, Equatable, Sendable {
        public var timelineId: String
        public var virtualWidth: Int
        /// `viewportX` by `physicalBoardID`.
        public var viewportXs: [String: Int]

        public init(timelineId: String, virtualWidth: Int, viewportXs: [String: Int]) {
            self.timelineId = timelineId
            self.virtualWidth = virtualWidth
            self.viewportXs = viewportXs
        }
    }

    private static let playedLayoutsKey = "com.rinachan.board.groups.playedLayouts"

    private func loadPlayedLayouts() -> [String: PlayedLayout] {
        guard let data = defaults.data(forKey: Self.playedLayoutsKey),
              let decoded = try? JSONDecoder().decode([String: PlayedLayout].self, from: data) else { return [:] }
        return decoded
    }

    /// The layout `groupID`'s boards were last uploaded, or `nil` if none was
    /// ever recorded. Kept apart from `groups` so recording it neither bumps
    /// `layoutRevision` nor invalidates views observing the group list.
    public func playedLayout(groupID: UUID) -> PlayedLayout? {
        loadPlayedLayouts()[groupID.uuidString]
    }

    /// Records what a successful group start uploaded. Entries of groups that
    /// no longer exist are dropped on the way.
    public func recordPlayedLayout(_ layout: PlayedLayout, groupID: UUID) {
        let liveIDs = Set(groups.map(\.id.uuidString))
        var all = loadPlayedLayouts().filter { liveIDs.contains($0.key) }
        all[groupID.uuidString] = layout
        guard let data = try? JSONEncoder().encode(all) else { return }
        defaults.set(data, forKey: Self.playedLayoutsKey)
    }

    public enum GroupError: Error, Sendable, Equatable {
        case tooManyMembers
        case duplicateMember
        case notFound
        case invalidGapCount
        case invalidGap(Int)
        case duplicateName
    }

    /// `GroupError`'s user-facing text; see the `LocalizedError` extension below.
    nonisolated static func message(for error: GroupError) -> String {
        switch error {
        case .tooManyMembers:
            return String(
                format: NSLocalizedString("多板组最多只能有 %lld 块板", comment: "board group error: member limit reached; argument is the limit"),
                Int64(BoardGroup.maxMembers)
            )
        case .duplicateMember:
            return NSLocalizedString("这块板已经在多板组中", comment: "board group error: board is already a member")
        case .notFound:
            return NSLocalizedString("找不到这个多板组，可能已被删除", comment: "board group error: group no longer exists")
        case .invalidGapCount:
            return NSLocalizedString("找不到要设置间隙的位置", comment: "board group error: gap slot out of range")
        case .invalidGap(let columns):
            return String(
                format: NSLocalizedString("间隙 %lld 列超出范围，必须在 0 到 %lld 列之间", comment: "board group error: gap width out of range; arguments are the requested width and the maximum"),
                Int64(columns), Int64(BoardGroup.maxGap)
            )
        case .duplicateName:
            return NSLocalizedString("已有同名的多板组，请换一个名称", comment: "board group error: another group already has this name")
        }
    }

    /// A blank or missing `name` gets the next numbered default name. A name
    /// another group already has gets a numeric suffix. Names are cut to
    /// `RinaLinkConstants.maxGroupNameChars` characters, suffix included.
    @discardableResult
    public func create(name: String? = nil) -> BoardGroup {
        let trimmed = Self.limitedName(name ?? "")
        var uniqueName = trimmed.isEmpty ? nextDefaultName() : trimmed
        var suffix = 2
        while isNameTaken(uniqueName) {
            uniqueName = Self.suffixedName(trimmed, suffix)
            suffix += 1
        }
        let group = BoardGroup(name: uniqueName)
        groups.append(group)
        persist()
        return group
    }

    public func remove(id: UUID) {
        groups.removeAll { $0.id == id }
        persist()
    }

    public func rename(id: UUID, to name: String) throws {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        let trimmed = Self.limitedName(name)
        if isNameTaken(trimmed, excluding: id) { throw GroupError.duplicateName }
        groups[index].name = trimmed
        persist()
    }

    public func setMode(id: UUID, mode: BoardGroup.Mode) {
        guard let index = groups.firstIndex(where: { $0.id == id }) else { return }
        groups[index].mode = mode
        groups[index].layoutRevision += 1
        persist()
    }

    /// Appends a member at the end. Rejects a duplicate `physicalBoardID`
    /// (a board may appear at most once in a group) or a sixth member.
    public func addMember(groupID: UUID, member: BoardGroup.Member) throws {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { throw GroupError.notFound }
        var group = groups[index]
        guard group.members.count < BoardGroup.maxMembers else { throw GroupError.tooManyMembers }
        guard !group.members.contains(where: { $0.physicalBoardID == member.physicalBoardID }) else {
            throw GroupError.duplicateMember
        }
        group.members.append(member)
        if group.members.count > 1 { group.gapsAfter.append(BoardGroup.defaultGap) }
        group.layoutRevision += 1
        groups[index] = group
        persist()
    }

    public func removeMember(groupID: UUID, physicalBoardID: String) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        var group = groups[index]
        guard let memberIndex = group.members.firstIndex(where: { $0.physicalBoardID == physicalBoardID }) else { return }
        group.members.remove(at: memberIndex)
        if !group.gapsAfter.isEmpty {
            group.gapsAfter.remove(at: min(memberIndex, group.gapsAfter.count - 1))
        }
        group.layoutRevision += 1
        groups[index] = group
        persist()
    }

    /// Removes a physical board from every group that contains it. Used when
    /// the saved board itself is forgotten rather than from one group editor.
    public func removeMember(physicalBoardID: String) {
        var changed = false
        for groupIndex in groups.indices {
            guard let memberIndex = groups[groupIndex].members.firstIndex(where: {
                $0.physicalBoardID == physicalBoardID
            }) else { continue }
            groups[groupIndex].members.remove(at: memberIndex)
            if !groups[groupIndex].gapsAfter.isEmpty {
                groups[groupIndex].gapsAfter.remove(
                    at: min(memberIndex, groups[groupIndex].gapsAfter.count - 1)
                )
            }
            let expectedGapCount = max(0, groups[groupIndex].members.count - 1)
            if groups[groupIndex].gapsAfter.count > expectedGapCount {
                groups[groupIndex].gapsAfter.removeLast(
                    groups[groupIndex].gapsAfter.count - expectedGapCount
                )
            } else if groups[groupIndex].gapsAfter.count < expectedGapCount {
                groups[groupIndex].gapsAfter.append(contentsOf: repeatElement(
                    0, count: expectedGapCount - groups[groupIndex].gapsAfter.count
                ))
            }
            groups[groupIndex].layoutRevision += 1
            changed = true
        }
        if changed { persist() }
    }

    /// Refreshes the offline snapshot name everywhere this physical board is
    /// a member. A name-only change does not alter the layout revision.
    public func updateMemberName(physicalBoardID: String, name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        var changed = false
        for groupIndex in groups.indices {
            for memberIndex in groups[groupIndex].members.indices
            where groups[groupIndex].members[memberIndex].physicalBoardID == physicalBoardID
                && groups[groupIndex].members[memberIndex].displayName != name {
                groups[groupIndex].members[memberIndex].displayName = name
                changed = true
            }
        }
        if changed { persist() }
    }

    /// Moves the member at `from` to `to` (both valid indices into `members`).
    public func moveMember(groupID: UUID, from: Int, to: Int) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        var group = groups[index]
        guard group.members.indices.contains(from), (0..<group.members.count).contains(to) else { return }
        let member = group.members.remove(at: from)
        group.members.insert(member, at: to)
        // Gaps describe the space after each slot; keep the count consistent
        // with the new member count/order (a reorder does not by itself
        // change how many gaps exist, only what sits at slot 0..<n-1).
        let expectedGapCount = max(0, group.members.count - 1)
        if group.gapsAfter.count > expectedGapCount {
            group.gapsAfter.removeLast(group.gapsAfter.count - expectedGapCount)
        } else if group.gapsAfter.count < expectedGapCount {
            group.gapsAfter.append(contentsOf: repeatElement(0, count: expectedGapCount - group.gapsAfter.count))
        }
        group.layoutRevision += 1
        groups[index] = group
        persist()
    }

    /// Puts back an earlier value of an existing group verbatim, including
    /// its `layoutRevision` — used to undo a drag-swap whose replay failed,
    /// so the still-running playback keeps matching the stored revision.
    public func restore(_ group: BoardGroup) {
        guard let index = groups.firstIndex(where: { $0.id == group.id }) else { return }
        groups[index] = group
        persist()
    }

    /// Swaps the boards at slots `a` and `b` (drag-to-swap in the group
    /// preview). Gaps stay attached to slot positions, not to boards.
    public func swapMembers(groupID: UUID, _ a: Int, _ b: Int) {
        guard a != b, let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        var group = groups[index]
        guard group.members.indices.contains(a), group.members.indices.contains(b) else { return }
        group.members.swapAt(a, b)
        group.layoutRevision += 1
        groups[index] = group
        persist()
    }

    /// The single re-key step (`BoardStore.onIdentityRekey`): every member
    /// saved with the pre-UUID id `old` now holds the board's `uuid`. In a
    /// group that already holds `uuid`, the old member is removed instead (with
    /// its gap, bumping the layout revision), so no group ever holds one board
    /// twice. Persists once; a plain re-key keeps the layout revision.
    public func rekeyMembers(from old: String, to uuid: String) {
        var changed = false
        for groupIndex in groups.indices {
            guard let memberIndex = groups[groupIndex].members.firstIndex(where: {
                $0.physicalBoardID == old
            }) else { continue }
            changed = true
            if groups[groupIndex].members.contains(where: { $0.physicalBoardID == uuid }) {
                groups[groupIndex].members.remove(at: memberIndex)
                if !groups[groupIndex].gapsAfter.isEmpty {
                    groups[groupIndex].gapsAfter.remove(
                        at: min(memberIndex, groups[groupIndex].gapsAfter.count - 1)
                    )
                }
                groups[groupIndex].layoutRevision += 1
            } else {
                groups[groupIndex].members[memberIndex].physicalBoardID = uuid
            }
        }
        if changed { persist() }
    }

    /// Sets the gap (virtual columns, `0...8`) after member `slot`.
    public func setGap(groupID: UUID, afterSlot slot: Int, columns: Int) throws {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { throw GroupError.notFound }
        var group = groups[index]
        guard group.gapsAfter.indices.contains(slot) else { throw GroupError.invalidGapCount }
        guard (0...BoardGroup.maxGap).contains(columns) else { throw GroupError.invalidGap(columns) }
        group.gapsAfter[slot] = columns
        group.layoutRevision += 1
        groups[index] = group
        persist()
    }
}

extension BoardGroupStore.GroupError: LocalizedError {
    public var errorDescription: String? { BoardGroupStore.message(for: self) }
}
