import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// Step 6a of the global multi-board design: a page looking at a board in
/// another mode shows that, and its explicit action reaches the board only
/// after the mode-switch confirmation (table 3.4 rows 26, 27 and 29).
///
/// This is the scenario of the step's UI test, run against fake boards so
/// that "nothing was written" is read off the wire: the text page switched
/// to a board that is showing a face.
@MainActor
final class ModeSwitchConfirmationTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    /// Boards showing a face this app sent them, the first one current.
    private func makeRig(_ ids: [String]) async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ids {
            await rig.boards.connect(id)
            try await rig.boards.connection(id).sendManualFrame(ledFrame(3), reason: "test")
        }
        rig.look(at: ids[0])
        rig.text.text = "Rina"
        return rig
    }

    /// What the text page's send button and its state card's button run.
    private func sendText(_ rig: PageRig, onSent: @escaping @MainActor () -> Void = {}) {
        let connection = rig.current
        rig.confirmations.request(.sendText) {
            Task {
                await rig.text.send(connection: connection)
                onSent()
            }
        }
    }

    // MARK: Row 26

    func testTextPageOnABoardShowingAFaceSendsOnlyAfterTheConfirmation() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        // Text scrolls on A; the pages then switch to B, which shows a face.
        try await rig.scrollText(on: "AAAA")
        rig.look(at: "BBBB")
        await rig.settle()
        let before = ["AAAA", "BBBB"].map(rig.writes)

        // The state card is up: B is in another mode, and the button says so.
        let relation = rig.scope.relation(for: .text)
        XCTAssertEqual(relation.boards.map(\.relation), [.other(.manualFace)])
        XCTAssertEqual(rig.scope.switchTitle(for: .text), ModeSwitchText.switchTitle(.text, asks: true))
        XCTAssertTrue(rig.scope.switchTitle(for: .text)?.hasSuffix("…") == true, "a confirmation follows")
        XCTAssertEqual(["AAAA", "BBBB"].map(rig.writes), before, "looking at B wrote nothing")

        // Tapping asks, and still writes nothing.
        var sent = false
        sendText(rig) { sent = true }
        let pending = try XCTUnwrap(rig.confirmations.pending)
        XCTAssertTrue(pending.title.contains("BBBB"), pending.title)
        XCTAssertTrue(pending.message.contains(ModeSwitchText.activity(.manualFace)), pending.message)
        XCTAssertNil(pending.onlyOthersTitle)
        await rig.settle()
        XCTAssertEqual(["AAAA", "BBBB"].map(rig.writes), before)

        // Cancelled: nothing is written.
        rig.confirmations.cancel()
        await rig.settle()
        XCTAssertNil(rig.confirmations.pending)
        XCTAssertFalse(sent)
        XCTAssertEqual(["AAAA", "BBBB"].map(rig.writes), before)
        XCTAssertEqual(rig.boards.connection("BBBB").output.source, .manual, "B still shows its face")

        // Confirmed: B scrolls the text; A's scroll is not touched.
        sendText(rig) { sent = true }
        rig.confirmations.confirm(.proceed)
        await waitUntilTrue("the confirmed send never finished") { sent }
        XCTAssertEqual(rig.boards.connection("BBBB").output.source, .text)
        XCTAssertGreaterThan(rig.boards.transport("BBBB").blobBeginCount, 0, "the text was uploaded to B")
        XCTAssertEqual(rig.writes("AAAA"), before[0])
        XCTAssertEqual(rig.boards.connection("AAAA").output.source, .text)
    }

    func testWithOneConnectedBoardTheLabelledButtonIsTheConfirmation() async throws {
        let rig = try await makeRig(["AAAA"])
        XCTAssertEqual(rig.scope.relation(for: .text).boards.map(\.relation), [.other(.manualFace)])
        XCTAssertEqual(rig.scope.switchTitle(for: .text), ModeSwitchText.switchTitle(.text, asks: false),
                       "the state card and the labelled switch are still shown")
        XCTAssertFalse(rig.scope.switchTitle(for: .text)?.hasSuffix("…") == true, "no dialog follows")

        var sent = false
        sendText(rig) { sent = true }
        XCTAssertNil(rig.confirmations.pending, "one connected board: no dialog")
        await waitUntilTrue("the send never finished") { sent }
        XCTAssertEqual(rig.current.output.source, .text)
    }

    func testTwoSavedBoardsWithOneConnectedSwitchWithoutAsking() async throws {
        let rig = try await makeRig(["AAAA"])
        rig.knownBoards.upsert(KnownBoard(id: "b.local", name: "B", preferredTransport: "wifi", lastHost: "b.local"))
        XCTAssertEqual(rig.scope.connectedBoardCount, 1)
        XCTAssertEqual(rig.scope.switchTitle(for: .text), ModeSwitchText.switchTitle(.text, asks: false))
        XCTAssertFalse(rig.scope.switchTitle(for: .text)?.hasSuffix("…") == true)
        var sent = false
        sendText(rig) { sent = true }
        XCTAssertNil(rig.confirmations.pending, "a saved board that is not connected asks nothing")
        await waitUntilTrue("the send never finished") { sent }
        XCTAssertEqual(rig.current.output.source, .text)
    }

    func testASecondBoardThatDisconnectedNoLongerBringsTheQuestion() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        XCTAssertEqual(rig.scope.connectedBoardCount, 2)
        rig.boards.connection("BBBB").disconnect()
        await rig.settle()
        rig.look(at: "AAAA")
        XCTAssertEqual(rig.scope.connectedBoardCount, 1)
        var sent = false
        sendText(rig) { sent = true }
        XCTAssertNil(rig.confirmations.pending)
        await waitUntilTrue("the send never finished") { sent }
        XCTAssertEqual(rig.current.output.source, .text)
    }

    func testBoardAlreadyInThePagesModeIsSentToAtOnce() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        try await rig.scrollText(on: "AAAA")
        XCTAssertEqual(rig.scope.relation(for: .text).summary, .allOwn)
        XCTAssertNil(rig.scope.switchTitle(for: .text))

        var sent = false
        sendText(rig) { sent = true }
        XCTAssertNil(rig.confirmations.pending)
        await waitUntilTrue("the resend never finished") { sent }

        // Within the face group nothing is asked either: a face over a face.
        rig.look(at: "BBBB")
        var shown = false
        rig.confirmations.request(.showFace) { shown = true }
        XCTAssertTrue(shown)
        XCTAssertNil(rig.confirmations.pending)
    }

    // MARK: Stitch protection (B1, B4)

    /// A and B play one stitch; the pages then look at A alone.
    private func makePlayingStitch() async throws -> (rig: PageRig, group: BoardGroup) {
        let rig = try await makeRig(["AAAA", "BBBB"])
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        try await rig.boards.coordinator.play(group: group, text: "AB", fps: 10, loop: true)
        rig.boards.selection.target = .single
        rig.look(at: "AAAA")
        rig.scope.refresh()
        return (rig, group)
    }

    /// B4: one connected board that plays another device's timeline still asks.
    func testOneConnectedBoardOnAnotherDevicesTimelineStillAsks() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        let before = rig.writes("AAAA")
        rig.boards.transport("AAAA").rendererFields = [
            "firmwareScrollActive": true, "groupTimed": true, "scrollTimelineId": "T", "scrollFrameCount": 40,
        ]
        _ = try await rig.boards.connection("AAAA").getStatus()
        rig.look(at: "AAAA")
        rig.text.text = "Rina"
        XCTAssertEqual(rig.scope.connectedBoardCount, 1)
        XCTAssertEqual(rig.scope.boards.map(\.mode), [.observedTimeline])
        XCTAssertTrue(rig.scope.switchTitle(for: .text)?.hasSuffix("…") == true, "a dialog follows the button")

        var sent = false
        sendText(rig) { sent = true }
        let pending = try XCTUnwrap(rig.confirmations.pending, "taking over another device's run asks even with one board")
        XCTAssertNil(pending.leaveTitle)
        XCTAssertFalse(pending.stopsStitch)
        XCTAssertFalse(sent)
        rig.confirmations.cancel()
        XCTAssertEqual(rig.writes("AAAA"), before, "declined: nothing was written")
    }

    /// D-h: the blue banner on 文字 carries a takeover button, and the question
    /// it opens is the presenter's: nothing is sent before the person confirms.
    func testTheTextBannerOffersATakeoverThatAsksThroughThePresenter() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.boards.transport("AAAA").rendererFields = [
            "firmwareScrollActive": true, "groupTimed": true, "scrollTimelineId": "T", "scrollFrameCount": 40,
        ]
        _ = try await rig.boards.connection("AAAA").getStatus()
        rig.look(at: "AAAA")
        rig.scope.refresh()
        XCTAssertEqual(rig.scope.banner(for: .text).tone, .lockedByOtherDevice)
        BoardStatusProbe.reset()
        try rig.mount(List { BoardStateCard(page: .text, action: {}) })
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("takeOverButton"), 1, "the blue banner has no way to take over")

        let before = rig.writes("AAAA")
        var tookOver = false
        rig.confirmations.requestTakeOver(boards: [FakeBoardIdentity.uuid("AAAA")]) { tookOver = true }
        let pending = try XCTUnwrap(rig.confirmations.pending)
        XCTAssertEqual(pending.title, String(localized: "接管这块面板的滚动？"))
        XCTAssertFalse(pending.proceedIsSafeDefault, "Return must not take over")
        XCTAssertFalse(tookOver)
        XCTAssertEqual(rig.writes("AAAA"), before, "nothing is sent before the answer")
        rig.confirmations.confirm(.proceed)
        XCTAssertTrue(tookOver)
        XCTAssertNil(rig.confirmations.pending)
    }

    /// B1: a stitch member asked to leave offers "only this board leaves"
    /// first, then "stop the whole stitch". Leaving writes to that board only.
    func testStitchMemberLeavesAloneAndTheOthersKeepPlaying() async throws {
        let (rig, _) = try await makePlayingStitch()
        XCTAssertEqual(rig.scope.boards.map(\.mode), [.stitched(slot: 0, phase: .playing)])
        XCTAssertTrue(rig.scope.switchTitle(for: .text)?.hasSuffix("…") == true)
        let writesB = rig.writes("BBBB")

        var sent = false
        sendText(rig) { sent = true }
        let pending = try XCTUnwrap(rig.confirmations.pending, "one connected view of a stitch member asks")
        XCTAssertEqual(pending.leaveTitle, String(localized: "仅此面板离开"))
        XCTAssertTrue(pending.stopsStitch)
        rig.confirmations.cancel()
        XCTAssertFalse(sent)
        XCTAssertTrue(rig.boards.coordinator.isPlaying, "cancelled: the stitch plays on")

        sent = false
        sendText(rig) { sent = true }
        rig.confirmations.confirm(.onlyTheseBoardsLeave)
        await waitUntilTrue("the text never reached A") { sent }
        XCTAssertEqual(rig.boards.connection("AAAA").output.source, .text)
        XCTAssertEqual(rig.boards.connection("BBBB").output.source, .group, "B still holds its half")
        XCTAssertEqual(rig.writes("BBBB"), writesB, "B was sent nothing")
        XCTAssertTrue(rig.boards.coordinator.isPlaying)
    }

    /// B1: after "only this board leaves", the board's own row offers the
    /// one-tap rejoin, though the target is that single board.
    func testLeavingBoardOffersRejoinForASingleBoardTarget() async throws {
        let (rig, _) = try await makePlayingStitch()
        XCTAssertNil(rig.boards.coordinator.joinOffer(boardID: FakeBoardIdentity.uuid("AAAA")), "A plays in the stitch")
        var sent = false
        sendText(rig) { sent = true }
        rig.confirmations.confirm(.onlyTheseBoardsLeave)
        await waitUntilTrue("the text never reached A") { sent }
        rig.scope.refresh()
        XCTAssertEqual(rig.boards.coordinator.joinOffer(boardID: FakeBoardIdentity.uuid("AAAA")), .rejoin)
        XCTAssertNil(rig.boards.coordinator.joinOffer(boardID: FakeBoardIdentity.uuid("BBBB")), "B plays on")
    }

    /// B1: the rejoin button is on screen in the leaving board's own row.
    func testRejoinButtonShowsInTheSingleBoardRowAfterLeaving() async throws {
        let (rig, _) = try await makePlayingStitch()
        var sent = false
        sendText(rig) { sent = true }
        rig.confirmations.confirm(.onlyTheseBoardsLeave)
        await waitUntilTrue("the text never reached A") { sent }
        rig.scope.refresh()
        BoardStatusProbe.reset()
        try rig.mount(List { BoardModeLine(page: .text) })
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 1)
        XCTAssertEqual(BoardStatusProbe.count("joinButton"), 1)
    }

    /// B1/A5: with a member already gone and two boards connected, text to the
    /// whole stitch still asks (the gone member switches mode), and the button
    /// does not promise "leave the stitch" since nobody is left to play on.
    func testWholeStitchTargetWithAMemberGoneStillAsks() async throws {
        let (rig, group) = try await makePlayingStitch()
        var sent = false
        sendText(rig) { sent = true }
        rig.confirmations.confirm(.onlyTheseBoardsLeave)
        await waitUntilTrue("the text never reached A") { sent }
        rig.boards.selection.target = .group(group.id)
        rig.scope.refresh()
        XCTAssertEqual(rig.scope.boards.count, 2)
        XCTAssertFalse(rig.scope.holdsPartOfAStitch)
        guard case .confirm(let conflict) = OutputArbitration.decide(
            .content(.text, boards: ["AAAA", "BBBB"].map(FakeBoardIdentity.uuid)), by: .user, in: rig.scope.arbitrationContext()) else {
            return XCTFail("a member that left was taken back without a question")
        }
        XCTAssertFalse(conflict.options.contains(.onlyTheseBoardsLeave))
        // What confirming does is a restart of the whole stitch, and the
        // dialog says so: it names the board that left, not "leave" (D-k).
        // As in the real case, the board that left scrolls this app's own text.
        rig.boards.transport("AAAA").rendererFields = [
            "firmwareScrollActive": true, "scrollTimelineId": "MINE", "scrollFrameCount": 40,
        ]
        _ = try await rig.boards.connection("AAAA").getStatus()
        rig.scope.refresh()
        sendText(rig) { }
        let pending = try XCTUnwrap(rig.confirmations.pending)
        XCTAssertEqual(pending.title, String(localized: "重新开始拼接？"))
        XCTAssertFalse(pending.message.contains("BBBB"), pending.message)
        XCTAssertEqual(pending.proceedTitle, String(localized: "重新开始拼接"))
        XCTAssertTrue(pending.message.contains("AAAA"), pending.message)
        XCTAssertNil(pending.leaveTitle)
        rig.confirmations.cancel()
        // A single member in view still leaves with a question.
        rig.boards.selection.target = .single
        rig.look(at: "BBBB")
        rig.scope.refresh()
        XCTAssertTrue(rig.scope.holdsPartOfAStitch)
    }

    /// B4 / D-j: a board another device now drives, running or paused, is
    /// still offered its way back, but the row asks before taking it.
    func testBoardOnAnotherDevicesTimelineAsksBeforeItIsRejoined() async throws {
        let (rig, _) = try await makePlayingStitch()
        var sent = false
        sendText(rig) { sent = true }
        rig.confirmations.confirm(.onlyTheseBoardsLeave)
        await waitUntilTrue("the text never reached A") { sent }
        XCTAssertEqual(rig.boards.coordinator.joinOffer(boardID: FakeBoardIdentity.uuid("AAAA")), .rejoin)
        rig.boards.transport("AAAA").rendererFields = [
            "firmwareScrollActive": true, "groupTimed": true, "scrollTimelineId": "OTHER", "scrollFrameCount": 40,
        ]
        _ = try await rig.boards.connection("AAAA").getStatus()
        XCTAssertEqual(rig.boards.coordinator.joinOffer(boardID: FakeBoardIdentity.uuid("AAAA")), .rejoin)
        XCTAssertTrue(rig.boards.coordinator.joinTakesOverAnotherDevice(boardID: FakeBoardIdentity.uuid("AAAA")))
        // A pause drops the firmware's group timing; it is another device's still.
        rig.boards.transport("AAAA").rendererFields = [
            "firmwareScrollActive": false, "firmwareScrollPaused": true, "groupTimed": false,
            "scrollTimelineId": "OTHER", "scrollFrameCount": 40,
        ]
        _ = try await rig.boards.connection("AAAA").getStatus()
        XCTAssertTrue(rig.boards.coordinator.joinTakesOverAnotherDevice(boardID: FakeBoardIdentity.uuid("AAAA")), "paused, not group-timed")
        // Its own timeline, and a stale id on an idle scroll, take nothing.
        rig.boards.transport("AAAA").rendererFields = [
            "firmwareScrollActive": false, "firmwareScrollPaused": false, "scrollTimelineId": "OTHER",
        ]
        _ = try await rig.boards.connection("AAAA").getStatus()
        XCTAssertFalse(rig.boards.coordinator.joinTakesOverAnotherDevice(boardID: FakeBoardIdentity.uuid("AAAA")))
        // The text this app itself sent after "only this board leaves" is its own.
        let key = "textOwnedTimelineIDs"
        let saved = UserDefaults.standard.stringArray(forKey: key)
        UserDefaults.standard.set((saved ?? []) + ["MINE"], forKey: key)
        defer { UserDefaults.standard.set(saved, forKey: key) }
        rig.boards.transport("AAAA").rendererFields = [
            "firmwareScrollActive": true, "scrollTimelineId": "MINE", "scrollFrameCount": 40,
        ]
        _ = try await rig.boards.connection("AAAA").getStatus()
        XCTAssertFalse(rig.boards.coordinator.joinTakesOverAnotherDevice(boardID: FakeBoardIdentity.uuid("AAAA")),
                       "the board scrolls this app's own text: one tap rejoins")
        rig.boards.transport("AAAA").rendererFields = [
            "firmwareScrollActive": false, "firmwareScrollPaused": false, "scrollTimelineId": "OTHER",
        ]
        _ = try await rig.boards.connection("AAAA").getStatus()
        // The question the row asks, through the one presenter.
        var joined = false
        rig.confirmations.requestJoinOverAnotherDevice(boardID: FakeBoardIdentity.uuid("AAAA")) { joined = true }
        XCTAssertNotNil(rig.confirmations.pending)
        XCTAssertFalse(joined)
        rig.confirmations.cancel()
        XCTAssertFalse(joined)
    }

    func testStoppingTheWholeStitchStopsBothBoardsThenSends() async throws {
        let (rig, _) = try await makePlayingStitch()
        var sent = false
        sendText(rig) { sent = true }
        XCTAssertNotNil(rig.confirmations.pending)
        rig.confirmations.confirm(.proceed)
        await waitUntilTrue("the text never reached A after the stop") { sent }
        XCTAssertFalse(rig.boards.coordinator.isPlaying)
        XCTAssertTrue(rig.boards.transport("AAAA").receivedCmdNames.contains("stop_scroll"))
        XCTAssertTrue(rig.boards.transport("BBBB").receivedCmdNames.contains("stop_scroll"))
        XCTAssertEqual(rig.boards.connection("AAAA").output.source, .text)
    }

    func testRequestCoveringTheWholeStitchOffersNoLeaveOption() async throws {
        let (rig, group) = try await makePlayingStitch()
        rig.boards.selection.target = .group(group.id)
        rig.scope.refresh()
        // Resending the stitch's own text is its playback (no question); a face is not.
        rig.confirmations.request(.showFace) {}
        let pending = try XCTUnwrap(rig.confirmations.pending)
        XCTAssertNil(pending.leaveTitle, "nobody would be left to go on playing")
        XCTAssertTrue(pending.stopsStitch)
    }

    // MARK: Row 27

    func testMixedScopeCanSendOnlyToTheBoardsAlreadyInTheMode() async throws {
        let rig = try await makeRig(["AAAA", "BBBB", "CCCC"])
        // B scrolls text; A and C show faces. All three are in scope.
        try await rig.scrollText(on: "BBBB")
        try rig.boards.target(["AAAA", "BBBB", "CCCC"], mode: .mirror)
        rig.scope.refresh()
        XCTAssertEqual(rig.scope.relation(for: .control).summary, .mixed)
        let before = ["AAAA", "BBBB", "CCCC"].map { rig.boards.frames($0).count }

        func showFace() {
            let connection = rig.current
            rig.confirmations.request(.showFace) {
                Task { try? await connection.sendFaceInScope(ledFrame(9), reason: "test") }
            }
        }
        showFace()
        let pending = try XCTUnwrap(rig.confirmations.pending)
        XCTAssertTrue(pending.title.contains("BBBB"), "only B would leave its mode: \(pending.title)")
        XCTAssertNotNil(pending.onlyOthersTitle)

        // Only the boards already showing faces: B keeps scrolling.
        rig.confirmations.confirm(.onlyOtherBoards)
        await waitUntilTrue("the face never reached A and C") {
            rig.boards.frames("AAAA").count == before[0] + 1 && rig.boards.frames("CCCC").count == before[2] + 1
        }
        await rig.settle()
        XCTAssertEqual(rig.boards.frames("BBBB").count, before[1])
        XCTAssertEqual(rig.boards.connection("BBBB").output.source, .text)

        // All of them: B is switched too.
        showFace()
        rig.confirmations.confirm(.proceed)
        await waitUntilTrue("the face never reached B") { rig.boards.frames("BBBB").count == before[1] + 1 }
        XCTAssertEqual(rig.boards.connection("BBBB").output.source, .manual)
    }

    /// M21, through the face library's own apply: A's library holds a face,
    /// B scrolls text. "Only the boards already showing faces" shows the face
    /// on A and leaves B's scroll, its lease and its wire alone; an id from
    /// A's library never reaches B.
    func testApplyingABoardLibraryFaceOverAMixedScopeCanLeaveTheOtherBoardAlone() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        try await rig.scrollText(on: "BBBB")
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.scope.refresh()
        let a = rig.current, b = rig.boards.connection("BBBB")
        let face = SavedFace(id: "a-only", name: "F", type: .custom, frameBytes: ledFrame(5).bytes.map(Int.init), order: 1)
        rig.faceLibrary.setBoardLibraryForTesting(FaceDocument(faces: [face]), connection: a)
        let writesA = rig.writes("AAAA")
        let writesB = rig.writes("BBBB")
        let leaseB = b.output.session

        rig.confirmations.request(.showFace) {
            Task { await rig.faceLibrary.apply(face, from: .board, connection: a) }
        }
        let pending = try XCTUnwrap(rig.confirmations.pending, "applying over a scrolling board asks")
        XCTAssertNotNil(pending.onlyOthersTitle)
        XCTAssertEqual(rig.writes("BBBB"), writesB, "nothing is sent before the answer")

        rig.confirmations.confirm(.onlyOtherBoards)
        // Alone on A, the face goes by its id in A's own library.
        await waitUntilTrue("the face never reached A") { rig.writes("AAAA").count > writesA.count }
        await rig.settle()
        XCTAssertEqual(rig.boards.transport("AAAA").receivedCmdNames.last, "apply_saved_face")
        XCTAssertEqual(rig.writes("BBBB"), writesB, "B was sent nothing")
        XCTAssertEqual(b.output.session, leaseB)
        XCTAssertEqual(b.output.source, .text)
    }

    /// Turning 即时预览 on is one stream to every board of the scope: it
    /// cannot go to part of it, so no narrowing is offered, and confirming
    /// shows the draft on all of them.
    func testTurningOnLivePreviewOverAMixedScopeOffersNoNarrowing() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        try await rig.scrollText(on: "BBBB")
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.scope.refresh()
        let a = rig.current
        rig.editor.livePreview = false
        let before = ["AAAA", "BBBB"].map { rig.boards.frames($0).count }

        rig.editor.requestLivePreview(true, connection: a, confirmations: rig.confirmations)
        let pending = try XCTUnwrap(rig.confirmations.pending)
        XCTAssertNil(pending.onlyOthersTitle, "a live stream cannot be limited to some of the boards")

        rig.confirmations.confirm(.proceed)
        await waitUntilTrue("the draft never reached both boards") {
            rig.boards.frames("AAAA").count == before[0] + 1 && rig.boards.frames("BBBB").count == before[1] + 1
        }
        XCTAssertEqual(rig.boards.connection("BBBB").output.source, .manual)
    }

    // MARK: The confirmation's lifetime

    func testOnlyOneConfirmationIsPendingAndALateAnswerIsDecidedAgain() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        var sent = 0
        sendText(rig) { sent += 1 }
        let first = try XCTUnwrap(rig.confirmations.pending)

        // A second request that would ask too is dropped while the first waits.
        var second = false
        rig.confirmations.request(.startLipSync) { second = true }
        XCTAssertEqual(rig.confirmations.pending?.id, first.id)
        XCTAssertFalse(second)

        // The pages moved to another board before the answer: nothing is
        // carried out, and the person is told to try again.
        let before = ["AAAA", "BBBB"].map(rig.writes)
        rig.look(at: "BBBB")
        rig.confirmations.confirm(.proceed)
        await rig.settle()
        XCTAssertNil(rig.confirmations.pending)
        XCTAssertNotNil(rig.confirmations.notice)
        XCTAssertEqual(sent, 0)
        XCTAssertEqual(["AAAA", "BBBB"].map(rig.writes), before)
    }

    func testConflictThatWentAwayBeforeTheAnswerIsSimplyCarriedOut() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        var sent = false
        sendText(rig) { sent = true }
        XCTAssertNotNil(rig.confirmations.pending)
        // Meanwhile the board started scrolling by other means.
        try await rig.scrollText(on: "AAAA")

        rig.confirmations.confirm(.proceed)
        await waitUntilTrue("the send was not carried out") { sent }
        XCTAssertNil(rig.confirmations.notice)
    }

    // MARK: Row 29 and the other pages

    /// Every page's explicit action over a board in another mode asks, and
    /// declining leaves the board alone: no microphone, no playback, no frame.
    func testEveryPagesActionAsksBeforeSwitchingABoardsMode() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        // A scrolls text, so it is in no other page's mode.
        try await rig.scrollText(on: "AAAA")
        let before = ["AAAA", "BBBB"].map(rig.writes)
        let lease = rig.current.output.session

        // The requests the pages' buttons make, not copies of them: a page
        // that stops asking is a case that stops being listed here.
        // A scrolls text, so sending text is no mode switch for it; that
        // request is the one `testTextPageOnABoardShowingAFace...` runs.
        for action in PageAction.allCases where action != .sendText {
            XCTAssertNotNil(rig.scope.switchTitle(for: action.page), "\(action)")
            var ran = false
            rig.confirmations.request(action) { ran = true }
            XCTAssertNotNil(rig.confirmations.pending, "\(action) must ask")
            rig.confirmations.cancel()
            XCTAssertFalse(ran, "\(action)")
        }
        // The two requests the models make themselves.
        for (content, page) in [(OutputArbitration.Content.liveStream, ContentPage.control), (.auto, .control)] {
            var ran = false
            rig.confirmations.perform(content, on: page) { ran = true }
            XCTAssertNotNil(rig.confirmations.pending, "\(content) on \(page) must ask")
            rig.confirmations.cancel()
            XCTAssertFalse(ran, "\(content) on \(page)")
        }
        await rig.settle()
        XCTAssertEqual(["AAAA", "BBBB"].map(rig.writes), before)
        XCTAssertEqual(rig.current.output.session, lease)
        XCTAssertFalse(rig.lipSync.isRunning)
    }

    func testLipSyncStartsOnABoardInAnotherModeOnlyAfterTheConfirmation() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        let connection = rig.current
        func start() {
            rig.confirmations.request(.startLipSync) {
                Task { await rig.lipSync.start(connection: connection) }
            }
        }
        start()
        XCTAssertNotNil(rig.confirmations.pending)
        await rig.settle()
        XCTAssertFalse(rig.lipSync.isRunning, "the microphone stays closed while the question is open")
        XCTAssertEqual(connection.output.source, .manual)

        rig.confirmations.confirm(.proceed)
        await waitUntilTrue("lip sync never started") { rig.lipSync.isRunning }
        XCTAssertEqual(connection.output.source, .lipSync)
        XCTAssertNil(rig.boards.connection("BBBB").output.source.flatMap { $0 == .lipSync ? $0 : nil },
                     "the board out of scope is not touched")
    }

    // MARK: Row 30: stopping never asks (M22)

    /// A and B cycle together; C, in the same group, scrolls text. Stopping
    /// the cycle touches only A and B, so it asks nothing about C. Starting
    /// it over a board in another mode does ask.
    func testStoppingTheSyncedAutoNeverAsksAboutABoardItDoesNotTouch() async throws {
        let rig = try await makeRig(["AAAA", "BBBB", "CCCC"])
        try rig.boards.target(["AAAA", "BBBB", "CCCC"], mode: .mirror)
        func bytes(_ led: Int) -> [Int] { ledFrame(led).bytes.map(Int.init) }
        rig.faceLibrary.faceDocument = FaceDocument(faces: [
            SavedFace(id: "a", name: "A", type: .default, frameBytes: bytes(0), order: 1),
            SavedFace(id: "b", name: "B", type: .custom, frameBytes: bytes(1), order: 2),
        ])
        rig.text.text = "Rina"
        try await rig.scrollText(on: "CCCC")
        rig.scope.refresh()
        let a = rig.boards.connection("AAAA"), c = rig.boards.connection("CCCC")

        // Starting asks, because C is in another mode.
        rig.controlCenter.requestAutoToggle(isOn: false, connection: a, groupSynced: true, cycler: rig.cycle,
                                            confirmations: rig.confirmations)
        XCTAssertNotNil(rig.confirmations.pending, "starting over a scrolling board asks")
        rig.confirmations.cancel()

        // The person chose the boards already in face mode.
        BoardOutputContext.$memberLimit.withValue([FakeBoardIdentity.uuid("AAAA"), FakeBoardIdentity.uuid("BBBB")]) {
            XCTAssertTrue(rig.cycle.start(by: .user, around: a))
        }
        XCTAssertTrue(rig.cycle.isCycling(a))
        let scroll = c.output.session

        rig.controlCenter.requestAutoToggle(isOn: true, connection: a, groupSynced: true, cycler: rig.cycle,
                                            confirmations: rig.confirmations)
        await rig.settle()

        XCTAssertNil(rig.confirmations.pending, "stopping asks nothing")
        XCTAssertFalse(rig.cycle.isCycling(a))
        XCTAssertEqual(c.output.session, scroll, "C was not touched")
        XCTAssertEqual(c.output.source, .text)
    }
}
