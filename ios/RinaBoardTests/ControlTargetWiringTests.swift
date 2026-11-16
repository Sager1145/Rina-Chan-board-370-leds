import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// `ControlTargetWiring` is the only path from `BoardSelectionStore.target`
/// to the auto-connector, the synced cycle and the board the pages show.
/// These mount the same modifier the app mounts, so a target that stops
/// reaching them fails here.
@MainActor
final class ControlTargetWiringTests: XCTestCase {
    /// The services of one app launch: board A connected, board B saved but
    /// offline, a mirror group of both, and board X connected outside it.
    @MainActor
    private final class Fixture {
        let sessions = BoardSessionStore()
        let groups: BoardGroupStore
        let boards: BoardStore
        let selection: BoardSelectionStore
        let connector: GroupAutoConnector
        let cycle: SyncedAutoCycle
        let editor = ControlViewModel()
        let group: BoardGroup
        let member: BoardSession
        let outsider: BoardSession
        let memberWire = GroupControlFakeTransport()
        /// The saved boards the auto-connector dialed.
        var dialed: [String] { dials.ids }
        private let dials = Dials()
        private var window: UIWindow?

        /// - Parameters:
        ///   - restoringGroupTarget: whether the previous launch left the
        ///     group targeted.
        ///   - showingOutsider: whether the pages show X rather than A.
        init(defaults: UserDefaults, restoringGroupTarget: Bool, showingOutsider: Bool) async throws {
            groups = BoardGroupStore(defaults: defaults)
            boards = BoardStore(defaults: defaults)
            boards.upsert(KnownBoard(id: "known-B", name: "B", physicalBoardID: FakeBoardIdentity.uuid("BBBB")))
            let created = groups.create(name: "测试组")
            try groups.addMember(groupID: created.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
            try groups.addMember(groupID: created.id, member: .init(
                physicalBoardID: FakeBoardIdentity.uuid("BBBB"), displayName: "B"
            ))
            group = created
            if restoringGroupTarget {
                BoardSelectionStore(
                    groups: groups, sessions: BoardSessionStore(), boards: boards, defaults: defaults, lastBoardID: nil
                ).target = .group(created.id)
            }

            memberWire.boardUUID = FakeBoardIdentity.uuid("AAAA")
            member = sessions.session(for: "known-A", name: "A")
            _ = await member.connection.connect(using: memberWire)
            let outsiderWire = GroupControlFakeTransport()
            outsiderWire.boardUUID = FakeBoardIdentity.uuid("XXXX")
            outsider = sessions.session(for: "known-X", name: "X")
            _ = await outsider.connection.connect(using: outsiderWire)
            sessions.select(showingOutsider ? outsider : member)

            selection = BoardSelectionStore(
                groups: groups, sessions: sessions, boards: boards, defaults: defaults, lastBoardID: nil
            )
            sessions.arbiter.scope = { [selection] in selection.outputMembers }
            let library = FaceLibraryModel()
            library.faceDocument = FaceDocument(faces: [
                SavedFace(id: "a", name: "A", type: .custom, frameBytes: ledFrame(0).bytes.map(Int.init), order: 1),
            ])
            cycle = SyncedAutoCycle(faceLibrary: library, intervalProvider: { 60 })
            connector = GroupAutoConnector(
                sessions: sessions, groupStore: groups, boardStore: boards
            ) { [dials] known, _ in
                dials.ids.append(known.id)
            }
        }

        /// Puts the modifier on screen, as the app's root view carries it.
        func mount() throws {
            let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: Color.clear.modifier(ControlTargetWiring(
                selection: selection, sessions: sessions, groups: groups, autoConnector: connector,
                editor: editor, autoConnectsGroups: true
            )))
            window.isHidden = false
            self.window = window
        }

        func unmount() {
            window?.isHidden = true
            window = nil
            for session in sessions.sessions { session.connection.disconnect() }
        }
    }

    @MainActor
    private final class Dials {
        var ids: [String] = []
    }

    private var fixture: Fixture?

    override func tearDown() {
        fixture?.unmount()
        fixture = nil
        super.tearDown()
    }

    private func fixture(restoringGroupTarget: Bool = false, showingOutsider: Bool = false) async throws -> Fixture {
        let fixture = try await Fixture(defaults: makeIsolatedDefaults(), restoringGroupTarget: restoringGroupTarget,
                                        showingOutsider: showingOutsider)
        self.fixture = fixture
        return fixture
    }

    func testChoosingAGroupReachesTheAutoConnector() async throws {
        let app = try await fixture()
        try app.mount()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(app.dialed, [])

        app.selection.target = .group(app.group.id)

        await waitUntilTrue("the offline member was never dialed") { app.dialed.first == "known-B" }
        XCTAssertTrue(app.sessions.active === app.member, "a member that is shown stays shown")
    }

    /// Choosing a group moves the pages to one of its boards and does
    /// nothing else: no board is sent anything and none loses its output.
    func testChoosingAGroupTheShownBoardIsNotInShowsAConnectedMemberAndSendsNothing() async throws {
        let app = try await fixture(showingOutsider: true)
        try app.mount()
        try? await Task.sleep(for: .milliseconds(100))
        let video = app.outsider.connection.arbiter.request(.video, on: app.outsider.connection, by: .user)
        let sent = app.memberWire.receivedCmdNames

        app.selection.target = .group(app.group.id)

        await waitUntilTrue("the pages never moved to a member") { app.sessions.active === app.member }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(app.memberWire.receivedCmdNames, sent)
        XCTAssertTrue(app.memberWire.receivedFrameBytes.isEmpty)
        XCTAssertNil(app.member.connection.output.source)
        XCTAssertTrue(app.outsider.connection.output.isCurrent(video.token), "the board left behind keeps its output")
    }

    /// Choosing another target shows other boards. It does not end what
    /// the group's boards are doing: the cycle goes on and the boards keep
    /// the lease it holds.
    func testLeavingAGroupLeavesTheSyncedCycleRunningOnItsBoards() async throws {
        let app = try await fixture()
        try app.mount()
        app.selection.target = .group(app.group.id)
        await waitUntilTrue { app.dialed.first == "known-B" }
        XCTAssertTrue(app.cycle.start(by: .user, around: app.member.connection))
        XCTAssertEqual(app.member.connection.output.source, .automatic)
        let lease = app.member.connection.output.session

        app.selection.target = .single
        try? await Task.sleep(for: .milliseconds(200))

        XCTAssertTrue(app.cycle.isRunning, "choosing another target ended the synced cycle")
        XCTAssertEqual(app.member.connection.output.source, .automatic)
        XCTAssertEqual(app.member.connection.output.session, lease)
        XCTAssertTrue(app.cycle.isCycling(app.member.connection))
        XCTAssertFalse(app.cycle.isCycling(app.outsider.connection), "a board outside the cycle is not cycling")
    }

    func testAGroupTargetRestoredAtLaunchReachesTheAutoConnectorAndDoesNotMoveThePages() async throws {
        let app = try await fixture(restoringGroupTarget: true, showingOutsider: true)
        XCTAssertEqual(app.selection.target, .group(app.group.id))

        try app.mount()

        await waitUntilTrue("the offline member was never dialed") { app.dialed.first == "known-B" }
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(app.sessions.active === app.outsider, "only an explicit choice moves the pages")
    }
}
