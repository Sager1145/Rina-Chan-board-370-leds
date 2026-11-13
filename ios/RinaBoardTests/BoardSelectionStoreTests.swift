import Foundation
import XCTest
import RinaCore
@testable import RinaBoard

/// `BoardSelectionStore` replaces the old `controlTarget.groupID` string:
/// the first launch carries the old target over, a relaunch restores the
/// same target, and the old key stays usable by the previous version.
@MainActor
final class BoardSelectionStoreTests: XCTestCase {
    private static let legacyKey = "controlTarget.groupID"
    private static let groupsKey = "com.rinachan.board.groups"

    /// One install: its preferences, its saved groups and its sessions.
    /// `launch()` builds the store the way a fresh app launch does.
    @MainActor
    private final class Install {
        let defaults: UserDefaults
        let groups: BoardGroupStore
        let boards: BoardStore
        let sessions = BoardSessionStore()

        init(defaults: UserDefaults) {
            self.defaults = defaults
            groups = BoardGroupStore(defaults: defaults)
            boards = BoardStore(defaults: defaults)
        }

        func launch(lastBoardID: String? = nil) -> BoardSelectionStore {
            BoardSelectionStore(
                groups: groups, sessions: sessions, boards: boards, defaults: defaults, lastBoardID: lastBoardID
            )
        }

        /// The same preferences read by a new process.
        func relaunched() -> Install { Install(defaults: defaults) }

        func group(_ ids: [String], mode: BoardGroup.Mode) throws -> BoardGroup {
            let group = groups.create(name: "测试组")
            groups.setMode(id: group.id, mode: mode)
            for id in ids {
                try groups.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id))
            }
            return groups.groups.first { $0.id == group.id }!
        }

        /// Picks a saved board that does not answer, the way "控制对象" does
        /// before it dials: the board's session becomes the active one.
        @discardableResult
        func pickSavedBoard(_ knownID: String, identity: String?) -> BoardSession {
            boards.upsert(KnownBoard(id: knownID, name: knownID, physicalBoardID: identity))
            let session = sessions.session(for: knownID, name: knownID)
            sessions.select(session)
            return session
        }

        @discardableResult
        func connect(_ id: String) async -> BoardSession {
            let transport = GroupControlFakeTransport()
            transport.wifiBoardId = id
            let session = sessions.session(for: "ble:\(UUID().uuidString)", name: id)
            _ = await session.connection.connect(using: transport)
            return session
        }

        var storedSelection: BoardSelection? {
            defaults.data(forKey: BoardSelectionStore.selectionKey)
                .flatMap { try? JSONDecoder().decode(BoardSelection.self, from: $0) }
        }

        var legacyTarget: String? { defaults.string(forKey: BoardSelectionStoreTests.legacyKey) }

        /// The group the previous app version targets with these
        /// preferences: it parses its own key and checks the group exists.
        var previousVersionTargetGroup: UUID? {
            guard let id = UUID(uuidString: legacyTarget ?? ""),
                  BoardGroupStore(defaults: defaults).groups.contains(where: { $0.id == id }) else { return nil }
            return id
        }
    }

    private func install() -> Install { Install(defaults: makeIsolatedDefaults()) }

    private func boards(_ ids: String...) -> [SelectionUnit] { ids.map(SelectionUnit.board) }

    // MARK: First launch after the update

    func testOldStitchedTargetBecomesOneStitchUnit() throws {
        let app = install()
        let group = try app.group(["AAAA", "BBBB"], mode: .stitched)
        app.defaults.set(group.id.uuidString, forKey: Self.legacyKey)

        let store = app.launch(lastBoardID: "AAAA")

        XCTAssertEqual(store.target, .group(group.id))
        XCTAssertEqual(store.selection.units, [.stitch(group.id)])
        XCTAssertEqual(app.storedSelection?.units, [.stitch(group.id)])
    }

    func testOldMirrorTargetBecomesItsBoardsAndStaysThatGroup() throws {
        let app = install()
        let group = try app.group(["BBBB", "CCCC", "AAAA"], mode: .mirror)
        app.defaults.set(group.id.uuidString, forKey: Self.legacyKey)

        let store = app.launch(lastBoardID: "AAAA")

        XCTAssertEqual(store.target, .group(group.id))
        XCTAssertEqual(app.storedSelection?.units, boards("BBBB", "CCCC", "AAAA"))
    }

    func testNoOldTargetSelectsTheLastBoard() {
        let app = install()

        let store = app.launch(lastBoardID: "CCCC")

        XCTAssertEqual(store.target, .single)
        XCTAssertEqual(app.storedSelection?.units, boards("CCCC"))
    }

    func testOldTargetNamingADeletedGroupSelectsTheLastBoard() throws {
        let app = install()
        _ = try app.group(["AAAA", "BBBB"], mode: .stitched)
        app.defaults.set(UUID().uuidString, forKey: Self.legacyKey)

        let store = app.launch(lastBoardID: "CCCC")

        XCTAssertEqual(store.target, .single)
        XCTAssertEqual(app.storedSelection?.units, boards("CCCC"))
    }

    func testFreshInstallSelectsNothing() {
        let app = install()

        let store = app.launch()

        XCTAssertEqual(store.target, .single)
        XCTAssertEqual(app.storedSelection?.units, [])
    }

    func testMigrationLeavesTheSavedGroupsUntouched() throws {
        let app = install()
        let group = try app.group(["AAAA", "BBBB"], mode: .stitched)
        app.defaults.set(group.id.uuidString, forKey: Self.legacyKey)
        let before = try XCTUnwrap(app.defaults.data(forKey: Self.groupsKey))

        _ = app.launch(lastBoardID: "AAAA")

        XCTAssertEqual(app.defaults.data(forKey: Self.groupsKey), before)
    }

    // MARK: Relaunch

    func testRelaunchRestoresAStitchedGroupTarget() throws {
        let app = install()
        let group = try app.group(["AAAA", "BBBB"], mode: .stitched)
        app.launch().target = .group(group.id)

        XCTAssertEqual(app.relaunched().launch().target, .group(group.id))
    }

    func testRelaunchRestoresAMirrorGroupTarget() throws {
        let app = install()
        _ = try app.group(["AAAA", "BBBB"], mode: .stitched)
        let mirror = try app.group(["AAAA", "BBBB"], mode: .mirror)
        app.launch().target = .group(mirror.id)

        XCTAssertEqual(app.relaunched().launch().target, .group(mirror.id))
    }

    /// Two mirror groups may hold the same boards in the same order; the
    /// units cannot tell them apart.
    func testRelaunchRestoresTheChosenOneOfTwoMirrorGroupsWithTheSameBoards() throws {
        let app = install()
        let first = try app.group(["AAAA", "BBBB"], mode: .mirror)
        let second = try app.group(["AAAA", "BBBB"], mode: .mirror)
        let store = app.launch()

        store.target = .group(first.id)
        store.target = .group(second.id)
        XCTAssertEqual(app.relaunched().launch().target, .group(second.id))

        app.relaunched().launch().target = .group(first.id)
        XCTAssertEqual(app.relaunched().launch().target, .group(first.id))
    }

    /// A group being built, or cut down, has fewer than two boards and is
    /// still the target after a relaunch.
    func testRelaunchRestoresAGroupWithFewerThanTwoBoards() throws {
        let app = install()
        let empty = try app.group([], mode: .mirror)
        let one = try app.group(["AAAA"], mode: .mirror)
        let cutDown = try app.group(["AAAA", "BBBB"], mode: .stitched)
        app.groups.removeMember(groupID: cutDown.id, physicalBoardID: "BBBB")

        for group in [empty, one, cutDown] {
            app.relaunched().launch().target = .group(group.id)

            let restored = app.relaunched().launch()
            XCTAssertEqual(restored.target, .group(group.id))
            XCTAssertEqual(restored.resolvedTarget, .group(group.id))
        }
    }

    func testRelaunchRestoresTheSingleBoardAfterAGroup() throws {
        let app = install()
        let group = try app.group(["AAAA", "BBBB"], mode: .stitched)
        let store = app.launch()
        store.target = .group(group.id)
        store.target = .single

        XCTAssertEqual(app.relaunched().launch().target, .single)
    }

    /// The migration runs once: a later launch reads the new key, even
    /// though the old key and the last board now say something else.
    func testRelaunchDoesNotMigrateAgain() throws {
        let app = install()
        let group = try app.group(["AAAA", "BBBB"], mode: .mirror)
        app.defaults.set(group.id.uuidString, forKey: Self.legacyKey)
        _ = app.launch(lastBoardID: "AAAA")

        let again = app.relaunched().launch(lastBoardID: "ZZZZ")

        XCTAssertEqual(again.target, .group(group.id))
        XCTAssertEqual(app.storedSelection?.units, boards("AAAA", "BBBB"))
    }

    // MARK: Single board

    func testSingleTargetRecordsTheActiveBoardOnceItAnswers() async {
        let app = install()
        let store = app.launch(lastBoardID: "AAAA")

        await app.connect("BBBB")

        await waitUntilTrue { store.selection.units == [.board("BBBB")] }
        XCTAssertEqual(app.storedSelection?.units, boards("BBBB"))
        XCTAssertEqual(store.target, .single)
    }

    func testSingleTargetFollowsTheActiveBoard() async {
        let app = install()
        let store = app.launch()
        await app.connect("AAAA")
        let other = await app.connect("BBBB")
        await waitUntilTrue { store.selection.units == [.board("AAAA")] }

        app.sessions.select(other)

        await waitUntilTrue { store.selection.units == [.board("BBBB")] }
        XCTAssertEqual(store.target, .single)
    }

    /// A relaunch has no board identity until the board answers; the board
    /// recorded before must survive that gap.
    func testRelaunchKeepsTheRecordedBoardUntilABoardAnswers() async {
        let app = install()
        let store = app.launch()
        await app.connect("AAAA")
        await waitUntilTrue { store.selection.units == [.board("AAAA")] }

        let next = app.relaunched()
        let restored = next.launch()
        // Settle window: the store's own observation pass must not clear it.
        try? await Task.sleep(for: .milliseconds(50))

        XCTAssertEqual(restored.selection.units, boards("AAAA"))
        XCTAssertEqual(next.storedSelection?.units, boards("AAAA"))
    }

    /// "控制对象" → a saved board that is offline: the choice is that board,
    /// not the one that was active while the group was targeted.
    func testPickingASavedBoardThatNeverAnswersRecordsThatBoard() async throws {
        let app = install()
        let group = try app.group(["AAAA", "CCCC"], mode: .mirror)
        let store = app.launch()
        await app.connect("AAAA")
        store.target = .group(group.id)

        store.target = .single
        XCTAssertEqual(store.selection.units, boards("AAAA"))
        app.pickSavedBoard("known-B", identity: "BBBB")

        await waitUntilTrue { store.selection.units == [.board("BBBB")] }
        XCTAssertEqual(app.storedSelection?.units, boards("BBBB"))
    }

    /// A picked board with no identity on record is not the board that was
    /// active before it.
    func testPickingABoardWithNoKnownIdentityDropsThePreviousBoard() async {
        let app = install()
        let store = app.launch()
        let first = await app.connect("AAAA")
        await waitUntilTrue { store.selection.units == [.board("AAAA")] }

        app.pickSavedBoard("known-B", identity: nil)
        await waitUntilTrue { store.selection.units == [] }
        XCTAssertEqual(app.storedSelection?.units, [])

        app.sessions.select(first)
        await waitUntilTrue { store.selection.units == [.board("AAAA")] }
    }

    /// Leaving a group before the current board has answered: its saved
    /// record says which board it is.
    func testLeavingAGroupBeforeTheSavedBoardAnswersSelectsThatBoard() throws {
        let app = install()
        let group = try app.group(["CCCC", "DDDD"], mode: .mirror)
        let store = app.launch()
        app.pickSavedBoard("known-A", identity: "AAAA")
        store.target = .group(group.id)

        store.target = .single

        XCTAssertEqual(store.selection.units, boards("AAAA"))
    }

    func testLeavingAGroupWithNoKnownBoardSelectsNothing() throws {
        let app = install()
        let group = try app.group(["AAAA"], mode: .mirror)
        let store = app.launch()
        store.target = .group(group.id)
        XCTAssertEqual(store.selection.units, boards("AAAA"))

        store.target = .single

        XCTAssertEqual(store.selection.units, [])
    }

    // MARK: Group edits

    func testSelectionFollowsEditsToTheTargetedGroup() async throws {
        let app = install()
        let group = try app.group(["AAAA", "BBBB"], mode: .stitched)
        let store = app.launch()
        store.target = .group(group.id)
        XCTAssertEqual(store.selection.units, [.stitch(group.id)])

        app.groups.setMode(id: group.id, mode: .mirror)
        await waitUntilTrue { store.selection.units == [.board("AAAA"), .board("BBBB")] }

        try app.groups.addMember(groupID: group.id, member: .init(physicalBoardID: "CCCC", displayName: "CCCC"))
        await waitUntilTrue { store.selection.units == [.board("AAAA"), .board("BBBB"), .board("CCCC")] }

        XCTAssertEqual(store.target, .group(group.id))
        XCTAssertEqual(app.relaunched().launch().target, .group(group.id))
    }

    /// One board cannot play as a stitch, so the unit is the board; the
    /// target stays the group for as long as the app runs.
    func testStitchedGroupTooSmallToPlayIsStoredAsItsBoard() async throws {
        let app = install()
        let group = try app.group(["AAAA", "BBBB"], mode: .stitched)
        let store = app.launch()
        store.target = .group(group.id)

        app.groups.removeMember(groupID: group.id, physicalBoardID: "BBBB")

        await waitUntilTrue { store.selection.units == [.board("AAAA")] }
        XCTAssertEqual(store.target, .group(group.id))
        XCTAssertEqual(store.resolvedTarget, .group(group.id))
    }

    // MARK: Deleted group

    func testResolvedTargetReadsADeletedGroupAsSingle() throws {
        let app = install()
        let group = try app.group(["AAAA", "BBBB"], mode: .stitched)
        let store = app.launch()
        store.target = .group(group.id)
        XCTAssertEqual(store.resolvedTarget, .group(group.id))

        app.groups.remove(id: group.id)

        XCTAssertEqual(store.target, .group(group.id))
        XCTAssertEqual(store.resolvedTarget, .single)
    }

    func testValidateResetsATargetWhoseGroupWasDeleted() throws {
        let app = install()
        let group = try app.group(["AAAA", "BBBB"], mode: .stitched)
        let store = app.launch()
        store.target = .group(group.id)
        app.groups.remove(id: group.id)

        store.validate()

        XCTAssertEqual(store.target, .single)
        XCTAssertEqual(app.legacyTarget, "")
        XCTAssertEqual(app.relaunched().launch().target, .single)
    }

    func testValidateLeavesAnExistingGroupAndASingleBoardAlone() throws {
        let app = install()
        let group = try app.group(["AAAA", "BBBB"], mode: .stitched)
        let store = app.launch()

        store.validate()
        XCTAssertEqual(store.target, .single)

        store.target = .group(group.id)
        store.validate()
        XCTAssertEqual(store.target, .group(group.id))
    }

    // MARK: Downgrade

    func testOldKeyIsWrittenOnlyForAStitch() throws {
        let app = install()
        let stitched = try app.group(["AAAA", "BBBB"], mode: .stitched)
        let mirror = try app.group(["AAAA", "BBBB"], mode: .mirror)
        let store = app.launch()

        store.target = .group(stitched.id)
        XCTAssertEqual(app.legacyTarget, stitched.id.uuidString)

        store.target = .group(mirror.id)
        XCTAssertEqual(app.legacyTarget, "")

        store.target = .group(stitched.id)
        store.target = .single
        XCTAssertEqual(app.legacyTarget, "")
    }

    /// Update, migrate, then put the previous version back: it still finds
    /// its groups and lands on the stitched group that was targeted.
    func testPreviousVersionKeepsItsStitchedTargetAfterADowngrade() throws {
        let app = install()
        let group = try app.group(["AAAA", "BBBB"], mode: .stitched)
        app.defaults.set(group.id.uuidString, forKey: Self.legacyKey)
        let groupsBefore = try XCTUnwrap(app.defaults.data(forKey: Self.groupsKey))

        _ = app.launch(lastBoardID: "AAAA")

        XCTAssertEqual(app.previousVersionTargetGroup, group.id)
        XCTAssertEqual(app.defaults.data(forKey: Self.groupsKey), groupsBefore)
        XCTAssertEqual(BoardGroupStore(defaults: app.defaults).groups, [group])
    }

    /// A target chosen in the new version is what the previous version
    /// opens on: the stitched group, or a single board for anything else.
    func testPreviousVersionFollowsTargetsChosenInTheNewVersion() throws {
        let app = install()
        let stitched = try app.group(["AAAA", "BBBB"], mode: .stitched)
        let mirror = try app.group(["AAAA", "BBBB"], mode: .mirror)
        let store = app.launch()

        store.target = .group(stitched.id)
        XCTAssertEqual(app.previousVersionTargetGroup, stitched.id)

        store.target = .group(mirror.id)
        XCTAssertNil(app.previousVersionTargetGroup)

        store.target = .single
        XCTAssertNil(app.previousVersionTargetGroup)
    }

    /// The previous version ran after a downgrade and changed the target.
    /// Updating again follows that choice, not the selection stored before.
    func testUpdatingAgainFollowsTheTargetThePreviousVersionChose() throws {
        let app = install()
        let stitched = try app.group(["AAAA", "BBBB"], mode: .stitched)
        let mirror = try app.group(["CCCC", "DDDD"], mode: .mirror)
        app.launch().target = .group(stitched.id)

        app.defaults.set(mirror.id.uuidString, forKey: Self.legacyKey)
        XCTAssertEqual(app.relaunched().launch().target, .group(mirror.id))

        app.defaults.set(stitched.id.uuidString, forKey: Self.legacyKey)
        XCTAssertEqual(app.relaunched().launch().target, .group(stitched.id))

        app.defaults.set("", forKey: Self.legacyKey)
        let single = app.relaunched().launch(lastBoardID: "AAAA")
        XCTAssertEqual(single.target, .single)
        XCTAssertEqual(app.storedSelection?.units, boards("AAAA"))
    }
}
