import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// `ControlTargetWiring` is the only path from `BoardSelectionStore.target`
/// to the fan-out, the auto-connector and the cycler. These mount the same
/// modifier the app mounts, so a target that stops reaching them fails here.
@MainActor
final class ControlTargetWiringTests: XCTestCase {
    /// The services of one app launch, with board A connected and current,
    /// board B saved but offline, and a mirror group of both.
    @MainActor
    private final class Fixture {
        let sessions = BoardSessionStore()
        let groups: BoardGroupStore
        let boards: BoardStore
        let selection: BoardSelectionStore
        let fanOut: GroupControlFanOut
        let connector: GroupAutoConnector
        let cycler: GroupAutoCycler
        let group: BoardGroup
        /// The saved boards the auto-connector dialed.
        var dialed: [String] { dials.ids }
        private let dials = Dials()
        private var window: UIWindow?

        /// - Parameter restoringGroupTarget: whether the previous launch
        ///   left the group targeted.
        init(defaults: UserDefaults, restoringGroupTarget: Bool) async throws {
            groups = BoardGroupStore(defaults: defaults)
            boards = BoardStore(defaults: defaults)
            boards.upsert(KnownBoard(id: "known-B", name: "B", physicalBoardID: "BBBB"))
            let created = groups.create(name: "测试组")
            try groups.addMember(groupID: created.id, member: .init(physicalBoardID: "AAAA", displayName: "A"))
            try groups.addMember(groupID: created.id, member: .init(
                physicalBoardID: "BBBB", displayName: "B", knownBoardIDs: ["known-B"]
            ))
            group = created
            if restoringGroupTarget {
                BoardSelectionStore(
                    groups: groups, sessions: BoardSessionStore(), boards: boards, defaults: defaults, lastBoardID: nil
                ).target = .group(created.id)
            }

            let transport = GroupControlFakeTransport()
            transport.wifiBoardId = "AAAA"
            let session = sessions.session(for: "known-A", name: "A")
            sessions.select(session)
            _ = await session.connection.connect(using: transport)

            selection = BoardSelectionStore(
                groups: groups, sessions: sessions, boards: boards, defaults: defaults, lastBoardID: nil
            )
            let coordinator = BoardGroupCoordinator(store: groups, sessions: sessions)
            let fanOut = GroupControlFanOut(sessions: sessions, groups: groups, coordinator: coordinator)
            self.fanOut = fanOut
            cycler = GroupAutoCycler(fanOut: fanOut, faceLibrary: FaceLibraryModel(), intervalProvider: { 60 })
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
                selection: selection, fanOut: fanOut, autoConnector: connector, autoCycler: cycler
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

    private func fixture(restoringGroupTarget: Bool) async throws -> Fixture {
        let fixture = try await Fixture(defaults: makeIsolatedDefaults(), restoringGroupTarget: restoringGroupTarget)
        self.fixture = fixture
        return fixture
    }

    func testChoosingAGroupReachesTheFanOutAndTheAutoConnector() async throws {
        let app = try await fixture(restoringGroupTarget: false)
        try app.mount()
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(app.fanOut.primaryID)
        XCTAssertEqual(app.dialed, [])

        app.selection.target = .group(app.group.id)

        await waitUntilTrue("the fan-out never took the group") { app.fanOut.primaryID == "AAAA" }
        await waitUntilTrue("the offline member was never dialed") { app.dialed.first == "known-B" }
    }

    func testLeavingAGroupReachesTheFanOutAndStopsTheCycler() async throws {
        let app = try await fixture(restoringGroupTarget: false)
        try app.mount()
        app.selection.target = .group(app.group.id)
        await waitUntilTrue { app.fanOut.primaryID == "AAAA" }
        XCTAssertTrue(app.cycler.start(by: .user))

        app.selection.target = .single

        await waitUntilTrue("the fan-out kept the group") { app.fanOut.primaryID == nil }
        await waitUntilTrue("synced auto kept running") { !app.cycler.wantsRunning && !app.cycler.isRunning }
    }

    func testAGroupTargetRestoredAtLaunchReachesTheFanOutAndTheAutoConnector() async throws {
        let app = try await fixture(restoringGroupTarget: true)
        XCTAssertEqual(app.selection.target, .group(app.group.id))
        XCTAssertNil(app.fanOut.primaryID)

        try app.mount()

        await waitUntilTrue("the fan-out never took the restored group") { app.fanOut.primaryID == "AAAA" }
        await waitUntilTrue("the offline member was never dialed") { app.dialed.first == "known-B" }
    }
}
