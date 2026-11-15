import Foundation
import XCTest
@testable import RinaBoard

@MainActor
final class BoardGroupStoreMaintenanceTests: XCTestCase {
    private func freshStore() -> (BoardGroupStore, UserDefaults, String) {
        let suiteName = "BoardGroupStoreMaintenanceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        return (BoardGroupStore(defaults: defaults), defaults, suiteName)
    }

    func testRemoveMemberFromEveryGroupKeepsGapInvariant() throws {
        let (store, defaults, suiteName) = freshStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let first = store.create(name: "第一组")
        let second = store.create(name: "第二组")
        for groupID in [first.id, second.id] {
            try store.addMember(groupID: groupID, member: .init(physicalBoardID: "A", displayName: "A"))
            try store.addMember(groupID: groupID, member: .init(physicalBoardID: "B", displayName: "B"))
            try store.addMember(groupID: groupID, member: .init(physicalBoardID: "C", displayName: "C"))
        }
        try store.setGap(groupID: first.id, afterSlot: 0, columns: 2)
        try store.setGap(groupID: first.id, afterSlot: 1, columns: 4)

        store.removeMember(physicalBoardID: "B")

        for group in store.groups {
            XCTAssertEqual(group.members.map(\.physicalBoardID), ["A", "C"])
            XCTAssertEqual(group.gapsAfter.count, group.members.count - 1)
        }
        XCTAssertEqual(store.groups.first { $0.id == first.id }?.gapsAfter, [2])
    }

    func testCreateMakesDuplicateNamesUnique() {
        let (store, defaults, suiteName) = freshStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertEqual(store.create(name: "多板组").name, "多板组")
        XCTAssertEqual(store.create(name: "多板组").name, "多板组 2")
        XCTAssertEqual(store.create(name: "多板组").name, "多板组 3")
    }

    func testGroupNamesAreCutToSixteenCharactersSuffixIncluded() throws {
        let (store, defaults, suiteName) = freshStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let long = "Stage-Left-Board-Group"

        let first = store.create(name: long)
        XCTAssertEqual(first.name, "Stage-Left-Board")
        // The duplicate's base is cut before " 2" so the name stays at 16.
        XCTAssertEqual(store.create(name: long).name, "Stage-Left-Boa 2")
        XCTAssertEqual(store.create(name: String(repeating: "客", count: 20)).name, String(repeating: "客", count: 16))

        let other = store.create(name: "卧室")
        try store.rename(id: other.id, to: "  " + String(repeating: "x", count: 20))
        XCTAssertEqual(store.groups.first { $0.id == other.id }?.name, String(repeating: "x", count: 16))
        // The unique-name rule still applies after the cut.
        XCTAssertThrowsError(try store.rename(id: other.id, to: long))
    }

    func testMemberNamesAreClampedAndLegacyDefaultShortened() throws {
        let (store, defaults, suiteName) = freshStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let group = store.create(name: "组")
        try store.addMember(groupID: group.id,
                            member: .init(physicalBoardID: "80B54EF74801", displayName: "RinaBoard-80B54EF74801"))
        XCTAssertEqual(store.groups.first?.members.first?.displayName, "Rina-4801")
        store.updateMemberName(physicalBoardID: "80B54EF74801", name: "Stage-Left-Board-2")
        XCTAssertEqual(store.groups.first?.members.first?.displayName, "Stage-Left-Board")
    }

    func testCreateWithoutNameUsesLowestFreeNumberedDefault() {
        let (store, defaults, suiteName) = freshStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let first = store.create()
        XCTAssertEqual(first.name, BoardGroupStore.defaultName(1))
        XCTAssertEqual(store.create(name: "  ").name, BoardGroupStore.defaultName(2))
        store.remove(id: first.id)
        XCTAssertEqual(store.create().name, BoardGroupStore.defaultName(1))
    }

    func testNameMatchingIgnoresCaseAndWhitespace() {
        let (store, defaults, suiteName) = freshStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let group = store.create(name: "Living Room")

        XCTAssertTrue(store.isNameTaken(" living  room "))
        XCTAssertFalse(store.isNameTaken(" living  room ", excluding: group.id))
        XCTAssertEqual(store.create(name: "LIVING ROOM").name, "LIVING ROOM 2")
    }

    func testRenameToTakenNameThrowsAndKeepsName() throws {
        let (store, defaults, suiteName) = freshStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        _ = store.create(name: "客厅")
        let other = store.create(name: "卧室")

        XCTAssertThrowsError(try store.rename(id: other.id, to: " 客 厅 ")) {
            XCTAssertEqual($0 as? BoardGroupStore.GroupError, .duplicateName)
        }
        XCTAssertEqual(store.groups.last?.name, "卧室")
        try store.rename(id: other.id, to: "卧室".uppercased())
        try store.rename(id: other.id, to: "  书房 ")
        XCTAssertEqual(store.groups.last?.name, "书房")
    }

    func testLoadRenamesExistingDuplicatesWithNumericSuffix() throws {
        let suiteName = "BoardGroupStoreMaintenanceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let names = ["客厅", "客厅 ", "KITCHEN", "kitchen", "客厅 2"]
        defaults.set(try JSONEncoder().encode(names.map { BoardGroup(name: $0) }),
                     forKey: "com.rinachan.board.groups")

        let expected = ["客厅", "客厅 3", "KITCHEN", "kitchen 2", "客厅 2"]
        XCTAssertEqual(BoardGroupStore(defaults: defaults).groups.map(\.name), expected)
        // Saved, so a second load sees the same names.
        XCTAssertEqual(BoardGroupStore(defaults: defaults).groups.map(\.name), expected)
    }

    func testUpdateMemberNameUpdatesEveryMatchingMember() throws {
        let (store, defaults, suiteName) = freshStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let first = store.create(name: "第一组")
        let second = store.create(name: "第二组")
        try store.addMember(groupID: first.id, member: .init(physicalBoardID: "A", displayName: "旧名称"))
        try store.addMember(groupID: second.id, member: .init(physicalBoardID: "A", displayName: "另一个旧名称"))
        try store.addMember(groupID: second.id, member: .init(physicalBoardID: "B", displayName: "B"))

        store.updateMemberName(physicalBoardID: "A", name: "新名称")

        XCTAssertEqual(store.groups.flatMap(\.members).filter { $0.physicalBoardID == "A" }.map(\.displayName),
                       ["新名称", "新名称"])
        XCTAssertEqual(store.groups.flatMap(\.members).first { $0.physicalBoardID == "B" }?.displayName, "B")
    }

    func testRememberKnownBoardIDCanRefreshMemberName() throws {
        let (store, defaults, suiteName) = freshStore()
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let group = store.create(name: "组")
        try store.addMember(groupID: group.id, member: .init(physicalBoardID: "A", displayName: "旧名称"))

        store.rememberKnownBoardID("known-A", forPhysicalBoardID: "A", name: "新名称")

        XCTAssertEqual(store.groups[0].members[0].knownBoardIDs, ["known-A"])
        XCTAssertEqual(store.groups[0].members[0].displayName, "新名称")
    }
}
