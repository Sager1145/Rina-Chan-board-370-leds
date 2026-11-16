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
        let coordinator: BoardGroupPlayback
        let selection: BoardSelectionStore
        var transports: [String: GroupControlFakeTransport]
        let group: BoardGroup

        func session(_ id: String) -> BoardSession {
            sessions.sessions.first { $0.connection.boardIdentity == id }!
        }

        func connection(_ id: String) -> BoardConnection { session(id).connection }

        var arbiter: BoardOutputArbiter { sessions.active.connection.arbiter }
    }

    /// Wired the way `RinaBoardApp` wires the same four objects. The group
    /// is saved but not targeted: one board is in scope until a test
    /// targets it.
    private func harness(_ memberIDs: [String] = [FakeBoardIdentity.uuid("AAAA")], mode: BoardGroup.Mode = .stitched,
                         configure: (GroupControlFakeTransport) -> Void = { _ in }) async throws -> Harness {
        let sessions = BoardSessionStore()
        let defaults = makeIsolatedDefaults()
        let store = BoardGroupStore(defaults: defaults)
        let coordinator = BoardGroupPlayback(store: store, sessions: sessions)
        let selection = BoardSelectionStore(groups: store, sessions: sessions, boards: BoardStore(defaults: defaults),
                                            defaults: defaults, lastBoardID: nil)
        sessions.arbiter.scope = { [selection] in selection.outputMembers }
        var transports: [String: GroupControlFakeTransport] = [:]
        for id in memberIDs {
            let transport = GroupControlFakeTransport()
            transport.boardUUID = id
            configure(transport)
            let session = sessions.session(for: "ble:\(UUID().uuidString)", name: id)
            _ = await session.connection.connect(using: transport)
            transports[id] = transport
        }
        let group = store.create(name: "测试组")
        store.setMode(id: group.id, mode: mode)
        for id in memberIDs {
            try store.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id))
        }
        return Harness(sessions: sessions, store: store, coordinator: coordinator, selection: selection,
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

    func testEditorSend() async throws {
        let h = try await harness()
        let board = h.connection(FakeBoardIdentity.uuid("AAAA"))
        let editor = ControlViewModel()
        editor.livePreview = false

        editor.toggle(led: 3, connection: board)
        XCTAssertNil(board.arbiter.activity(on: board), "with live preview off an edit sends nothing")
        await editor.send(connection: board)

        assertOutputGranted(.manual, by: .user, on: board)
        XCTAssertEqual(h.transports[FakeBoardIdentity.uuid("AAAA")]!.receivedFrameBytes.last, editor.draftFrame.bytes)
    }

    func testEditorLivePreview() async throws {
        let h = try await harness()
        let board = h.connection(FakeBoardIdentity.uuid("AAAA"))
        let wire = h.transports[FakeBoardIdentity.uuid("AAAA")]!
        let editor = ControlViewModel()
        XCTAssertTrue(editor.livePreview)
        XCTAssertNil(board.output.source)

        // The first live edit takes a board nothing holds.
        editor.toggle(led: 3, connection: board)
        assertOutputGranted(.manual, by: .user, on: board)
        let preview = try XCTUnwrap(board.arbiter.activity(on: board))
        await waitUntil { wire.receivedFrameBytes.last == editor.draftFrame.bytes }
        XCTAssertEqual(wire.receivedFrameBytes.last, editor.draftFrame.bytes)

        // The next edit streams under the same lease.
        editor.toggle(led: 4, connection: board)
        XCTAssertEqual(board.arbiter.activity(on: board), preview)
        await waitUntil { wire.receivedFrameBytes.last == editor.draftFrame.bytes }
        XCTAssertEqual(wire.receivedFrameBytes.last, editor.draftFrame.bytes)

        // An edit made while another feature holds the board is dropped
        // (global multi-board step 6a; before it, the edit took the board
        // back). Turning live preview on by hand is what takes it.
        await DebugViewModel().sendPattern(.checker, connection: board)
        XCTAssertEqual(board.output.source, .debug)
        editor.toggle(led: 5, connection: board)
        XCTAssertEqual(board.output.source, .debug)
        XCTAssertFalse(editor.isLivePreviewOn(connection: board))
        editor.setLivePreview(true, connection: board)
        assertOutputGranted(.manual, by: .user, on: board)
        XCTAssertNotEqual(board.arbiter.activity(on: board), preview)
        await waitUntil { wire.receivedFrameBytes.last == editor.draftFrame.bytes }
        XCTAssertEqual(wire.receivedFrameBytes.last, editor.draftFrame.bytes)
    }

    func testApplyingASavedFace() async throws {
        let h = try await harness()
        let board = h.connection(FakeBoardIdentity.uuid("AAAA"))
        let library = FaceLibraryModel()

        let applied = await library.apply(faces()[1], from: .local, connection: board)

        XCTAssertTrue(applied)
        assertOutputGranted(.manual, by: .user, on: board)
        XCTAssertEqual(h.transports[FakeBoardIdentity.uuid("AAAA")]!.receivedFrameBytes.last, faces()[1].packedFrame?.bytes)
    }

    func testControlCenterAutoAndFaceStep() async throws {
        let h = try await harness()
        let board = h.connection(FakeBoardIdentity.uuid("AAAA"))
        let controlCenter = BoardControlCenterModel()

        await controlCenter.toggleAutoMode(connection: board)
        assertOutputGranted(.automatic, by: .user, on: board)

        await controlCenter.step(face: 1, connection: board)
        assertOutputGranted(.manual, by: .user, on: board)
    }

    // MARK: - Streams

    func testLipSyncStartAndResume() async throws {
        let h = try await harness()
        let board = h.connection(FakeBoardIdentity.uuid("AAAA"))
        let defaults = makeIsolatedDefaults()
        let lipSync = LipSyncModel(defaults: defaults, capture: SiteTestCapture(), permissionRequest: { .granted })

        await lipSync.start(connection: board)
        assertOutputGranted(.lipSync, by: .user, on: board)

        lipSync.stop()

        // Picking the stream up again after a reconnect is not a user action.
        let streamID = try XCTUnwrap(defaults.string(forKey: "lipSyncStreamID"))
        await lipSync.start(connection: board, resumingStreamID: streamID)
        assertOutputGranted(.lipSync, by: .automatic, on: board)
        lipSync.stop()
    }

    func testVideoOutput() async throws {
        let h = try await harness()
        let board = h.connection(FakeBoardIdentity.uuid("AAAA"))
        let video = VideoPlayerModel()

        video.beginBoardOutputForTesting(connection: board)

        assertOutputGranted(.video, by: .user, on: board)
    }

    func testDebugOutput() async throws {
        let h = try await harness()
        let board = h.connection(FakeBoardIdentity.uuid("AAAA"))
        let debug = DebugViewModel()

        await debug.sendPattern(.checker, connection: board)
        assertOutputGranted(.debug, by: .user, on: board)
        let pattern = board.arbiter.activity(on: board)

        await debug.runCommand(.setBrightness(raw: 40), connection: board)
        assertOutputGranted(.debug, by: .user, on: board)
        XCTAssertNotEqual(board.arbiter.activity(on: board), pattern, "each debug action is its own activity")
    }

    /// Each remaining debug sender, on a board another feature holds: it
    /// must take the board as a new debug activity of the user's.
    func testDebugPackedLabAndMonitorTakeTheBoardAsDebugActivities() async throws {
        let h = try await harness()
        let board = h.connection(FakeBoardIdentity.uuid("AAAA"))
        let wire = h.transports[FakeBoardIdentity.uuid("AAAA")]!
        let debug = DebugViewModel()
        var last: OutputActivity?
        func takesTheBoard(_ name: String, _ action: () async -> Void) async throws {
            _ = try await board.sendManualFrame(PackedFrame(), reason: "before_\(name)")
            await action()
            assertOutputGranted(.debug, by: .user, on: board)
            let activity = board.arbiter.activity(on: board)
            XCTAssertNotEqual(activity, last, name)
            last = activity
        }

        var frame = PackedFrame()
        frame.set(9)
        debug.packedLabText = frame.bytes.map { String(format: "%02x", $0) }.joined()
        debug.parsePackedLab()
        try await takesTheBoard("packed_lab") { await debug.sendPackedLab(connection: board) }
        XCTAssertEqual(wire.receivedFrameBytes.last, frame.bytes)

        debug.monitorInput = #"{"cmd":"start_scroll","intervalMs":100}"#
        try await takesTheBoard("monitor") { await debug.sendMonitorCommand(connection: board) }
        XCTAssertEqual(wire.receivedCmdNames.last, "start_scroll")
    }

    /// Clearing the config board's user faces is a new manual activity of the
    /// user's on that board, even over another feature's hold, and a board
    /// the settings page did not pick keeps what it was doing.
    func testClearingUserFacesTakesTheConfigBoardOnly() async throws {
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")])
        let config = h.connection(FakeBoardIdentity.uuid("BBBB"))
        let other = h.connection(FakeBoardIdentity.uuid("AAAA"))
        let workspace = SettingsWorkspace(initialSelection: .board)
        _ = try await config.sendManualFrame(PackedFrame(), reason: "before_clear")
        _ = try await other.sendManualFrame(PackedFrame(), reason: "before_clear")
        let held = config.arbiter.activity(on: config)
        let othersActivity = other.arbiter.activity(on: other)

        await workspace.clearBoardUserFaces(connection: config, boardName: "B")

        assertOutputGranted(.manual, by: .user, on: config)
        XCTAssertNotEqual(config.arbiter.activity(on: config), held, "a new activity, not the one another feature held")
        XCTAssertEqual(other.arbiter.activity(on: other), othersActivity, "a board outside the pick is untouched")
        XCTAssertEqual(h.transports[FakeBoardIdentity.uuid("BBBB")]!.receivedCmdNames.last, "faces_clear_user")
        XCTAssertFalse(h.transports[FakeBoardIdentity.uuid("AAAA")]!.receivedCmdNames.contains("faces_clear_user"))
    }

    // MARK: - Watch

    func testWatchCommandsOnABoardTheWatchPicked() async throws {
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")])
        let controlCenter = BoardControlCenterModel()
        let library = FaceLibraryModel()
        let cycle = SyncedAutoCycle(faceLibrary: library, intervalProvider: { 3 })
        let service = WatchLinkService(deps: .init(
            sessions: h.sessions, controlCenter: controlCenter,
            lipSync: LipSyncModel(defaults: makeIsolatedDefaults(), capture: SiteTestCapture(),
                                  permissionRequest: { .granted }),
            text: TextViewModel(), groupStore: h.store, groupAutoCycle: cycle,
            groupCoordinator: h.coordinator, controlTarget: { .single }
        ))
        let b = h.session(FakeBoardIdentity.uuid("BBBB"))
        await service.handle(.selectTarget(id: "board:\(b.id.uuidString)"))

        await service.handle(.stepFace(direction: 1))
        assertOutputGranted(.manual, by: .watch, on: b.connection)

        await service.handle(.setAutoMode(enabled: true))
        assertOutputGranted(.automatic, by: .watch, on: b.connection)
    }

    // MARK: - Several boards

    /// With a group targeted, a page's output is one activity granted on
    /// every member alike, whichever member it was asked of.
    func testOutputAskedWithAGroupTargetedIsOneActivityOnEveryMember() async throws {
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")])
        h.selection.target = .group(h.group.id)
        let boards = [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")].map(h.connection)

        let applied = await FaceLibraryModel().apply(faces()[1], from: .local, connection: boards[1])

        XCTAssertTrue(applied)
        for board in boards { assertOutputGranted(.manual, by: .user, on: board) }
        let face = try XCTUnwrap(h.arbiter.activity(on: boards[0]))
        XCTAssertEqual(h.arbiter.activity(on: boards[2]), face)
        XCTAssertEqual(h.arbiter.members(of: face.id).count, 3)
        XCTAssertEqual(h.arbiter.activities, [face])
    }

    func testSyncedAutoCycleAndItsManualStep() async throws {
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")])
        let library = FaceLibraryModel()
        library.faceDocument = FaceDocument(faces: faces())
        let cycle = SyncedAutoCycle(faceLibrary: library, intervalProvider: { 30 })
        h.selection.target = .group(h.group.id)
        let a = h.connection(FakeBoardIdentity.uuid("AAAA")), b = h.connection(FakeBoardIdentity.uuid("BBBB"))

        XCTAssertTrue(cycle.start(by: .user, around: a))
        assertOutputGranted(.automatic, by: .user, on: a)
        assertOutputGranted(.automatic, by: .user, on: b)
        XCTAssertEqual(h.arbiter.activity(on: a), h.arbiter.activity(on: b))

        cycle.stop()
        XCTAssertNil(h.arbiter.activity(on: a))
        XCTAssertNil(h.arbiter.activity(on: b))

        // Stepping with the cycle off is a face sent by hand.
        await cycle.step(direction: 1, around: b)
        assertOutputGranted(.manual, by: .user, on: a)
        assertOutputGranted(.manual, by: .user, on: b)
    }

    /// A member that returns to a stream is granted it again by the app,
    /// in the activity the others are still in.
    func testABoardThatReturnsRejoinsItsActivityAutomatically() async throws {
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")])
        h.selection.target = .group(h.group.id)
        let a = h.connection(FakeBoardIdentity.uuid("AAAA")), b = h.connection(FakeBoardIdentity.uuid("BBBB"))
        let video = VideoPlayerModel()
        video.beginBoardOutputForTesting(connection: a)
        let stream = try XCTUnwrap(h.arbiter.activity(on: a))
        assertOutputGranted(.video, by: .user, on: b)

        h.transports[FakeBoardIdentity.uuid("BBBB")]!.disconnect()
        await waitUntil { b.connectionState != .connected }
        XCTAssertNil(h.arbiter.activity(on: b))
        let returned = GroupControlFakeTransport()
        returned.boardUUID = FakeBoardIdentity.uuid("BBBB")
        _ = await b.connect(using: returned)

        await waitUntil { h.arbiter.activity(on: b) != nil }
        XCTAssertEqual(h.arbiter.activity(on: b), stream, "the activity keeps who started it")
        XCTAssertEqual(h.arbiter.members(of: stream.id).count, 3)
    }

    /// A video started again after the scope shrank moves to the new scope:
    /// the board it left is given up, and is not handed the video again when
    /// its link comes back.
    func testAVideoStartedAgainOnASmallerScopeGivesUpTheBoardItLeft() async throws {
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")])
        h.selection.target = .group(h.group.id)
        let a = h.connection(FakeBoardIdentity.uuid("AAAA")), b = h.connection(FakeBoardIdentity.uuid("BBBB"))
        let video = VideoPlayerModel()
        video.beginBoardOutputForTesting(connection: a)
        assertOutputGranted(.video, by: .user, on: b)

        h.selection.target = .single
        h.sessions.select(h.session(FakeBoardIdentity.uuid("AAAA")))
        video.beginBoardOutputForTesting(connection: a)

        assertOutputGranted(.video, by: .user, on: a)
        XCTAssertNil(b.output.source, "the board outside the new scope is held by nothing")
        XCTAssertNil(h.arbiter.activity(on: b))
        XCTAssertEqual(h.arbiter.activities.count, 1, "the earlier activity is over")

        h.transports[FakeBoardIdentity.uuid("BBBB")]!.disconnect()
        await waitUntil { b.connectionState != .connected }
        let returned = GroupControlFakeTransport()
        returned.boardUUID = FakeBoardIdentity.uuid("BBBB")
        _ = await b.connect(using: returned)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertNil(b.output.source, "an output that moved away does not come back by itself")
        XCTAssertTrue(returned.receivedFrameBytes.isEmpty)
    }

    // MARK: - Group scroll

    func testGroupScrollMembersShareOneActivityUntilItStops() async throws {
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")])
        let a = h.connection(FakeBoardIdentity.uuid("AAAA")), b = h.connection(FakeBoardIdentity.uuid("BBBB"))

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
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")])
        let a = h.connection(FakeBoardIdentity.uuid("AAAA")), b = h.connection(FakeBoardIdentity.uuid("BBBB"))
        try await h.coordinator.play(group: h.group, text: "AB", fps: 10, loop: true)
        let scroll = try XCTUnwrap(h.arbiter.activity(on: a))

        _ = try await a.sendManualFrame(PackedFrame(), reason: "single")

        assertOutputGranted(.manual, by: .user, on: a)
        XCTAssertEqual(h.arbiter.activity(on: b), scroll)
        XCTAssertTrue(h.arbiter.members(of: scroll.id).elementsEqual([b]) { $0 === $1 })
    }

    func testAMemberThatReconnectsRejoinsTheScrollActivity() async throws {
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")])
        let a = h.connection(FakeBoardIdentity.uuid("AAAA")), b = h.connection(FakeBoardIdentity.uuid("BBBB"))
        try await h.coordinator.play(group: h.group, text: "AB", fps: 10, loop: true)
        let scroll = try XCTUnwrap(h.arbiter.activity(on: a))

        h.transports[FakeBoardIdentity.uuid("BBBB")]!.disconnect()
        await waitUntil { b.connectionState != .connected }
        XCTAssertNil(h.arbiter.activity(on: b))
        XCTAssertEqual(h.arbiter.activity(on: a), scroll)

        let returned = GroupControlFakeTransport()
        returned.boardUUID = FakeBoardIdentity.uuid("BBBB")
        _ = await b.connect(using: returned)
        await h.coordinator.debugReanchorNow()
        await waitUntil { b.output.source == .group }

        XCTAssertEqual(b.output.source, .group)
        XCTAssertEqual(h.arbiter.activity(on: b), scroll, "the member came back to the playback it left")
        XCTAssertEqual(h.arbiter.activity(on: b)?.initiator, .user)
    }

    func testTheFirstMemberBackAfterAllDroppedRejoinsTheUsersPlayback() async throws {
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")])
        let a = h.connection(FakeBoardIdentity.uuid("AAAA")), b = h.connection(FakeBoardIdentity.uuid("BBBB"))
        try await h.coordinator.play(group: h.group, text: "AB", fps: 10, loop: true)
        let scroll = try XCTUnwrap(h.arbiter.activity(on: a))

        h.transports[FakeBoardIdentity.uuid("AAAA")]!.disconnect()
        h.transports[FakeBoardIdentity.uuid("BBBB")]!.disconnect()
        await waitUntil { a.connectionState != .connected && b.connectionState != .connected }
        XCTAssertTrue(h.arbiter.activities.isEmpty, "no board holds the playback while every link is down")

        let returned = GroupControlFakeTransport()
        returned.boardUUID = FakeBoardIdentity.uuid("BBBB")
        _ = await b.connect(using: returned)
        await h.coordinator.debugReanchorNow()
        await waitUntil { b.output.source == .group }

        assertOutputGranted(.group, by: .user, on: b)
        XCTAssertEqual(h.arbiter.activity(on: b), scroll, "it is still the playback the user started")
    }

    // MARK: - Group scroll: stopping boards

    /// The three stops send `stop_scroll` under a `.group` lease. A board
    /// that already holds one must keep it until the reply: restarting it
    /// would cancel the stop in flight and count as a takeover. Each test
    /// holds the reply and looks at the board in between.

    func testStoppingTheActiveGroupKeepsEachMembersLeaseUntilItsStopReplies() async throws {
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")])
        let a = h.connection(FakeBoardIdentity.uuid("AAAA")), b = h.connection(FakeBoardIdentity.uuid("BBBB"))
        try await h.coordinator.play(group: h.group, text: "AB", fps: 10, loop: true)
        let scroll = try XCTUnwrap(h.arbiter.activity(on: a))
        let tokens = [a.output.session, b.output.session]
        for wire in h.transports.values { wire.holdCmds = ["stop_scroll"] }

        let stopping = Task { await h.coordinator.stop(group: h.group) }
        for (index, id) in [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")].enumerated() {
            let board = h.connection(id)
            await waitUntil { h.transports[id]!.heldCount("stop_scroll") == 1 }
            XCTAssertEqual(h.transports[id]!.heldCount("stop_scroll"), 1)
            XCTAssertEqual(board.output.session, tokens[index], "\(id) was given a new lease to be stopped")
            XCTAssertEqual(h.arbiter.activity(on: board), scroll)
            h.transports[id]!.releaseHeld("stop_scroll")
        }
        await stopping.value

        XCTAssertNil(a.output.source)
        XCTAssertNil(b.output.source)
        XCTAssertTrue(h.arbiter.activities.isEmpty)
    }

    /// Another set playing takes only the boards it shares: the board it left out keeps
    /// playing its own set, with nothing sent to it.
    func testPlayingAnotherGroupLeavesTheBoardItLeftOutPlaying() async throws {
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")])
        let a = h.connection(FakeBoardIdentity.uuid("AAAA"))
        let second = h.store.create(name: "第二组")
        h.store.setMode(id: second.id, mode: .stitched)
        h.store.removeMember(groupID: h.group.id, physicalBoardID: FakeBoardIdentity.uuid("CCCC"))
        for id in [FakeBoardIdentity.uuid("BBBB"), FakeBoardIdentity.uuid("CCCC")] {
            try h.store.addMember(groupID: second.id, member: .init(physicalBoardID: id, displayName: id))
        }
        let first = try XCTUnwrap(h.store.groups.first { $0.id == h.group.id })
        XCTAssertEqual(first.members.map(\.physicalBoardID), [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")])
        try await h.coordinator.play(group: first, text: "AB", fps: 10, loop: true)
        let scroll = try XCTUnwrap(h.arbiter.activity(on: a))
        let token = a.output.session

        try await h.coordinator.play(group: try XCTUnwrap(h.store.groups.first { $0.id == second.id }),
                                     text: "CD", fps: 10, loop: true)

        XCTAssertFalse(h.transports[FakeBoardIdentity.uuid("AAAA")]!.receivedCmdNames.contains("stop_scroll"))
        XCTAssertEqual(a.output.session, token, "the board left out keeps its lease")
        XCTAssertEqual(h.arbiter.activity(on: a), scroll)
        XCTAssertNotEqual(h.arbiter.activity(on: h.connection(FakeBoardIdentity.uuid("BBBB"))), scroll)
        XCTAssertTrue(h.coordinator.isActive(first.id))
        XCTAssertTrue(h.coordinator.isActive(second.id))
    }

    /// A board found scrolling with no lease (the app relaunched, or its
    /// link came back) is taken as the user's group output to be stopped.
    func testStoppingAGroupTheAppIsNotDrivingTakesItsScrollingBoardsForTheUser() async throws {
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")]) { $0.rendererFields = ["scrollFrameCount": 10] }
        let a = h.connection(FakeBoardIdentity.uuid("AAAA"))
        XCTAssertNil(a.output.source)
        XCTAssertTrue(h.arbiter.activities.isEmpty)
        h.transports[FakeBoardIdentity.uuid("AAAA")]!.holdCmds = ["stop_scroll"]

        let stopping = Task { await h.coordinator.stop(group: h.group) }
        await waitUntil { h.transports[FakeBoardIdentity.uuid("AAAA")]!.heldCount("stop_scroll") == 1 }

        XCTAssertEqual(h.transports[FakeBoardIdentity.uuid("AAAA")]!.heldCount("stop_scroll"), 1)
        assertOutputGranted(.group, by: .user, on: a)

        h.transports[FakeBoardIdentity.uuid("AAAA")]!.releaseHeld("stop_scroll")
        await stopping.value
        XCTAssertEqual(h.transports[FakeBoardIdentity.uuid("BBBB")]!.receivedCmdNames.last, "stop_scroll")
        XCTAssertTrue(h.arbiter.activities.isEmpty)
    }

    // MARK: - Showing another board

    /// Showing another board is not a request: the board left behind keeps
    /// its grant and its activity.
    func testShowingAnotherBoardLeavesTheOneLeftInItsActivity() async throws {
        let h = try await harness([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")])
        let a = h.session(FakeBoardIdentity.uuid("AAAA")), b = h.session(FakeBoardIdentity.uuid("BBBB"))
        h.sessions.select(a)
        _ = try await a.connection.sendManualFrame(PackedFrame(), reason: "before_switch")
        let face = try XCTUnwrap(h.arbiter.activity(on: a.connection))

        h.sessions.select(b)

        XCTAssertEqual(a.connection.output.source, .manual)
        XCTAssertEqual(h.arbiter.activity(on: a.connection), face)
        XCTAssertNil(h.arbiter.activity(on: b.connection))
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
