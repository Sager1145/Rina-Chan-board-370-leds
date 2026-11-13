import XCTest
@testable import RinaBoard
@testable import RinaCore

/// Step 2 of the global multi-board design: each place the app takes a
/// board's output is driven here through its real entry point, and must
/// leave the board in an activity the arbiter granted, of the right kind and
/// for the right initiator. `OutputLeaseCallSiteTests` in RinaCore checks the
/// same list against the sources, so a new place cannot be added unseen.
@MainActor
final class OutputRequestSiteTests: XCTestCase {
    @MainActor private struct Harness {
        let sessions: BoardSessionStore
        let store: BoardGroupStore
        let coordinator: BoardGroupCoordinator
        let fanOut: GroupControlFanOut
        var transports: [String: GroupControlFakeTransport]
        let group: BoardGroup

        func session(_ id: String) -> BoardSession {
            sessions.sessions.first { $0.connection.boardIdentity == id }!
        }

        func connection(_ id: String) -> BoardConnection { session(id).connection }

        var arbiter: BoardOutputArbiter { sessions.active.connection.arbiter }
    }

    /// Wired the way `RinaBoardApp` wires the same four objects.
    private func harness(_ memberIDs: [String] = ["AAAA"], mode: BoardGroup.Mode = .stitched) async throws -> Harness {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        sessions.isGroupOwned = { [weak coordinator] session in coordinator?.isGroupOwned(session) ?? false }
        let fanOut = GroupControlFanOut(sessions: sessions, groups: store, coordinator: coordinator)
        var transports: [String: GroupControlFakeTransport] = [:]
        for id in memberIDs {
            let transport = GroupControlFakeTransport()
            transport.wifiBoardId = id
            let session = sessions.session(for: "ble:\(UUID().uuidString)", name: id)
            _ = await session.connection.connect(using: transport)
            transports[id] = transport
        }
        let group = store.create(name: "测试组")
        store.setMode(id: group.id, mode: mode)
        for id in memberIDs {
            try store.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id))
        }
        return Harness(sessions: sessions, store: store, coordinator: coordinator, fanOut: fanOut,
                       transports: transports, group: store.groups[0])
    }

    private func faces() -> [SavedFace] {
        (0..<3).map { index in
            var frame = PackedFrame()
            frame.set(index)
            return SavedFace(id: "f\(index)", name: "F\(index)", type: .custom,
                             frameBytes: frame.bytes.map(Int.init), order: index)
        }
    }

    private func waitUntil(timeout: TimeInterval = 3, _ condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    // MARK: - Faces

    func testEditorSendAndLivePreview() async throws {
        let h = try await harness()
        let board = h.connection("AAAA")
        let editor = ControlViewModel()

        editor.toggle(led: 3, connection: board)
        await editor.send(connection: board)
        assertOutputGranted(.manual, by: .user, on: board)
        let sent = try XCTUnwrap(board.arbiter.activity(on: board))

        // Live preview keeps streaming under the lease the board holds.
        editor.livePreview = true
        editor.toggle(led: 4, connection: board)
        assertOutputGranted(.manual, by: .user, on: board)
        XCTAssertEqual(board.arbiter.activity(on: board), sent)
    }

    func testApplyingASavedFace() async throws {
        let h = try await harness()
        let board = h.connection("AAAA")
        let library = FaceLibraryModel()

        let applied = await library.apply(faces()[1], from: .local, connection: board)

        XCTAssertTrue(applied)
        assertOutputGranted(.manual, by: .user, on: board)
        XCTAssertEqual(h.transports["AAAA"]!.receivedFrameBytes.last, faces()[1].packedFrame?.bytes)
    }

    func testControlCenterAutoAndFaceStep() async throws {
        let h = try await harness()
        let board = h.connection("AAAA")
        let controlCenter = BoardControlCenterModel()

        await controlCenter.toggleAutoMode(connection: board)
        assertOutputGranted(.automatic, by: .user, on: board)

        await controlCenter.step(face: 1, connection: board)
        assertOutputGranted(.manual, by: .user, on: board)
    }

    // MARK: - Streams

    func testLipSyncStartAndResume() async throws {
        let h = try await harness()
        let board = h.connection("AAAA")
        let defaults = makeIsolatedDefaults()
        let lipSync = LipSyncModel(defaults: defaults, capture: SiteTestCapture(), permissionRequest: { .granted })

        await lipSync.start(connection: board)
        assertOutputGranted(.lipSync, by: .user, on: board)

        lipSync.stop(connection: board)

        // Picking the stream up again after a reconnect is not a user action.
        let streamID = try XCTUnwrap(defaults.string(forKey: "lipSyncStreamID"))
        await lipSync.start(connection: board, resumingStreamID: streamID)
        assertOutputGranted(.lipSync, by: .automatic, on: board)
        lipSync.stop(connection: board)
    }

    func testVideoOutput() async throws {
        let h = try await harness()
        let board = h.connection("AAAA")
        let video = VideoPlayerModel()

        video.beginBoardOutputForTesting(connection: board)

        assertOutputGranted(.video, by: .user, on: board)
    }

    func testDebugOutput() async throws {
        let h = try await harness()
        let board = h.connection("AAAA")
        let debug = DebugViewModel()

        await debug.sendPattern(.checker, connection: board)
        assertOutputGranted(.debug, by: .user, on: board)
        let pattern = board.arbiter.activity(on: board)

        await debug.runCommand(.setBrightness(raw: 40), connection: board)
        assertOutputGranted(.debug, by: .user, on: board)
        XCTAssertNotEqual(board.arbiter.activity(on: board), pattern, "each debug action is its own activity")
    }

    // MARK: - Watch

    func testWatchCommandsOnABoardTheWatchPicked() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let controlCenter = BoardControlCenterModel()
        let library = FaceLibraryModel()
        let cycler = GroupAutoCycler(fanOut: h.fanOut, faceLibrary: library, intervalProvider: { 3 })
        let service = WatchLinkService(deps: .init(
            sessions: h.sessions, controlCenter: controlCenter,
            lipSync: LipSyncModel(defaults: makeIsolatedDefaults(), capture: SiteTestCapture(),
                                  permissionRequest: { .granted }),
            text: TextViewModel(), groupStore: h.store, fanOut: h.fanOut, groupAutoCycler: cycler,
            groupCoordinator: h.coordinator, controlTargetStorage: { "" }
        ))
        let b = h.session("BBBB")
        await service.handle(.selectTarget(id: "board:\(b.id.uuidString)"))

        await service.handle(.stepFace(direction: 1))
        assertOutputGranted(.manual, by: .watch, on: b.connection)

        await service.handle(.setAutoMode(enabled: true))
        assertOutputGranted(.automatic, by: .watch, on: b.connection)
    }

    // MARK: - Group control

    func testFanOutSinksAreMembersOfOneMirrorActivity() async throws {
        let h = try await harness(["AAAA", "BBBB", "CCCC"])
        h.fanOut.setTarget(.group(h.group.id))
        await waitUntil { h.fanOut.primaryID != nil }
        let primary = try XCTUnwrap(h.fanOut.primaryConnection)
        let sinks = ["AAAA", "BBBB", "CCCC"].map(h.connection).filter { $0 !== primary }

        _ = try await primary.sendManualFrame(PackedFrame(), reason: "mirrored")

        assertOutputGranted(.manual, by: .user, on: primary)
        for sink in sinks { assertOutputGranted(.groupControl, by: .automatic, on: sink) }
        let mirror = try XCTUnwrap(h.arbiter.activity(on: sinks[0]))
        XCTAssertEqual(h.arbiter.activity(on: sinks[1]), mirror)
        XCTAssertEqual(h.arbiter.members(of: mirror.id).count, 2)

        // Leaving group control gives the sinks back.
        h.fanOut.setTarget(.single)
        for sink in sinks { XCTAssertNil(h.arbiter.activity(on: sink)) }
        XCTAssertFalse(h.arbiter.activities.contains(mirror))
    }

    func testSyncedAutoCycleAndItsManualStep() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let library = FaceLibraryModel()
        library.faceDocument = FaceDocument(faces: faces())
        let cycler = GroupAutoCycler(fanOut: h.fanOut, faceLibrary: library, intervalProvider: { 30 })
        h.fanOut.setTarget(.group(h.group.id))
        await waitUntil { h.fanOut.primaryID != nil }
        let primary = try XCTUnwrap(h.fanOut.primaryConnection)

        XCTAssertTrue(cycler.start())
        assertOutputGranted(.automatic, by: .user, on: primary)

        cycler.stop()
        XCTAssertNil(h.arbiter.activity(on: primary))

        // Stepping with the cycle off is a face sent by hand.
        await cycler.step(direction: 1)
        assertOutputGranted(.manual, by: .user, on: primary)
    }

    // MARK: - Group scroll

    func testGroupScrollMembersShareOneActivityUntilItStops() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.connection("AAAA"), b = h.connection("BBBB")

        try await h.coordinator.play(group: h.group, text: "AB", fps: 10, loop: true)

        assertOutputGranted(.group, by: .user, on: a)
        assertOutputGranted(.group, by: .user, on: b)
        let scroll = try XCTUnwrap(h.arbiter.activity(on: a))
        XCTAssertEqual(h.arbiter.activity(on: b), scroll)

        // Playing again is a new activity on the leases the members hold.
        let tokenA = a.output.session
        try await h.coordinator.play(group: h.group, text: "CD", fps: 10, loop: true)
        XCTAssertEqual(a.output.session, tokenA)
        let replay = try XCTUnwrap(h.arbiter.activity(on: a))
        XCTAssertNotEqual(replay, scroll)
        XCTAssertEqual(h.arbiter.activity(on: b), replay)
        XCTAssertFalse(h.arbiter.activities.contains(scroll))

        await h.coordinator.stop(group: h.group)
        XCTAssertNil(h.arbiter.activity(on: a))
        XCTAssertNil(h.arbiter.activity(on: b))
        XCTAssertTrue(h.arbiter.activities.isEmpty)
    }

    func testAFaceOnOneMemberLeavesTheScrollActivityToTheOther() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.connection("AAAA"), b = h.connection("BBBB")
        try await h.coordinator.play(group: h.group, text: "AB", fps: 10, loop: true)
        let scroll = try XCTUnwrap(h.arbiter.activity(on: a))

        _ = try await a.sendManualFrame(PackedFrame(), reason: "single")

        assertOutputGranted(.manual, by: .user, on: a)
        XCTAssertEqual(h.arbiter.activity(on: b), scroll)
        XCTAssertTrue(h.arbiter.members(of: scroll.id).elementsEqual([b]) { $0 === $1 })
    }

    func testAMemberThatReconnectsRejoinsTheScrollActivity() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.connection("AAAA"), b = h.connection("BBBB")
        try await h.coordinator.play(group: h.group, text: "AB", fps: 10, loop: true)
        let scroll = try XCTUnwrap(h.arbiter.activity(on: a))

        h.transports["BBBB"]!.disconnect()
        await waitUntil { b.connectionState != .connected }
        XCTAssertNil(h.arbiter.activity(on: b))
        XCTAssertEqual(h.arbiter.activity(on: a), scroll)

        let returned = GroupControlFakeTransport()
        returned.wifiBoardId = "BBBB"
        _ = await b.connect(using: returned)
        await h.coordinator.debugReanchorNow()
        await waitUntil { b.output.source == .group }

        XCTAssertEqual(b.output.source, .group)
        XCTAssertEqual(h.arbiter.activity(on: b), scroll, "the member came back to the playback it left")
        XCTAssertEqual(h.arbiter.activity(on: b)?.initiator, .user)
    }

    // MARK: - Giving a board up

    func testSelectingAnotherBoardReleasesTheOneLeft() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let a = h.session("AAAA"), b = h.session("BBBB")
        h.sessions.select(a)
        _ = try await a.connection.sendManualFrame(PackedFrame(), reason: "before_switch")
        XCTAssertNotNil(h.arbiter.activity(on: a.connection))

        h.sessions.select(b)

        XCTAssertNil(a.connection.output.source)
        XCTAssertNil(h.arbiter.activity(on: a.connection))
        XCTAssertTrue(h.arbiter.activities.isEmpty)
    }
}

private final class SiteTestCapture: LipSyncCapturing {
    private(set) var isRunning = false
    var currentSampleRate: Double { 16_000 }
    @MainActor func start() async throws { isRunning = true }
    func stop() { isRunning = false }
    func latestWindow(count: Int) -> (samples: [Float], sampleRate: Double) {
        (Array(repeating: 0, count: count), currentSampleRate)
    }
}
