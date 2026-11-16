import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// Step 6a of the global multi-board design, "viewing is not claiming":
/// changing what the pages look at, switching tabs, a page appearing,
/// dragging a draft control and editing with live preview off ask the
/// arbiter for nothing and send no board anything.
///
/// The pages are the app's real views over fake boards. "Nothing" is checked
/// at the wire (every frame, upload and non-read command each board got) and
/// at the arbiter (each board's lease, and the activities on record).
@MainActor
final class ViewingDoesNotClaimTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    /// Board A shows a face this app sent; board B cycles faces by itself.
    private func makeRig() async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect(FakeBoardIdentity.uuid("AAAA"))
        let b = rig.boards.sessions.session(for: "ble:\(UUID().uuidString)", name: FakeBoardIdentity.uuid("BBBB"))
        let wire = GroupControlFakeTransport()
        wire.boardUUID = FakeBoardIdentity.uuid("BBBB")
        wire.rendererMode = "auto"
        _ = await b.connection.connect(using: wire)
        rig.boards.adopt(wire, as: FakeBoardIdentity.uuid("BBBB"))
        try await rig.boards.connection(FakeBoardIdentity.uuid("AAAA")).sendManualFrame(ledFrame(3), reason: "test")
        rig.look(at: FakeBoardIdentity.uuid("AAAA"))
        return rig
    }

    /// What must not move while the pages are only looked at.
    private struct Untouched: Equatable {
        let writes: [[String]]
        let leases: [UUID?]
        let activities: Set<UUID>
    }

    private func snapshot(_ rig: PageRig) -> Untouched {
        Untouched(writes: [FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")].map(rig.writes), leases: rig.leases([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")]),
                  activities: Set(rig.boards.sessions.arbiter.activities.map(\.id)))
    }

    /// The five content pages, as the app's tab view holds them.
    private struct Pages: View {
        @Environment(AppRouter.self) private var router

        var body: some View {
            TabView(selection: Bindable(router).selectedTab) {
                ControlView().tag(AppTab.control)
                ScrollTextView().tag(AppTab.text)
                LipSyncView().tag(AppTab.lipSync)
                PerformanceTabView().tag(AppTab.presetLive)
            }
            // What the app does on a tab switch, not a copy of it.
            .modifier(TabSwitchWiring(tab: router.selectedTab, restoreLastTab: false))
        }
    }

    // MARK: The draft stays while another board is looked at (M13)

    func testDraftSurvivesLookingAtAnotherBoardAndComingBackWithoutSendingAnything() async throws {
        let rig = try await makeRig()
        await rig.lookAndSync(at: FakeBoardIdentity.uuid("AAAA"))
        rig.editor.livePreview = false
        rig.editor.toggle(led: 0, connection: rig.current)
        rig.editor.saveName = "my draft"
        let drawn = rig.editor.draftFrame
        let before = snapshot(rig)

        await rig.lookAndSync(at: FakeBoardIdentity.uuid("BBBB"))
        XCTAssertEqual(rig.editor.draftFrame, drawn, "the draft is kept while B is looked at")
        XCTAssertTrue(rig.editor.canUndo)
        XCTAssertEqual(rig.editor.saveName, "my draft")
        await rig.lookAndSync(at: FakeBoardIdentity.uuid("AAAA"))
        XCTAssertEqual(rig.editor.draftFrame, drawn)
        XCTAssertTrue(rig.editor.canUndo)
        XCTAssertEqual(rig.editor.saveName, "my draft")
        XCTAssertEqual(snapshot(rig), before, "looking sent nothing")
    }

    func testDraftSentToABoardKeepsThatOwnerWhileAnotherBoardIsLookedAt() async throws {
        let rig = try await makeRig()
        await rig.lookAndSync(at: FakeBoardIdentity.uuid("AAAA"))
        rig.editor.livePreview = false
        rig.editor.toggle(led: 0, connection: rig.current)
        await rig.editor.send(connection: rig.current)
        let owner = try XCTUnwrap(rig.current.boardKey)
        XCTAssertEqual(rig.editor.draftBoardID, owner, "an explicit send puts the draft on that board")
        let drawn = rig.editor.draftFrame

        await rig.lookAndSync(at: FakeBoardIdentity.uuid("BBBB"))
        XCTAssertEqual(rig.editor.draftBoardID, owner, "looking at B does not move or drop it")
        XCTAssertEqual(rig.editor.draftFrame, drawn)
        XCTAssertTrue(rig.editor.canUndo)
    }

    func testOverwriteIsOfferedOnlyOnTheBoardTheFaceCameFrom() async throws {
        let rig = try await makeRig()
        await rig.lookAndSync(at: FakeBoardIdentity.uuid("AAAA"))
        let a = rig.current
        let keyA = try XCTUnwrap(a.boardKey)
        let face = SavedFace(id: "face_on_A", name: "on A", type: .custom,
                             frameBytes: PackedFrame().bytes.map(Int.init), order: 1,
                             editable: true, deletable: true, locked: false)
        rig.editor.loadForEditing(FaceEditRequest(id: 1, face: face, location: .board, asCopy: false,
                                                  boardID: keyA, boardGeneration: a.connectionGeneration))
        XCTAssertTrue(rig.editor.offersOverwrite(on: a))

        await rig.lookAndSync(at: FakeBoardIdentity.uuid("BBBB"))
        XCTAssertFalse(rig.editor.offersOverwrite(on: rig.current),
                       "the original is on A: B is only a place to save a new copy")
        XCTAssertEqual(rig.editor.editingFaceId, "face_on_A", "the draft and its target are kept")
    }

    // MARK: A page appearing, switching tabs

    func testEveryPageAppearingAndEveryTabSwitchSendsNothingAndTakesNoBoard() async throws {
        let rig = try await makeRig()
        let before = snapshot(rig)

        try rig.mount(Pages())
        await rig.settle()
        XCTAssertEqual(snapshot(rig), before, "the first page appeared")

        for tab in [AppTab.text, .lipSync, .presetLive, .control, .text] {
            rig.router.selectedTab = tab
            await rig.settle()
            XCTAssertEqual(snapshot(rig), before, "switched to \(tab)")
        }
        // 演出 and 视频 share a tab.
        rig.router.show(.video)
        await rig.settle()
        XCTAssertEqual(snapshot(rig), before, "switched to the video page")
    }

    // MARK: Changing the scope

    func testChangingTheScopeOnEveryPageSendsNothingAndEndsNothing() async throws {
        let rig = try await makeRig()
        try rig.mount(Pages())
        await rig.settle()
        let before = snapshot(rig)

        for tab in [AppTab.control, .text, .lipSync, .presetLive] {
            rig.router.selectedTab = tab
            await rig.settle()
            // One board to another, then to a group of both, then back.
            await rig.lookAndSync(at: FakeBoardIdentity.uuid("BBBB"))
            await rig.settle()
            XCTAssertEqual(snapshot(rig), before, "\(tab): looked at B")
            try rig.boards.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
            await rig.settle()
            XCTAssertEqual(snapshot(rig), before, "\(tab): targeted the group")
            rig.boards.selection.target = .single
            await rig.lookAndSync(at: FakeBoardIdentity.uuid("AAAA"))
            await rig.settle()
            XCTAssertEqual(snapshot(rig), before, "\(tab): back to A")
        }
        XCTAssertEqual(rig.boards.connection(FakeBoardIdentity.uuid("AAAA")).output.source, .manual, "A keeps the face it was sent")
    }

    func testLivePreviewEndsWithItsScopeAndIsOffForTheNewOne() async throws {
        let rig = try await makeRig()
        try rig.mount(Pages())
        await rig.settle()
        let a = rig.boards.connection(FakeBoardIdentity.uuid("AAAA"))

        // On for A, which shows a plain face: an edit reaches it.
        XCTAssertTrue(rig.editor.isLivePreviewOn(connection: a))
        rig.editor.toggle(led: 10, connection: a)
        await waitUntilTrue("the live edit never reached A") { rig.boards.frames(FakeBoardIdentity.uuid("AAAA")).count == 2 }
        let before = snapshot(rig)

        rig.look(at: FakeBoardIdentity.uuid("BBBB"))
        await rig.settle()
        XCTAssertFalse(rig.editor.livePreview, "the switch is off for the new scope")
        XCTAssertFalse(rig.editor.isLivePreviewOn(connection: rig.current))
        // An edit now changes the draft only: not on B, and not on A either.
        rig.editor.toggle(led: 11, connection: rig.current)
        await rig.settle()
        XCTAssertEqual(snapshot(rig), before)

        // Back on A it stays off until it is turned on again by hand.
        rig.look(at: FakeBoardIdentity.uuid("AAAA"))
        await rig.settle()
        XCTAssertFalse(rig.editor.isLivePreviewOn(connection: a))
        rig.editor.toggle(led: 12, connection: a)
        await rig.settle()
        XCTAssertEqual(snapshot(rig), before)
        rig.editor.setLivePreview(true, connection: a)
        rig.editor.toggle(led: 13, connection: a)
        await waitUntilTrue("live preview turned on again never sent") { rig.boards.frames(FakeBoardIdentity.uuid("AAAA")).count == 3 }
        XCTAssertEqual(rig.writes(FakeBoardIdentity.uuid("BBBB")), before.writes[1])
    }

    // MARK: Editing with live preview off or not in effect

    func testEditorEditsWithLivePreviewOffSendNothing() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection(FakeBoardIdentity.uuid("AAAA"))
        rig.editor.setLivePreview(false, connection: a)
        let before = snapshot(rig)

        rig.editor.toggle(led: 1, connection: a)
        _ = rig.editor.paint(led: 2, connection: a)
        rig.editor.invert(connection: a)
        rig.editor.randomizeParts(connection: a)
        rig.editor.undo(connection: a)
        rig.editor.clear(connection: a)
        await rig.settle()

        XCTAssertEqual(snapshot(rig), before)
    }

    func testLivePreviewNeverStartsByItselfOverAnAutoCycle() async throws {
        let rig = try await makeRig()
        rig.look(at: FakeBoardIdentity.uuid("BBBB"))
        let b = rig.boards.connection(FakeBoardIdentity.uuid("BBBB"))
        // The person's choice is still "on", as after a fresh launch.
        rig.editor.livePreview = true
        let before = snapshot(rig)

        XCTAssertFalse(rig.editor.isLivePreviewOn(connection: b), "the switch shows off over an auto cycle")
        rig.editor.toggle(led: 1, connection: b)
        rig.editor.clear(connection: b)
        await rig.settle()
        XCTAssertEqual(snapshot(rig), before, "the frames are dropped; only the draft changed")

        // Turning it on by hand is the explicit action that takes the board,
        // with something drawn: an empty draft is never pushed (A6).
        rig.editor.toggle(led: 2, connection: b)
        rig.editor.setLivePreview(true, connection: b)
        await waitUntilTrue("turning live preview on never showed the draft") { rig.boards.frames(FakeBoardIdentity.uuid("BBBB")).count == 1 }
        XCTAssertEqual(b.output.source, .manual)
        XCTAssertTrue(rig.editor.isLivePreviewOn(connection: b))
        XCTAssertEqual(rig.writes(FakeBoardIdentity.uuid("AAAA")), before.writes[0])
    }

    // MARK: Dragging draft controls

    /// The text page's speed and loop controls, with the pages looking at a
    /// board that is not scrolling: on a board in another mode, and while a
    /// scroll this page started runs on a board that is not in scope.
    func testTextSpeedAndLoopOverABoardInAnotherModeChangeTheDraftOnly() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection(FakeBoardIdentity.uuid("AAAA"))
        let b = rig.boards.connection(FakeBoardIdentity.uuid("BBBB"))
        rig.text.text = "Rina"
        try await rig.scrollText(on: FakeBoardIdentity.uuid("AAAA"))
        XCTAssertTrue(rig.text.controlsScroll(on: a), "the page controls the scroll it sent to A")
        rig.look(at: FakeBoardIdentity.uuid("BBBB"))
        let before = snapshot(rig)

        rig.text.setRequestedFps(42, connection: b)
        await rig.text.setLoopPlayback(false, connection: b)
        await rig.text.setLoopPlayback(true, connection: b)
        rig.text.setRequestedFps(17, connection: b)
        await rig.settle()

        XCTAssertEqual(snapshot(rig), before, "neither B nor the scroll on A was told anything")
        XCTAssertEqual(rig.text.requestedFps, 17, "the draft keeps the value for the next send")
        XCTAssertFalse(rig.text.controlsScroll(on: b))

        // The same controls over the board the page's scroll runs on retune it.
        rig.look(at: FakeBoardIdentity.uuid("AAAA"))
        await rig.text.setLoopPlayback(false, connection: a)
        XCTAssertEqual(rig.boards.transport(FakeBoardIdentity.uuid("AAAA")).receivedCmdNames.last, "set_scroll_loop")
        XCTAssertEqual(rig.writes(FakeBoardIdentity.uuid("BBBB")), before.writes[1])
    }

    // MARK: Coming back from a dropped link

    /// Lip sync ran on A alone while B scrolled text, both in scope. When A
    /// returns, only what A was playing comes back, and on A's boards: the
    /// scope as it is now does not decide.
    func testABoardComingBackRestoresItsActivityOnItsOwnBoardsOnly() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection(FakeBoardIdentity.uuid("AAAA")), b = rig.boards.connection(FakeBoardIdentity.uuid("BBBB"))
        try rig.boards.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        rig.scope.refresh()
        rig.text.text = "Rina"
        try await rig.scrollText(on: FakeBoardIdentity.uuid("BBBB"))
        // The sync follows A, as it does while A is the board the pages show.
        await rig.synchronize(a)
        rig.router.selectedTab = .lipSync
        // The person chose "only the boards already in this mode".
        await BoardOutputContext.$memberLimit.withValue([FakeBoardIdentity.uuid("AAAA")]) { await rig.lipSync.start(connection: a) }
        XCTAssertTrue(rig.lipSync.isRunning)
        XCTAssertEqual(b.output.source, .text)
        let streamID = try XCTUnwrap(rig.defaults.string(forKey: "lipSyncStreamID"))
        let scroll = b.output.session
        let sentToB = rig.writes(FakeBoardIdentity.uuid("BBBB"))

        rig.boards.drop(FakeBoardIdentity.uuid("AAAA"))
        await waitUntilTrue("lip sync never ended with its only board") { !rig.lipSync.isRunning }
        await rig.synchronize(a)
        let wire = await rig.boards.bringBack(FakeBoardIdentity.uuid("AAAA"))
        wire.rendererFields = ["outputMode": "lipsync", "outputStreamID": streamID, "playback": "idle"]
        await rig.synchronize(a)

        XCTAssertTrue(rig.lipSync.isRunning, "A got its lip sync back")
        XCTAssertEqual(a.output.source, .lipSync)
        XCTAssertEqual(b.output.source, .text, "B was not asked to join")
        XCTAssertEqual(b.output.session, scroll, "B's scroll kept its lease")
        XCTAssertEqual(rig.writes(FakeBoardIdentity.uuid("BBBB")), sentToB)
        rig.lipSync.stop()
    }

    /// A member that dropped and was given the stream again by its group is
    /// no longer interrupted: once the stream has ended, looking at that
    /// board must not start the microphone for it.
    func testAMemberTheGroupGaveTheStreamBackIsNotRestoredAfterTheStreamEnds() async throws {
        let rig = try await makeRig()
        let b = rig.boards.connection(FakeBoardIdentity.uuid("BBBB"))
        try rig.boards.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        rig.scope.refresh()
        rig.router.selectedTab = .lipSync
        await rig.lipSync.start(connection: rig.current)
        XCTAssertEqual(b.output.source, .lipSync)
        let streamID = try XCTUnwrap(rig.defaults.string(forKey: "lipSyncStreamID"))

        rig.boards.drop(FakeBoardIdentity.uuid("BBBB"))
        let wire = await rig.boards.bringBack(FakeBoardIdentity.uuid("BBBB"))
        await waitUntilTrue("the group never gave B the stream again") { b.output.source == .lipSync }
        rig.lipSync.stop()
        XCTAssertFalse(rig.lipSync.isRunning)
        let lease = b.output.session

        // The board still reports lip sync: stopping leaves it showing its last frame.
        wire.rendererFields = ["outputMode": "lipsync", "outputStreamID": streamID, "playback": "idle"]
        await rig.lookAndSync(at: FakeBoardIdentity.uuid("BBBB"))

        XCTAssertFalse(rig.lipSync.isRunning, "no microphone for a board that is not interrupted")
        XCTAssertEqual(b.output.session, lease, "and B is not taken again")
    }

    /// The person stopped lip sync while A was away: A has nothing to come
    /// back to, so looking at it must not reopen the microphone.
    func testABoardThatDroppedIsNotRestoredAfterTheStreamWasStopped() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection(FakeBoardIdentity.uuid("AAAA"))
        try rig.boards.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        rig.scope.refresh()
        rig.router.selectedTab = .lipSync
        await rig.lipSync.start(connection: a)
        let streamID = try XCTUnwrap(rig.defaults.string(forKey: "lipSyncStreamID"))

        rig.boards.drop(FakeBoardIdentity.uuid("AAAA"))
        rig.lipSync.stop()
        XCTAssertFalse(rig.lipSync.isRunning)
        let wire = await rig.boards.bringBack(FakeBoardIdentity.uuid("AAAA"))
        wire.rendererFields = ["outputMode": "lipsync", "outputStreamID": streamID, "playback": "idle"]
        await rig.synchronize(a)

        XCTAssertFalse(rig.lipSync.isRunning, "stopped by the person, so not started again")
    }

    /// Text sent to B took the lip sync's last board while A was away: A is
    /// not restored into a stream that no longer exists.
    func testABoardThatDroppedIsNotRestoredAfterOtherOutputTookTheStream() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection(FakeBoardIdentity.uuid("AAAA")), b = rig.boards.connection(FakeBoardIdentity.uuid("BBBB"))
        try rig.boards.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        rig.scope.refresh()
        rig.router.selectedTab = .lipSync
        await rig.lipSync.start(connection: a)
        let streamID = try XCTUnwrap(rig.defaults.string(forKey: "lipSyncStreamID"))

        rig.boards.drop(FakeBoardIdentity.uuid("AAAA"))
        rig.text.text = "Rina"
        await BoardOutputContext.$memberLimit.withValue([FakeBoardIdentity.uuid("BBBB")]) { await rig.text.send(connection: b) }
        XCTAssertFalse(rig.lipSync.isRunning)
        let wire = await rig.boards.bringBack(FakeBoardIdentity.uuid("AAAA"))
        wire.rendererFields = ["outputMode": "lipsync", "outputStreamID": streamID, "playback": "idle"]
        await rig.synchronize(a)

        XCTAssertFalse(rig.lipSync.isRunning, "taken by text, so not started again")
        XCTAssertEqual(b.output.source, .text)
    }

    // MARK: Things running while the pages look elsewhere

    /// The synced cycle runs on A and B. Looking at other boards, choosing
    /// another target and switching tabs end nothing: the cycle goes on and
    /// both boards keep their lease.
    func testASyncedCycleRunsOnThroughEveryScopeAndTabChange() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection(FakeBoardIdentity.uuid("AAAA")), b = rig.boards.connection(FakeBoardIdentity.uuid("BBBB"))
        try rig.boards.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        rig.scope.refresh()
        try rig.mount(Pages())
        await rig.settle()
        // After the mounted wiring has synchronized: that loads the board's
        // own face library over whatever was set before.
        rig.faceLibrary.faceDocument = FaceDocument(faces: [
            SavedFace(id: "x", name: "X", type: .custom, frameBytes: ledFrame(1).bytes.map(Int.init), order: 1),
        ])
        XCTAssertTrue(rig.cycle.start(by: .user, around: a))
        await waitUntilTrue("the cycle never reached both boards") {
            rig.boards.frames(FakeBoardIdentity.uuid("AAAA")).count >= 2 && rig.boards.frames(FakeBoardIdentity.uuid("BBBB")).count >= 1
        }
        let before = snapshot(rig)
        XCTAssertEqual(a.output.source, .automatic)
        XCTAssertEqual(b.output.source, .automatic)

        for tab in [AppTab.text, .lipSync, .presetLive, .control] {
            rig.router.selectedTab = tab
            await rig.lookAndSync(at: FakeBoardIdentity.uuid("BBBB"))
            rig.boards.selection.target = .single
            await rig.lookAndSync(at: FakeBoardIdentity.uuid("AAAA"))
            rig.look(at: FakeBoardIdentity.uuid("BBBB"))
            await rig.settle()
            XCTAssertEqual(snapshot(rig), before, "\(tab): the cycle's boards were touched")
            XCTAssertTrue(rig.cycle.isRunning, "\(tab): the cycle ended")
            XCTAssertEqual(a.output.source, .automatic, "\(tab)")
            XCTAssertEqual(b.output.source, .automatic, "\(tab)")
            try rig.boards.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
            await rig.settle()
            XCTAssertTrue(rig.cycle.isRunning, "\(tab): targeting the group again ended the cycle")
        }
        rig.cycle.stop()
    }

    /// Lip sync runs on A. Switching tabs, looking at B and choosing other
    /// targets end nothing: the microphone and A's lease stay.
    func testLipSyncKeepsRunningAcrossTabSwitchesAndScopeChanges() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection(FakeBoardIdentity.uuid("AAAA"))
        try rig.mount(Pages())
        rig.router.selectedTab = .lipSync
        await rig.settle()
        await rig.lipSync.start(connection: a)
        XCTAssertTrue(rig.lipSync.isRunning)
        await rig.settle()
        // Lip sync streams frames to A itself; what must not change is the
        // lease, every command A is sent, and anything B is sent at all.
        func state() -> (leases: [UUID?], aCommands: [String], b: [String], activities: Set<UUID>) {
            (rig.leases([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")]), rig.writes(FakeBoardIdentity.uuid("AAAA")).filter { $0 != "SET_FRAME" }, rig.writes(FakeBoardIdentity.uuid("BBBB")),
             Set(rig.boards.sessions.arbiter.activities.map(\.id)))
        }
        let before = state()

        func assertUnchanged(_ message: String) {
            let now = state()
            XCTAssertEqual(now.leases, before.leases, message)
            XCTAssertEqual(now.aCommands, before.aCommands, message)
            XCTAssertEqual(now.b, before.b, message)
            XCTAssertEqual(now.activities, before.activities, message)
            XCTAssertTrue(rig.lipSync.isRunning, "\(message): lip sync stopped")
        }
        for tab in [AppTab.control, .text, .presetLive, .lipSync, .control] {
            rig.router.selectedTab = tab
            await rig.settle()
            assertUnchanged("switched to \(tab)")
        }
        await rig.lookAndSync(at: FakeBoardIdentity.uuid("BBBB"))
        rig.router.selectedTab = .text
        await rig.settle()
        assertUnchanged("looked at B")
        XCTAssertEqual(a.output.source, .lipSync)
        rig.lipSync.stop()
    }

    /// A video and a performance each hold A's output (the board output a
    /// started playback holds). The pages' tabs and scope move through the
    /// app's own `BoardSyncWiring` and nothing is sent or taken: the lease
    /// stays, A is sent nothing, B is touched by nothing.
    func testAVideoAndAPerformanceHoldingABoardKeepItAcrossTabAndScopeChanges() async throws {
        for kind in ["video", "performance"] {
            let rig = try await makeRig()
            let a = rig.boards.connection(FakeBoardIdentity.uuid("AAAA"))
            try rig.mount(Pages())
            await rig.settle()
            if kind == "video" {
                rig.video.beginBoardOutputForTesting(connection: a)
            } else {
                rig.performance.beginBoardOutputForTesting(connection: a)
            }
            await rig.settle()
            let before = snapshot(rig)
            let lease = a.output.session
            XCTAssertEqual(a.output.source, kind == "video" ? .video : .performance, kind)

            for tab in [AppTab.text, .lipSync, .presetLive, .control] {
                rig.router.selectedTab = tab
                await rig.settle()
                XCTAssertEqual(snapshot(rig), before, "\(kind): switched to \(tab)")
            }
            // The scope moves through the wiring mounted with the pages.
            rig.look(at: FakeBoardIdentity.uuid("BBBB"))
            await rig.settle()
            XCTAssertEqual(snapshot(rig), before, "\(kind): looked at B")
            try rig.boards.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
            await rig.settle()
            XCTAssertEqual(snapshot(rig), before, "\(kind): targeted the group")
            rig.boards.selection.target = .single
            rig.look(at: FakeBoardIdentity.uuid("AAAA"))
            await rig.settle()
            XCTAssertEqual(snapshot(rig), before, "\(kind): back to A")
            XCTAssertEqual(a.output.session, lease, "\(kind): A's lease changed hands")
            XCTAssertEqual(a.output.source, kind == "video" ? .video : .performance, kind)
            rig.unmount()
            self.rig = nil
        }
    }

    // MARK: Looking at another board while an upload runs

    func testLookingAtAnotherBoardKeepsAnUploadToThisOneGoing() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection(FakeBoardIdentity.uuid("AAAA"))
        rig.boards.transport(FakeBoardIdentity.uuid("AAAA")).holdsBlobBegin = true
        rig.text.text = "Rina"
        let upload = Task { await rig.text.send(connection: a) }
        await waitUntilTrue("the upload never reached A") { rig.boards.transport(FakeBoardIdentity.uuid("AAAA")).blobBeginHeldCount == 1 }
        XCTAssertTrue(rig.text.isUploading)

        await rig.lookAndSync(at: FakeBoardIdentity.uuid("BBBB"))
        await rig.lookAndSync(at: FakeBoardIdentity.uuid("AAAA"))
        await rig.lookAndSync(at: FakeBoardIdentity.uuid("BBBB"))
        await rig.settle()
        XCTAssertTrue(rig.text.isUploading, "looking at B did not cancel the upload to A")

        rig.boards.transport(FakeBoardIdentity.uuid("AAAA")).releaseBlobBegin()
        await upload.value
        rig.text.suspendPreviewLoop()
        XCTAssertNotNil(rig.text.boundTimelineId, "the upload to A finished and is bound")
        XCTAssertEqual(a.output.source, .text)
    }

    /// Coming back to the text page while the pages look at a board that
    /// has said nothing yet is not a reason to give up the upload to the
    /// board that was left: its link is intact and it gets its end marker,
    /// not an abort.
    func testTheTextPageAppearingOverABoardWithNoStatusKeepsTheUploadToTheBoardLeft() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection(FakeBoardIdentity.uuid("AAAA"))
        let silent = rig.boards.sessions.session(for: "ble:\(UUID().uuidString)", name: FakeBoardIdentity.uuid("CCCC"))
        XCTAssertNil(silent.connection.status)
        try rig.mount(Pages())
        rig.router.selectedTab = .text
        await rig.settle()
        let wire = rig.boards.transport(FakeBoardIdentity.uuid("AAAA"))
        wire.holdsBlobBegin = true
        rig.text.text = "Rina"
        let upload = Task { await rig.text.send(connection: a) }
        await waitUntilTrue("the upload never reached A") { wire.blobBeginHeldCount == 1 }

        rig.boards.sessions.select(silent)
        rig.scope.refresh()
        rig.router.selectedTab = .control
        await rig.settle()
        rig.router.selectedTab = .text
        await rig.settle()
        XCTAssertTrue(rig.text.isUploading, "the page appearing over C cancelled the upload to A")

        wire.releaseBlobBegin()
        await upload.value
        rig.text.suspendPreviewLoop()
        XCTAssertEqual(wire.blobAbortCount, 0)
        XCTAssertGreaterThan(wire.blobEndCount, 0)
        XCTAssertEqual(wire.blobEndCount, wire.blobBeginCount, "every upload that began was finished")
        XCTAssertEqual(a.output.source, .text)
    }

    // MARK: The scope is read whole

    func testTheScopeKeepsEveryBoardWhenReadInsideANarrowedAction() async throws {
        let rig = try await makeRig()
        try rig.boards.target([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")], mode: .mirror)
        rig.scope.refresh()
        XCTAssertEqual(rig.scope.boards.count, 2)

        BoardOutputContext.$memberLimit.withValue([FakeBoardIdentity.uuid("AAAA")]) { rig.scope.refresh() }

        XCTAssertEqual(rig.scope.boards.count, 2, "what the pages show is not narrowed by an action in progress")
    }

    func testPageRelationFollowsTheBoardsNotThePagesModels() async throws {
        let rig = try await makeRig()
        // A shows a face, B cycles by itself: both are the face page's own.
        XCTAssertEqual(rig.scope.relation(for: .control).summary, .allOwn)
        XCTAssertNil(rig.scope.switchTitle(for: .control))
        // Every other page would have to switch A's mode, and says so.
        for page in [ContentPage.text, .lipSync, .performance, .video] {
            let relation = rig.scope.relation(for: page)
            XCTAssertEqual(relation.summary, .allOther, "\(page)")
            XCTAssertEqual(relation.boards.map(\.relation), [.other(.manualFace)], "\(page)")
            XCTAssertNotNil(rig.scope.switchTitle(for: page), "\(page)")
        }
        rig.look(at: FakeBoardIdentity.uuid("BBBB"))
        XCTAssertEqual(rig.scope.relation(for: .text).boards.map(\.relation), [.other(.auto)])
    }
}
