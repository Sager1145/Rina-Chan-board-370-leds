#if targetEnvironment(simulator)
import XCTest
import RinaCore
@testable import RinaBoard

@MainActor
final class SimulatorBoardGroupFixtureTests: XCTestCase {
    func testCreatesDifferentSizesAndModesWithEmulatorIdentities() throws {
        let suite = "SimulatorBoardGroupFixtureTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BoardGroupStore(defaults: defaults)
        SimulatorBoardGroupFixtures.seed(in: store)
        XCTAssertEqual(store.groups.map(\.members.count), [2, 3, 5, 3, 2])
        XCTAssertEqual(store.groups.map(\.mode), [.stitched, .stitched, .stitched, .mirror, .stitched])
        // Boards 1-3 and boards 4-5 share nothing: the two sets play at once.
        let three = try XCTUnwrap(store.groups.first { $0.name == "Test · 3 boards" })
        let two = try XCTUnwrap(store.groups.first { $0.name == "Test · 2 boards (4–5)" })
        XCTAssertTrue(Set(three.members.map(\.physicalBoardID)).isDisjoint(with: two.members.map(\.physicalBoardID)))
        for group in store.groups {
            XCTAssertEqual(Set(group.members.map(\.physicalBoardID)).count, group.members.count)
            XCTAssertTrue(group.members.allSatisfy { BoardUUID.canonical($0.physicalBoardID) == $0.physicalBoardID })
        }
    }

    func testReseedingPreservesExistingGroupsAndReorderedFixtures() throws {
        let suite = "SimulatorBoardGroupFixtureTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BoardGroupStore(defaults: defaults)
        let existing = store.create(name: "Existing user group")
        SimulatorBoardGroupFixtures.seed(in: store)
        let group = try XCTUnwrap(store.groups.first { $0.name == "Test · 3 boards" })
        store.moveMember(groupID: group.id, from: 0, to: 2)
        let expected = store.groups
        SimulatorBoardGroupFixtures.seed(in: store)
        XCTAssertEqual(store.groups, expected)
        XCTAssertEqual(store.groups.first?.id, existing.id)
    }
}
#endif
