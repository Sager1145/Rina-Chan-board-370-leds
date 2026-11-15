import XCTest
@testable import RinaBoard
@testable import RinaCore

/// Step 1 of the global multi-board design: each board's mode is derived,
/// read-only, from its output lease and its reported status.
@MainActor
final class BoardRuntimeStoreTests: XCTestCase {
    // MARK: - Lease source + status → mode

    private func status(mode: String = "manual", playback: String = "idle", outputMode: String? = "control",
                        scrollActive: Bool? = nil, scrollPaused: Bool? = nil, groupTimed: Bool? = nil,
                        reason: String? = nil) -> DeviceStatus {
        DeviceStatus(renderer: RendererStatus(
            mode: mode, playback: playback, lastReason: reason, firmwareScrollActive: scrollActive,
            firmwareScrollPaused: scrollPaused, outputMode: outputMode, groupTimed: groupTimed))
    }

    private func mode(lease: BoardOutputSource?, status: DeviceStatus?, preview: PreviewSync? = nil,
                      connected: Bool = true, group: BoardRuntimeStore.GroupPlayback? = nil,
                      sharedTimeline: Bool = false, syncedAuto: Bool = false) -> OutputArbitration.BoardMode {
        BoardRuntimeStore.mode(isConnected: connected, lease: lease, status: status, preview: preview,
                               groupPlayback: group, sharesScrollTimeline: sharedTimeline,
                               syncedAutoRunning: syncedAuto)
    }

    func testABoardWithoutALinkIsOfflineWhateverItsLeaseSays() {
        for lease in [nil, .manual, .video, .group] as [BoardOutputSource?] {
            XCTAssertEqual(mode(lease: lease, status: status(), connected: false), .offline)
        }
    }

    func testAConnectedBoardIsUnknownUntilItsFirstStatus() {
        for lease in [nil, .manual, .automatic, .text, .video] as [BoardOutputSource?] {
            XCTAssertEqual(mode(lease: lease, status: nil), .unknown)
        }
    }

    func testNoLeaseFollowsWhatTheBoardReports() {
        XCTAssertEqual(mode(lease: nil, status: status()), .idle)
        XCTAssertEqual(mode(lease: nil, status: status(mode: "auto")), .auto)
        XCTAssertEqual(mode(lease: nil, status: status(outputMode: "text", scrollActive: true)), .textScroll)
        XCTAssertEqual(mode(lease: nil, status: status(outputMode: "lipsync")), .lipSync)
        XCTAssertEqual(mode(lease: nil, status: status(outputMode: "performance")), .performance)
        XCTAssertEqual(mode(lease: nil, status: status(outputMode: "video")), .video)
    }

    func testFirmwareWithoutOutputModeIsReadFromItsScrollFlagAndFrameReason() {
        XCTAssertEqual(mode(lease: nil, status: status(outputMode: nil, scrollActive: true)), .textScroll)
        XCTAssertEqual(mode(lease: nil, status: status(outputMode: nil, reason: "video")), .video)
        XCTAssertEqual(mode(lease: nil, status: status(outputMode: nil, reason: "gpio_B1")), .idle)
    }

    func testAManualLeaseIsAFaceTheAppSent() {
        XCTAssertEqual(mode(lease: .manual, status: status()), .manualFace)
    }

    func testStreamingLeasesNameTheirMode() {
        XCTAssertEqual(mode(lease: .lipSync, status: status()), .lipSync)
        XCTAssertEqual(mode(lease: .performance, status: status()), .performance)
        XCTAssertEqual(mode(lease: .video, status: status()), .video)
        XCTAssertEqual(mode(lease: .debug, status: status()), .debug)
    }

    /// The status still shows the scroll the stream has just replaced.
    func testAStreamingLeaseWinsOverAStaleReportedScroll() {
        XCTAssertEqual(mode(lease: .video, status: status(outputMode: "text", scrollActive: true)), .video)
    }

    func testFirmwareAutoAndScrollAreReadFromTheBoardNotFromTheLease() {
        // Auto was switched off with a button on the board.
        XCTAssertEqual(mode(lease: .automatic, status: status()), .idle)
        XCTAssertEqual(mode(lease: .automatic, status: status(mode: "auto")), .auto)
        // Auto was switched on with a button after the app sent a face.
        XCTAssertEqual(mode(lease: .manual, status: status(mode: "auto")), .auto)
        // The text lease is held while uploading and after the scroll ends.
        XCTAssertEqual(mode(lease: .text, status: status()), .idle)
        XCTAssertEqual(mode(lease: .text, status: status(outputMode: "text", scrollActive: true)), .textScroll)
        // The scroll ended and the firmware went back to auto.
        XCTAssertEqual(mode(lease: .text, status: status(mode: "auto")), .auto)
    }

    func testANewerPreviewSupersedesAnOlderStatus() {
        var old = status(mode: "auto")
        old.v = 4
        XCTAssertEqual(mode(lease: nil, status: old, preview: PreviewSync(v: 5, mode: "manual", outputMode: "control")),
                       .idle)
        XCTAssertEqual(mode(lease: nil, status: old, preview: PreviewSync(v: 3, mode: "manual", outputMode: "control")),
                       .auto)
    }

    func testAGroupLeaseOnAStitchedGroupIsItsSlotAndPhase() {
        for phase in [OutputArbitration.StitchPhase.preparing, .playing, .paused] {
            let playback = BoardRuntimeStore.GroupPlayback(slot: 1, memberCount: 3, isStitched: true, phase: phase)
            XCTAssertEqual(mode(lease: .group, status: status(), group: playback),
                           .stitched(slot: 1, phase: phase))
        }
    }

    func testAGroupLeaseOnAMirrorGroupIsSyncedText() {
        let playback = BoardRuntimeStore.GroupPlayback(slot: 0, memberCount: 2, isStitched: false, phase: .playing)
        XCTAssertEqual(mode(lease: .group, status: status(), group: playback), .syncedText)
    }

    /// The group scroll ended but the lease has not been replaced yet.
    func testAGroupLeaseWithNoGroupScrollFollowsTheBoard() {
        XCTAssertEqual(mode(lease: .group, status: status()), .idle)
    }

    func testGroupTimingWithoutAGroupLeaseIsATimelineStartedElsewhere() {
        let timed = status(outputMode: "text", scrollActive: true, groupTimed: true)
        XCTAssertEqual(mode(lease: nil, status: timed), .observedTimeline)
        XCTAssertEqual(mode(lease: .manual, status: timed), .observedTimeline)
        let previewOnly = DeviceStatus(v: 1)
        XCTAssertEqual(mode(lease: nil, status: previewOnly,
                            preview: PreviewSync(v: 2, firmwareScrollActive: true, groupTimed: true)),
                       .observedTimeline)
    }

    /// Group timing is read from the same report as the scroll itself.
    func testGroupTimingComesFromTheFresherOfStatusAndPreview() {
        var plain = status(outputMode: "text", scrollActive: true, groupTimed: false)
        plain.v = 4
        var timed = status(outputMode: "text", scrollActive: true, groupTimed: true)
        timed.v = 4
        func preview(v: Int, groupTimed: Bool) -> PreviewSync {
            PreviewSync(v: v, firmwareScrollActive: true, outputMode: "text", groupTimed: groupTimed)
        }
        // Another device started a group scroll after the last status.
        XCTAssertEqual(mode(lease: nil, status: plain, preview: preview(v: 5, groupTimed: true)), .observedTimeline)
        // The group scroll was replaced by a single-board one.
        XCTAssertEqual(mode(lease: nil, status: timed, preview: preview(v: 5, groupTimed: false)), .textScroll)
        // An older preview does not override the status.
        XCTAssertEqual(mode(lease: nil, status: plain, preview: preview(v: 3, groupTimed: true)), .textScroll)
        XCTAssertEqual(mode(lease: nil, status: timed, preview: preview(v: 3, groupTimed: false)), .observedTimeline)
    }

    /// A paused group scroll reports no group timing; its shared upload
    /// tells it from a paused single-board scroll.
    func testAPausedScrollSharedWithAnotherBoardIsATimelineStartedElsewhere() {
        let paused = status(playback: "paused", outputMode: "text", scrollActive: true, scrollPaused: true,
                            groupTimed: false)
        for lease in [nil, .manual, .text] as [BoardOutputSource?] {
            XCTAssertEqual(mode(lease: lease, status: paused, sharedTimeline: true), .observedTimeline)
            XCTAssertEqual(mode(lease: lease, status: paused), .textScroll)
        }
        // Two boards sent the same upload one by one are not a group while it runs.
        let running = status(outputMode: "text", scrollActive: true, scrollPaused: false, groupTimed: false)
        XCTAssertEqual(mode(lease: nil, status: running, sharedTimeline: true), .textScroll)
        // The pause is read from the fresher report too.
        var stale = running
        stale.v = 4
        XCTAssertEqual(mode(lease: nil, status: stale,
                            preview: PreviewSync(v: 5, firmwareScrollActive: true, firmwareScrollPaused: true,
                                                 outputMode: "text", groupTimed: false),
                            sharedTimeline: true),
                       .observedTimeline)
    }

    /// The device-clock cycle keeps every board in firmware manual mode.
    func testTheSyncedFaceCycleIsAutoOnTheBoardsItDrives() {
        XCTAssertEqual(mode(lease: .automatic, status: status(), syncedAuto: true), .auto)
        // A board the cycle does not drive is not made auto by it.
        XCTAssertEqual(mode(lease: .manual, status: status(), syncedAuto: true), .manualFace)
        XCTAssertEqual(mode(lease: nil, status: status(), syncedAuto: true), .idle)
        XCTAssertEqual(mode(lease: .video, status: status(), syncedAuto: true), .video)
    }

    // MARK: - The store, over real sessions and a real group coordinator

    @MainActor private final class Harness {
        let sessions = BoardSessionStore()
        let groups: BoardGroupStore
        let coordinator: BoardGroupPlayback
        let runtimes: BoardRuntimeStore
        final class Flag { var isOn = false }
        let syncedAuto = Flag()
        var transports: [String: GroupControlFakeTransport] = [:]

        init(defaults: UserDefaults) {
            groups = BoardGroupStore(defaults: defaults)
            let coordinator = BoardGroupPlayback(store: groups, sessions: sessions)
            self.coordinator = coordinator
            runtimes = BoardRuntimeStore(sessions: sessions, groups: groups, coordinator: coordinator,
                                         isInSyncedAuto: { [syncedAuto] _ in syncedAuto.isOn })
        }

        func connect(_ id: String, rendererMode: String = "manual") async {
            let transport = GroupControlFakeTransport()
            transport.wifiBoardId = id
            transport.rendererMode = rendererMode
            let session = sessions.session(for: "ble:\(UUID().uuidString)", name: id)
            _ = await session.connection.connect(using: transport)
            transports[id] = transport
        }

        func group(_ ids: [String], mode: BoardGroup.Mode) throws -> BoardGroup {
            let group = groups.create(name: "测试组")
            groups.setMode(id: group.id, mode: mode)
            for id in ids {
                try groups.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id))
            }
            return groups.groups.first { $0.id == group.id }!
        }

        func connection(_ id: String) -> BoardConnection {
            sessions.session(matchingGroupMember: id)!.connection
        }

        func mode(_ id: String) -> OutputArbitration.BoardMode { runtimes.runtime(for: id).mode }
    }

    private func frame(_ led: Int) -> PackedFrame {
        var frame = PackedFrame()
        frame.set(led)
        return frame
    }

    func testABoardNobodyHasSeenIsOffline() {
        let h = Harness(defaults: makeIsolatedDefaults())
        XCTAssertEqual(h.runtimes.runtime(for: "NOPE"),
                       BoardRuntime(physicalBoardID: "NOPE", mode: .offline))
    }

    func testEachBoardHasItsOwnModeFromItsOwnLeaseAndStatus() async throws {
        let h = Harness(defaults: makeIsolatedDefaults())
        await h.connect("AAAA")
        await h.connect("BBBB", rendererMode: "auto")
        XCTAssertEqual(h.mode("AAAA"), .idle)
        XCTAssertEqual(h.mode("BBBB"), .auto)

        _ = try await h.connection("AAAA").sendManualFrame(frame(3), reason: "manual")
        XCTAssertEqual(h.connection("AAAA").output.source, .manual)
        XCTAssertEqual(h.mode("AAAA"), .manualFace)
        XCTAssertEqual(h.mode("BBBB"), .auto)

        _ = h.connection("AAAA").output.begin(.video)
        XCTAssertEqual(h.mode("AAAA"), .video)

        h.connection("AAAA").disconnect(userInitiated: true)
        await waitUntilTrue { h.connection("AAAA").connectionState != .connected }
        XCTAssertEqual(h.mode("AAAA"), .offline)
        XCTAssertEqual(h.mode("BBBB"), .auto)
    }

    func testAutoCarriesTheIntervalTheBoardReports() async throws {
        let h = Harness(defaults: makeIsolatedDefaults())
        await h.connect("AAAA", rendererMode: "auto")
        XCTAssertNil(h.runtimes.runtime(for: "AAAA").autoIntervalMs)
        h.transports["AAAA"]!.rendererAutoIntervalMs = 2_500
        _ = try await h.connection("AAAA").getStatus()
        XCTAssertEqual(h.runtimes.runtime(for: "AAAA").autoIntervalMs, 2_500)
    }

    /// The interval is set from 0.5 s to 10 s in tenths; the badge must not
    /// round it to a different whole second than the slider shows.
    func testTheAutoBadgeShowsTenthsOfASecond() {
        func badge(_ ms: Int) -> String? {
            BoardModeBadge.text(for: BoardRuntime(physicalBoardID: "AAAA", mode: .auto, autoIntervalMs: ms))
        }
        func tenths(_ seconds: Double) -> String {
            seconds.formatted(.number.precision(.fractionLength(1)))
        }
        for (ms, seconds) in [(500, 0.5), (1_400, 1.4), (2_500, 2.5)] {
            XCTAssertEqual(badge(ms), String(localized: "自动 \(tenths(seconds)) 秒"))
        }
        // A whole number of seconds has no ".0".
        XCTAssertEqual(badge(3_000), String(localized: "自动 \("3") 秒"))
        XCTAssertEqual(badge(10_000), String(localized: "自动 \("10") 秒"))
        XCTAssertNotEqual(badge(500), badge(1_000))
    }

    /// A paused group scroll found on connect, before anything here plays it.
    func testAPausedGroupScrollNobodyHerePlaysIsObservedOnEveryMember() async throws {
        let h = Harness(defaults: makeIsolatedDefaults())
        func pausedScroll(_ timelineID: String) -> [String: Any] {
            ["outputMode": "text", "playback": "paused", "firmwareScrollActive": true,
             "firmwareScrollPaused": true, "groupTimed": false, "scrollTimelineId": timelineID]
        }
        for (id, timelineID) in [("AAAA", "group-upload"), ("BBBB", "group-upload"), ("CCCC", "own-upload")] {
            await h.connect(id)
            h.transports[id]!.rendererFields = pausedScroll(timelineID)
            _ = try await h.connection(id).getStatus()
        }
        XCTAssertNil(h.connection("AAAA").output.source)
        XCTAssertEqual(h.mode("AAAA"), .observedTimeline)
        XCTAssertEqual(h.mode("BBBB"), .observedTimeline)
        // A paused scroll of its own is still plain text.
        XCTAssertEqual(h.mode("CCCC"), .textScroll)

        // One member alone cannot be told from a single-board scroll.
        h.connection("BBBB").disconnect(userInitiated: true)
        await waitUntilTrue { h.connection("BBBB").connectionState != .connected }
        XCTAssertEqual(h.mode("AAAA"), .textScroll)
    }

    /// A board claimed for a new group scroll has left the one it was in,
    /// while the new one is still uploading.
    func testABoardClaimedForANewStitchIsPreparingInThatOne() async throws {
        let h = Harness(defaults: makeIsolatedDefaults())
        for id in ["AAAA", "BBBB", "CCCC", "DDDD"] { await h.connect(id) }
        let old = try h.group(["AAAA", "BBBB", "CCCC"], mode: .stitched)
        let new = try h.group(["BBBB", "DDDD"], mode: .stitched)
        try await h.coordinator.play(group: old, text: "AB", fps: 10, loop: true)
        XCTAssertEqual(h.mode("BBBB"), .stitched(slot: 1, phase: .playing))

        h.transports["DDDD"]!.holdCmds = ["clock_sample"]
        let play = Task { try await h.coordinator.play(group: new, text: "CD", fps: 10, loop: true) }
        await waitUntilTrue { h.transports["DDDD"]!.heldCount("clock_sample") > 0 }
        XCTAssertTrue(h.coordinator.isStarting)
        XCTAssertEqual(h.coordinator.activeGroupID, old.id)
        XCTAssertEqual(h.runtimes.runtime(for: "BBBB"),
                       BoardRuntime(physicalBoardID: "BBBB", mode: .stitched(slot: 0, phase: .preparing),
                                    stitchSize: 2))
        XCTAssertEqual(h.mode("DDDD"), .stitched(slot: 1, phase: .preparing))
        // B left the old stitch; its other boards go on playing it.
        XCTAssertEqual(h.mode("AAAA"), .stitched(slot: 0, phase: .playing))
        XCTAssertEqual(h.mode("CCCC"), .stitched(slot: 2, phase: .playing))

        h.transports["DDDD"]!.holdCmds = []
        h.transports["DDDD"]!.releaseHeld("clock_sample")
        try await play.value
        XCTAssertEqual(h.mode("BBBB"), .stitched(slot: 0, phase: .playing))
        XCTAssertEqual(h.mode("DDDD"), .stitched(slot: 1, phase: .playing))
        XCTAssertEqual(h.mode("AAAA"), .stitched(slot: 0, phase: .playing))
    }

    /// Settings asks about a link change from what the runtime reports: a
    /// member of the playing stitch, not a board outside it or in a mirror.
    func testSettingsFindsTheStitchABoardPlaysInFromTheRealRuntime() async throws {
        let h = Harness(defaults: makeIsolatedDefaults())
        for id in ["AAAA", "BBBB", "CCCC", "DDDD"] { await h.connect(id) }
        let workspace = SettingsWorkspace(initialSelection: .network)
        func membership(_ id: String) -> SettingsWorkspace.StitchedMembership? {
            workspace.stitchedMembership(of: h.connection(id), runtimes: h.runtimes,
                                         coordinator: h.coordinator, groupStore: h.groups)
        }
        let stitch = try h.group(["AAAA", "BBBB"], mode: .stitched)
        XCTAssertNil(membership("AAAA"), "nothing plays yet")
        try await h.coordinator.play(group: stitch, text: "AB", fps: 10, loop: true)
        XCTAssertEqual(membership("AAAA"), SettingsWorkspace.StitchedMembership(groupName: "测试组"))
        XCTAssertEqual(membership("BBBB"), SettingsWorkspace.StitchedMembership(groupName: "测试组"))
        XCTAssertNil(membership("CCCC"), "a board outside the stitch")

        var memberActed = 0
        var outsiderActed = 0
        for action: SettingsWorkspace.StitchBreakingAction in [.disconnect, .switchLink, .changeWiFi] {
            workspace.breakingStitch(action, boardName: "B", membership: membership("BBBB")) { memberActed += 1 }
            XCTAssertEqual(memberActed, 0, "\(action) waits for the stitch member")
            XCTAssertEqual(workspace.pendingStitchBreak?.groupName, "测试组")
            workspace.cancelStitchBreak()
            workspace.breakingStitch(action, boardName: "C", membership: membership("CCCC")) { outsiderActed += 1 }
        }
        XCTAssertEqual(memberActed, 0)
        XCTAssertEqual(outsiderActed, 3, "a board outside the stitch is acted on at once")
    }

    func testAStitchedGroupScrollGivesEachMemberItsSlotAndThePhase() async throws {
        let h = Harness(defaults: makeIsolatedDefaults())
        for id in ["AAAA", "BBBB", "CCCC"] { await h.connect(id) }
        let group = try h.group(["AAAA", "BBBB"], mode: .stitched)

        try await h.coordinator.play(group: group, text: "AB", fps: 10, loop: true)
        XCTAssertEqual(h.runtimes.runtime(for: "AAAA"),
                       BoardRuntime(physicalBoardID: "AAAA", mode: .stitched(slot: 0, phase: .playing), stitchSize: 2))
        XCTAssertEqual(h.mode("BBBB"), .stitched(slot: 1, phase: .playing))
        // A board outside the group is untouched.
        XCTAssertEqual(h.mode("CCCC"), .idle)

        await h.coordinator.pause(group: group)
        XCTAssertEqual(h.mode("AAAA"), .stitched(slot: 0, phase: .paused))
        XCTAssertEqual(h.mode("BBBB"), .stitched(slot: 1, phase: .paused))

        // Today a frame on a member takes that member out of the scroll.
        _ = try await h.connection("BBBB").sendManualFrame(frame(5), reason: "manual")
        XCTAssertEqual(h.mode("BBBB"), .manualFace)
    }

    func testAMirrorGroupScrollIsSyncedTextOnEveryMember() async throws {
        let h = Harness(defaults: makeIsolatedDefaults())
        for id in ["AAAA", "BBBB"] { await h.connect(id) }
        let group = try h.group(["AAAA", "BBBB"], mode: .mirror)

        try await h.coordinator.play(group: group, text: "AB", fps: 10, loop: true)
        XCTAssertEqual(h.mode("AAAA"), .syncedText)
        XCTAssertEqual(h.mode("BBBB"), .syncedText)
        XCTAssertNil(h.runtimes.runtime(for: "AAAA").stitchSize)
    }

    /// Each board of a multi-board output holds its own lease, so each
    /// shows its own mode: none is read off another.
    func testAFaceSentToSeveralBoardsShowsOnEachOfThem() async throws {
        let h = Harness(defaults: makeIsolatedDefaults())
        for id in ["AAAA", "BBBB"] { await h.connect(id) }
        let a = h.connection("AAAA"), b = h.connection("BBBB")
        let members = ["AAAA", "BBBB"].map { id in OutputGroup.Member(id: id) { h.connection(id) } }

        let face = OutputGroup(source: .manual, initiator: .user, continuing: false, members: members) { _ in }
        try await face.send(frame(7), playback: .idle, reason: "manual")
        XCTAssertEqual(h.mode("AAAA"), .manualFace)
        XCTAssertEqual(h.mode("BBBB"), .manualFace)

        // The synced cycle is auto on the boards it holds, and only those.
        let cycle = OutputGroup(source: .automatic, initiator: .user, continuing: false,
                                members: [OutputGroup.Member(b)]) { _ in }
        h.syncedAuto.isOn = true
        XCTAssertTrue(cycle.contains(b))
        XCTAssertEqual(h.mode("BBBB"), .auto)
        XCTAssertEqual(h.mode("AAAA"), .manualFace)
        XCTAssertEqual(a.output.source, .manual)
    }
}
