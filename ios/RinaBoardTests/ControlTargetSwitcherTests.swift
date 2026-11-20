import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// The menu-bar "面板" menu and the pages' "控制对象" menu share one switcher:
/// the entries are the saved boards then the groups, ⌘1 to ⌘5 go to the first
/// five, and choosing only changes what the pages look at: no board is sent
/// anything.
@MainActor
final class ControlTargetSwitcherTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    private func makeRig() async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB"] {
            await rig.boards.connect(id)
            try await rig.boards.connection(id).sendManualFrame(ledFrame(3), reason: "test")
        }
        rig.look(at: "AAAA")
        return rig
    }

    private func row(_ id: String) -> ControlTargetBoardRow {
        ControlTargetBoardRow(id: id, records: [KnownBoard(id: id, name: "board \(id)")], sessionID: nil)
    }

    func testEntriesListBoardsBeforeGroupsAndNumberTheFirstFive() {
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let groups = [store.create(name: "G1"), store.create(name: "G2")]
        let entries = ControlTargetSwitcher.entries(
            rows: ["a", "b", "c", "d"].map(row), groups: groups, checked: .group(groups[0].id))
        XCTAssertEqual(entries.map(\.title), ["board a", "board b", "board c", "board d", "G1", "G2"])
        XCTAssertEqual(entries.map(\.shortcutNumber), [1, 2, 3, 4, 5, nil], "boards first, at most five")
        XCTAssertEqual(entries.map(\.isChecked), [false, false, false, false, true, false])
    }

    /// F1: a board of the group the target names carries the group in its line.
    func testABoardOfTheTargetedGroupNamesTheGroupAndItsPlace() {
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let group = store.create(name: "G1")
        store.setMode(id: group.id, mode: .stitched)
        for id in ["P1", "P2"] { try? store.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id)) }
        let targeted = store.groups[0]
        let rows = [ControlTargetBoardRow(id: "a", records: [KnownBoard(id: "a", name: "A", physicalBoardID: "P2")], sessionID: nil),
                    ControlTargetBoardRow(id: "b", records: [KnownBoard(id: "b", name: "B", physicalBoardID: "Q9")], sessionID: nil)]
        let entries = ControlTargetSwitcher.entries(rows: rows, groups: [targeted], checked: .group(group.id),
                                                    labelGroups: [targeted])
        XCTAssertEqual(entries.map(\.title), ["A · G1 2/2", "B", "G1"])
    }

    /// J13: a group's line carries how it runs; a board's line carries nothing.
    func testGroupEntriesCarryTheirRunModeAsDetail() {
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let stitched = store.create(name: "S")
        store.setMode(id: stitched.id, mode: .stitched)
        let mirror = store.create(name: "M")
        store.setMode(id: mirror.id, mode: .mirror)
        let entries = ControlTargetSwitcher.entries(rows: [row("a")], groups: store.groups, checked: .board("a"))
        XCTAssertNil(entries[0].detail)
        XCTAssertEqual(entries[1].detail, GroupRunMode.decide(savedAsStitch: true, stitchEngaged: false, page: nil).labelText)
        XCTAssertEqual(entries[2].detail, GroupRunMode.decide(savedAsStitch: false, stitchEngaged: false, page: nil).labelText)
        XCTAssertNotEqual(entries[1].detail, entries[2].detail)
        _ = mirror
    }

    /// A connected board that was never saved is a line of the menu and is
    /// the checked one while the target is a single board.
    func testAConnectedBoardThatIsNotSavedIsAnEntryAndChecked() async throws {
        let rig = try await makeRig()
        XCTAssertEqual(rig.targetSwitcher.checkedChoice, .currentSingle)
        let entry = try XCTUnwrap(rig.targetSwitcher.entries.first { $0.choice == .currentSingle })
        XCTAssertTrue(entry.isChecked)
        let group = rig.boards.groups.create(name: "pair")
        rig.targetSwitcher.select(.group(group.id))
        XCTAssertEqual(rig.targetSwitcher.entries.filter(\.isChecked).map(\.choice), [.group(group.id)])
    }

    func testChoosingABoardOrGroupSelectsItAndSendsNothing() async throws {
        let rig = try await makeRig()
        let group = rig.boards.groups.create(name: "pair")
        try rig.boards.groups.addMember(groupID: group.id,
                                        member: BoardGroup.Member(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        try rig.boards.groups.addMember(groupID: group.id,
                                        member: BoardGroup.Member(physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"))
        let before = ["AAAA", "BBBB"].map(rig.writes)
        let leases = rig.leases(["AAAA", "BBBB"])

        rig.targetSwitcher.select(.group(group.id))
        XCTAssertEqual(rig.boards.selection.target, .group(group.id))
        XCTAssertEqual(rig.targetSwitcher.checkedChoice, .group(group.id))
        XCTAssertTrue(rig.targetSwitcher.entries.contains { $0.choice == .group(group.id) && $0.isChecked })

        rig.targetSwitcher.select(.currentSingle)
        XCTAssertEqual(rig.boards.selection.target, .single)
        await rig.settle()

        XCTAssertEqual(["AAAA", "BBBB"].map(rig.writes), before, "choosing a target sends no board anything")
        XCTAssertEqual(rig.leases(["AAAA", "BBBB"]), leases)
    }

    /// The first board switch builds the switcher's connection model; a
    /// saved-board dial never reads browse results, so it starts no browse.
    func testTheFirstBoardSwitchStartsNoBonjourBrowse() async throws {
        let rig = try await makeRig()
        rig.knownBoards.upsert(KnownBoard(id: "saved-BBBB", name: "board BBBB", physicalBoardID: FakeBoardIdentity.uuid("BBBB")))
        XCTAssertNil(rig.targetSwitcher.connecting)

        rig.targetSwitcher.select(.board("saved-BBBB"))

        let model = try XCTUnwrap(rig.targetSwitcher.connecting, "the switch builds its model")
        XCTAssertFalse(model.bonjour.isBrowsing)
        await rig.settle()
        XCTAssertFalse(model.bonjour.isBrowsing)
    }

    func testChoosingAnUnknownBoardChangesNothing() async throws {
        let rig = try await makeRig()
        let group = rig.boards.groups.create(name: "pair")
        rig.targetSwitcher.select(.group(group.id))
        rig.targetSwitcher.select(.board("not-saved"))
        XCTAssertEqual(rig.boards.selection.target, .group(group.id))
        XCTAssertFalse(rig.targetSwitcher.isSwitching)
    }

    /// The menu-bar line action selects its entry, including when the entry is
    /// already checked or was drawn stale.
    func testMenuLineActivationSelectsEntryEvenWhenCheckedOrStale() async throws {
        let rig = try await makeRig()
        let group = rig.boards.groups.create(name: "pair")
        let switcher = rig.targetSwitcher
        let staleGroupEntry = try XCTUnwrap(switcher.entries.first { $0.choice == .group(group.id) })
        XCTAssertFalse(staleGroupEntry.isChecked)
        BoardMenuCommands.activate(staleGroupEntry, switcher: switcher)
        XCTAssertEqual(switcher.entries.filter(\.isChecked).map(\.choice), [.group(group.id)])
        let single = try XCTUnwrap(switcher.entries.first { $0.choice == .currentSingle })
        BoardMenuCommands.activate(single, switcher: switcher)
        XCTAssertEqual(switcher.entries.filter(\.isChecked).map(\.choice), [.currentSingle])
        // The group line, drawn before the switch, is now stale and unchecked.
        BoardMenuCommands.activate(staleGroupEntry, switcher: switcher)
        XCTAssertEqual(switcher.entries.filter(\.isChecked).map(\.choice), [.group(group.id)])
        // Activating the already-checked entry keeps it selected.
        BoardMenuCommands.activate(staleGroupEntry, switcher: switcher)
        XCTAssertEqual(switcher.entries.filter(\.isChecked).map(\.choice), [.group(group.id)])
    }
}
