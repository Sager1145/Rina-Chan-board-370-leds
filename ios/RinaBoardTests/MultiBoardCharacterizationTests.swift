import XCTest
@testable import RinaBoard
@testable import RinaCore

/// Pins what the multi-board code does at the three seams the global
/// multi-board work changed in step 5 (design
/// `docs/superpowers/specs/2026-11-12-global-multiboard-design.zh-CN.md`):
/// changing the control target or the current board while output runs, a
/// member dropping and returning, and stitched and mirror groups being given
/// everything but text the same way. The boards are peers throughout: no
/// test names a board the others follow.
@MainActor
final class MultiBoardCharacterizationTests: XCTestCase {
    private func rig(_ ids: [String]) async -> PeerOutputRig {
        let rig = PeerOutputRig(defaults: makeIsolatedDefaults())
        for id in ids { await rig.connect(id) }
        return rig
    }

    private func face(_ led: Int, id: String) -> SavedFace {
        SavedFace(id: id, name: id, type: .custom, frameBytes: ledFrame(led).bytes.map(Int.init), order: led)
    }

    /// Lip sync over a microphone that hears silence: its one frame is the
    /// closed mouth.
    private func lipSync() -> LipSyncModel {
        LipSyncModel(defaults: makeIsolatedDefaults(), capture: SilentCapture(), permissionRequest: { .granted })
    }

    /// Long enough for a queued send to have reached a fake board if one
    /// was going to.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(200))
    }

    // MARK: - Changing the target or the current board while output runs

    func testSwitchingToSingleBoardLeavesTheGroupScrollRunning() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        let group = try rig.target(["AAAA", "BBBB"])
        try await rig.coordinator.play(group: group, text: "AB", fps: 10, loop: true)
        let startsA = rig.transport("AAAA").sentGroupStartAtUs.count
        let startsB = rig.transport("BBBB").sentGroupStartAtUs.count

        rig.selection.target = .single

        XCTAssertTrue(rig.coordinator.isPlaying)
        XCTAssertEqual(rig.coordinator.activeGroupID, group.id)
        XCTAssertEqual(rig.connection("AAAA").output.source, .group)
        XCTAssertEqual(rig.connection("BBBB").output.source, .group)
        // Nothing was stopped or restarted on either board.
        for id in ["AAAA", "BBBB"] {
            XCTAssertFalse(rig.transport(id).receivedCmdNames.contains("stop_scroll"), id)
        }
        await rig.coordinator.debugReanchorNow()
        XCTAssertTrue(rig.coordinator.isPlaying)
        XCTAssertGreaterThan(rig.transport("AAAA").sentGroupStartAtUs.count, startsA)
        XCTAssertGreaterThan(rig.transport("BBBB").sentGroupStartAtUs.count, startsB)
    }

    /// With the group still the target, a face ends the whole scroll
    /// (`OutputGroupTests`). After switching to a single board the same face
    /// takes only that board out of it.
    func testFaceAfterSwitchingToSingleBoardTakesOnlyThatBoardOutOfTheScroll() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        let group = try rig.target(["AAAA", "BBBB"])
        try await rig.coordinator.play(group: group, text: "AB", fps: 10, loop: true)
        rig.selection.target = .single
        let a = rig.connection("AAAA")
        let startsA = rig.transport("AAAA").sentGroupStartAtUs.count
        let startsB = rig.transport("BBBB").sentGroupStartAtUs.count

        let applied = await FaceLibraryModel().apply(face(7, id: "f"), from: .local, connection: a)
        await settle()

        XCTAssertTrue(applied)
        XCTAssertEqual(rig.frames("AAAA").last, ledFrame(7).bytes)
        XCTAssertEqual(a.output.source, .manual)
        XCTAssertTrue(rig.frames("BBBB").isEmpty, "the face goes to the one board in scope")
        XCTAssertEqual(rig.connection("BBBB").output.source, .group)
        XCTAssertTrue(rig.coordinator.isPlaying)

        // The re-anchor loop keeps the other member and never pulls this one back.
        await rig.coordinator.debugReanchorNow()
        XCTAssertEqual(rig.transport("AAAA").sentGroupStartAtUs.count, startsA)
        XCTAssertGreaterThan(rig.transport("BBBB").sentGroupStartAtUs.count, startsB)
        XCTAssertEqual(a.output.source, .manual)
    }

    func testAFaceToAnotherGroupOfTheSameBoardsEndsTheirScroll() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        let stitched = try rig.target(["AAAA", "BBBB"])
        try await rig.coordinator.play(group: stitched, text: "AB", fps: 10, loop: true)
        try rig.target(["AAAA", "BBBB"], mode: .mirror)
        XCTAssertTrue(rig.coordinator.isPlaying, "choosing another target stops nothing")

        let applied = await FaceLibraryModel().apply(face(11, id: "f"), from: .local, connection: rig.connection("BBBB"))
        await waitUntilTrue { rig.frames("AAAA").last == ledFrame(11).bytes && rig.frames("BBBB").last == ledFrame(11).bytes }

        XCTAssertTrue(applied)
        XCTAssertEqual(rig.connection("AAAA").output.source, .manual)
        XCTAssertEqual(rig.connection("BBBB").output.source, .manual)
        // Every board of the scroll was taken, so nothing reports it as
        // playing or re-anchors it.
        XCTAssertFalse(rig.coordinator.isPlaying)
        let starts = rig.transport("AAAA").sentGroupStartAtUs.count
        await rig.coordinator.debugReanchorNow()
        XCTAssertEqual(rig.transport("AAAA").sentGroupStartAtUs.count, starts)
    }

    /// The group is the scope whichever board the pages are bound to: looking
    /// at a board outside it ends nothing, and what a page then sends goes to
    /// the group's boards, not to the board it is bound to (M10).
    func testShowingABoardOutsideTheGroupKeepsTheScrollAndWhatAPageSendsGoesToTheGroup() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        let outsider = await rig.connect("OUTSIDER")
        let group = try rig.target(["AAAA", "BBBB"])
        try await rig.coordinator.play(group: group, text: "AB", fps: 10, loop: true)

        rig.sessions.select(outsider)

        XCTAssertEqual(rig.connection("AAAA").output.source, .group)
        XCTAssertEqual(rig.connection("BBBB").output.source, .group)
        XCTAssertTrue(rig.coordinator.isPlaying)

        let applied = await FaceLibraryModel().apply(face(9, id: "f"), from: .local, connection: outsider.connection)
        await waitUntilTrue { rig.frames("AAAA").last == ledFrame(9).bytes && rig.frames("BBBB").last == ledFrame(9).bytes }
        XCTAssertTrue(applied)
        XCTAssertTrue(rig.frames("OUTSIDER").isEmpty, "the board the page is bound to is not in the scope")
        XCTAssertFalse(rig.coordinator.isPlaying, "every board of the scroll was taken")
    }

    /// Showing another board ends nothing on the board left behind.
    func testShowingAnotherBoardKeepsTheOldBoardsOutput() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        let active = rig.sessions.active
        let other = rig.sessions.sessions.first { $0 !== active }!
        let grant = active.connection.arbiter.request(.video, on: active.connection, by: .user)
        var left = 0
        active.connection.arbiter.request(.video, on: active.connection, by: .user, continuing: true) { _ in left += 1 }

        rig.sessions.select(other)

        XCTAssertTrue(active.connection.output.isCurrent(grant.token))
        XCTAssertEqual(active.connection.output.source, .video)
        XCTAssertEqual(left, 0)
    }

    /// A scrolls, the pages move to B, a face is sent there: A keeps
    /// scrolling.
    func testAScrollOnOneBoardGoesOnWhileAFaceIsSentToAnother() async throws {
        let rig = await rig(["AAAA", "BBBB"])
        let a = rig.connection("AAAA"), b = rig.connection("BBBB")
        XCTAssertTrue(rig.sessions.active === rig.session("AAAA"))
        let text = TextViewModel()
        await text.pause(connection: a)
        assertOutputGranted(.text, by: .user, on: a)
        let scroll = a.output.session
        let sentToA = rig.transport("AAAA").receivedCmdNames

        rig.sessions.select(rig.session("BBBB"))
        text.connectionChanged()
        let applied = await FaceLibraryModel().apply(face(4, id: "f"), from: .local, connection: b)
        await settle()

        XCTAssertTrue(applied)
        XCTAssertEqual(rig.frames("BBBB"), [ledFrame(4).bytes])
        XCTAssertEqual(a.output.session, scroll, "the scroll's lease is untouched")
        XCTAssertEqual(a.output.source, .text)
        XCTAssertEqual(rig.transport("AAAA").receivedCmdNames, sentToA, "the scrolling board is sent nothing")
        XCTAssertTrue(rig.frames("AAAA").isEmpty)
    }

    // MARK: - A member dropping and returning

    /// The board the pages show drops out of lip sync on three boards: the
    /// other two go on and the microphone stays open, and the board is
    /// given lip sync again when it returns.
    func testTheShownBoardDroppingDoesNotStopLipSyncOnTheOthers() async throws {
        let rig = await rig(["AAAA", "BBBB", "CCCC"])
        try rig.target(["AAAA", "BBBB", "CCCC"], mode: .mirror)
        let a = rig.connection("AAAA")
        let lipSync = lipSync()
        await lipSync.start(connection: a)
        await waitUntilTrue { ["AAAA", "BBBB", "CCCC"].allSatisfy { rig.frames($0).last == lipSync.previewFrame.bytes } }

        rig.drop("AAAA")
        await settle()
        XCTAssertTrue(lipSync.isRunning, "lip sync goes on, on the boards that stayed")
        XCTAssertEqual(rig.connection("BBBB").output.source, .lipSync)
        XCTAssertEqual(rig.connection("CCCC").output.source, .lipSync)

        // It is shown what the others show, and they are sent nothing for it.
        let stayed = [rig.frames("BBBB"), rig.frames("CCCC")]
        let returned = await rig.bringBack("AAAA")
        await waitUntilTrue { returned.receivedFrameBytes.last == lipSync.previewFrame.bytes }
        XCTAssertEqual(a.output.source, .lipSync)
        XCTAssertEqual([rig.frames("BBBB"), rig.frames("CCCC")], stayed)

        // Stopping closes the mouth on all three.
        lipSync.stop()
        await waitUntilTrue { rig.frames("BBBB").count == stayed[0].count + 1 && returned.receivedFrameBytes.count == 2 }
        XCTAssertFalse(lipSync.isRunning)
    }

    func testMemberDroppingOutOfAGroupScrollLeavesTheOthersPlayingAndRejoinsOnReturn() async throws {
        let rig = await rig(["AAAA", "BBBB", "CCCC"])
        let group = try rig.target(["AAAA", "BBBB", "CCCC"])
        try await rig.coordinator.play(group: group, text: "ABC", fps: 10, loop: true)

        rig.drop("CCCC")
        await waitUntilTrue("the member is offline") { rig.connection("CCCC").connectionState != .connected }
        await rig.coordinator.debugReanchorNow()

        XCTAssertTrue(rig.coordinator.isPlaying)
        XCTAssertEqual(rig.connection("AAAA").output.source, .group)
        XCTAssertEqual(rig.connection("BBBB").output.source, .group)
        for id in ["AAAA", "BBBB"] {
            XCTAssertFalse(rig.transport(id).receivedCmdNames.contains("stop_scroll"), id)
        }

        let returned = await rig.bringBack("CCCC")
        await rig.coordinator.debugReanchorNow()

        await waitUntilTrue("the returning member is started on the group timeline again") {
            !returned.sentGroupStartAtUs.isEmpty
        }
        XCTAssertEqual(rig.connection("CCCC").output.source, .group)
        XCTAssertTrue(rig.coordinator.isPlaying)
        XCTAssertTrue(returned.receivedFrameBytes.isEmpty, "a scrolling group replays no frame")
    }

    // MARK: - Stitched and mirror groups are given everything but text alike

    /// What one board was sent, without the connection handshake.
    private struct Trace: Equatable {
        var commands: [String]
        var frames: [[UInt8]]
        var hintLED: Int?
    }

    /// Drives every content entry point with a three-board group targeted,
    /// asking different members.
    private func runNonTextControls(mode: BoardGroup.Mode) async throws -> [String: Trace] {
        let rig = await rig(["AAAA", "BBBB", "CCCC"])
        try rig.target(["AAAA", "BBBB", "CCCC"], mode: mode)
        let ids = ["AAAA", "BBBB", "CCCC"]
        let handshake = Dictionary(uniqueKeysWithValues: ids.map { ($0, rig.transport($0).receivedCmdNames.count) })
        let a = rig.connection("AAAA"), b = rig.connection("BBBB"), c = rig.connection("CCCC")
        // One step at a time, so each board's order is the order sent.
        func everyBoard(_ what: String, shows frame: PackedFrame) async {
            await waitUntilTrue("\(what) reaches every board (\(mode))") {
                ids.allSatisfy { rig.frames($0).last == frame.bytes }
            }
        }

        // The editor: Send, then 即时预览 following an edit.
        let editor = ControlViewModel()
        await editor.send(connection: a)
        await everyBoard("the draft", shows: editor.draftFrame)
        editor.toggle(led: 40, connection: a)
        await everyBoard("a live edit", shows: editor.draftFrame)

        // The pencil hover is a setting: every board is given it.
        editor.pencilHover(led: 5, connection: a)
        await waitUntilTrue("the hint reaches every board (\(mode))") {
            ids.allSatisfy { rig.transport($0).lastCmdField("set_hint_led", "led") as? Int == 5 }
        }

        // A face of this device, and one of a board's own library: the
        // boards' libraries differ, so both arrive as bitmaps.
        let library = FaceLibraryModel()
        let localApplied = await library.apply(face(21, id: "local"), from: .local, connection: c)
        XCTAssertTrue(localApplied)
        await everyBoard("a local face", shows: ledFrame(21))
        let boardFaces = [face(30, id: "b0"), face(31, id: "b1")]
        library.setBoardLibraryForTesting(FaceDocument(faces: boardFaces), connection: a)
        let boardApplied = await library.apply(boardFaces[0], from: .board, connection: a)
        XCTAssertTrue(boardApplied)
        await everyBoard("a board face", shows: ledFrame(30))

        // Previous/next and auto in the Control Center.
        let controls = BoardControlCenterModel()
        controls.autoIntervalDraft = 60
        let cycle = SyncedAutoCycle(faceLibrary: library, intervalProvider: { controls.autoIntervalDraft })
        XCTAssertTrue(cycle.isSynced(around: b))
        await controls.step(face: 1, connection: b, groupSynced: true, cycler: cycle)
        await everyBoard("a face step", shows: ledFrame(31))
        await controls.toggleAutoMode(connection: c, groupSynced: true, cycler: cycle)
        await everyBoard("the synced cycle", shows: ledFrame(30))
        await controls.toggleAutoMode(connection: a, groupSynced: true, cycler: cycle)
        XCTAssertFalse(cycle.isRunning)

        // A stream.
        let lipSync = lipSync()
        await lipSync.start(connection: b)
        await everyBoard("the closed mouth", shows: lipSync.previewFrame)
        lipSync.stop()
        await settle()

        return Dictionary(uniqueKeysWithValues: ids.map { id in
            let transport = rig.transport(id)
            return (id, Trace(
                commands: Array(transport.receivedCmdNames.dropFirst(handshake[id]!)),
                frames: transport.receivedFrameBytes,
                hintLED: transport.lastCmdField("set_hint_led", "led") as? Int
            ))
        })
    }

    func testStitchedAndMirrorGroupsAreGivenNonTextControlsIdentically() async throws {
        let stitched = try await runNonTextControls(mode: .stitched)
        let mirror = try await runNonTextControls(mode: .mirror)
        XCTAssertEqual(stitched, mirror)

        // Every board was sent the same thing, whichever member each action
        // was asked of: the hint as a command, everything else as bitmaps —
        // never a face command or a button, which each board would resolve
        // in its own library, and never `set_mode auto`, which would leave
        // each on its own timer.
        XCTAssertEqual(stitched["AAAA"], stitched["BBBB"])
        XCTAssertEqual(stitched["AAAA"], stitched["CCCC"])
        XCTAssertEqual(stitched["AAAA"]?.commands, ["set_hint_led"])
        XCTAssertEqual(stitched["AAAA"]?.hintLED, 5)
        // The editor's two frames; the local face, the board face, the
        // step and the cycle's first entry; lip sync's mouth, and the mouth
        // closed again when it stopped.
        let frames = try XCTUnwrap(stitched["AAAA"]?.frames)
        XCTAssertEqual(frames.count, 8)
        XCTAssertEqual(Array(frames.dropFirst(2).prefix(4)), [21, 30, 31, 30].map { ledFrame($0).bytes })
    }
}

private final class SilentCapture: LipSyncCapturing {
    private(set) var isRunning = false
    var currentSampleRate: Double { 16_000 }
    @MainActor func start() async throws { isRunning = true }
    func stop() { isRunning = false }
    func latestWindow(count: Int) -> (samples: [Float], sampleRate: Double) {
        (Array(repeating: 0, count: count), currentSampleRate)
    }
}
