import XCTest
@testable import RinaBoard
@testable import RinaCore

/// Pins what today's primary-and-sinks multi-board code does at the three
/// seams the global multi-board work replaces (design
/// `docs/superpowers/specs/2026-11-12-global-multiboard-design.zh-CN.md`,
/// step 0): changing the control target while a group scroll runs, a member
/// dropping and returning under fan-out, and stitched and mirror groups
/// fanning out everything but text the same way.
///
/// These describe current behaviour, not the intended end state. A later
/// step that changes one of them on purpose updates the matching test.
@MainActor
final class MultiBoardCharacterizationTests: XCTestCase {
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
    }

    /// Wired the way `RinaBoardApp` wires the same four objects.
    private func harness(_ memberIDs: [String], mode: BoardGroup.Mode = .stitched) async throws -> Harness {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        sessions.isGroupOwned = { [weak coordinator] session in coordinator?.isGroupOwned(session) ?? false }
        let fanOut = GroupControlFanOut(sessions: sessions, groups: store, coordinator: coordinator)
        var transports: [String: GroupControlFakeTransport] = [:]
        for id in memberIDs {
            transports[id] = await connect(id, in: sessions)
        }
        let group = store.create(name: "测试组")
        store.setMode(id: group.id, mode: mode)
        for id in memberIDs {
            try store.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id))
        }
        return Harness(sessions: sessions, store: store, coordinator: coordinator, fanOut: fanOut,
                       transports: transports, group: store.groups[0])
    }

    /// The session key is a BLE-style id, never the firmware identity, as in
    /// the real app.
    private func connect(_ id: String, in sessions: BoardSessionStore) async -> GroupControlFakeTransport {
        let transport = GroupControlFakeTransport()
        transport.wifiBoardId = id
        let session = sessions.session(for: "ble:\(UUID().uuidString)", name: id)
        _ = await session.connection.connect(using: transport)
        return transport
    }

    private func frame(_ led: Int) -> PackedFrame {
        var frame = PackedFrame()
        frame.set(led)
        return frame
    }

    /// Long enough for a queued mirror to have reached a fake board if one
    /// was going to.
    private func settle() async {
        try? await Task.sleep(for: .milliseconds(200))
    }

    // MARK: - Changing the target while a group scroll runs

    func testSwitchingToSingleBoardLeavesTheGroupScrollRunningAndStopsMirroring() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        h.fanOut.setTarget(.group(h.group.id))
        try await h.coordinator.play(group: h.group, text: "AB", fps: 10, loop: true)
        let startsA = h.transports["AAAA"]!.sentGroupStartAtUs.count
        let startsB = h.transports["BBBB"]!.sentGroupStartAtUs.count

        h.fanOut.setTarget(.single)

        XCTAssertNil(h.fanOut.primaryID)
        XCTAssertNil(h.connection("AAAA").outboundHook)
        XCTAssertTrue(h.coordinator.isPlaying)
        XCTAssertEqual(h.coordinator.activeGroupID, h.group.id)
        XCTAssertEqual(h.connection("AAAA").output.source, .group)
        XCTAssertEqual(h.connection("BBBB").output.source, .group)

        // Settings on the former primary no longer reach the other member.
        _ = try await h.connection("AAAA").command(.setBrightness(raw: 61))
        await settle()
        XCTAssertNil(h.transports["BBBB"]!.lastCmdField("set_brightness", "raw"))

        // Nothing was stopped or restarted on either board.
        for id in ["AAAA", "BBBB"] {
            XCTAssertFalse(h.transports[id]!.receivedCmdNames.contains("stop_scroll"), id)
        }
        await h.coordinator.debugReanchorNow()
        XCTAssertTrue(h.coordinator.isPlaying)
        XCTAssertGreaterThan(h.transports["AAAA"]!.sentGroupStartAtUs.count, startsA)
        XCTAssertGreaterThan(h.transports["BBBB"]!.sentGroupStartAtUs.count, startsB)
    }

    /// With the group still the target, a frame on the primary ends the whole
    /// scroll (`GroupControlFanOutTests` test 6). After switching to a single
    /// board the same frame takes only that board out of it.
    func testFrameAfterSwitchingToSingleBoardTakesOnlyThatBoardOutOfTheScroll() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        h.fanOut.setTarget(.group(h.group.id))
        try await h.coordinator.play(group: h.group, text: "AB", fps: 10, loop: true)
        h.fanOut.setTarget(.single)
        let startsA = h.transports["AAAA"]!.sentGroupStartAtUs.count
        let startsB = h.transports["BBBB"]!.sentGroupStartAtUs.count
        let framesB = h.transports["BBBB"]!.receivedFrameBytes.count

        _ = try await h.connection("AAAA").setFrame(frame(7), playback: .idle, reason: "single")
        await settle()

        XCTAssertEqual(h.transports["AAAA"]!.receivedFrameBytes.last, frame(7).bytes)
        XCTAssertEqual(h.connection("AAAA").output.source, .manual)
        XCTAssertEqual(h.transports["BBBB"]!.receivedFrameBytes.count, framesB, "the frame is not mirrored")
        XCTAssertEqual(h.connection("BBBB").output.source, .group)
        XCTAssertTrue(h.coordinator.isPlaying)

        // The re-anchor loop keeps the other member and never pulls this one back.
        await h.coordinator.debugReanchorNow()
        XCTAssertEqual(h.transports["AAAA"]!.sentGroupStartAtUs.count, startsA)
        XCTAssertGreaterThan(h.transports["BBBB"]!.sentGroupStartAtUs.count, startsB)
        XCTAssertEqual(h.connection("AAAA").output.source, .manual)
    }

    func testViewingABoardOutsideTheGroupKeepsTheScrollAndSuspendsMirroring() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let outsider = await connect("OUTSIDER", in: h.sessions)
        h.fanOut.setTarget(.group(h.group.id))
        XCTAssertEqual(h.fanOut.primaryID, "AAAA")
        try await h.coordinator.play(group: h.group, text: "AB", fps: 10, loop: true)

        h.sessions.select(h.session("OUTSIDER"))
        await waitUntilTrue("the primary is dropped once a non-member is viewed") { h.fanOut.primaryID == nil }

        // The switch away does not invalidate a group-owned board.
        XCTAssertEqual(h.connection("AAAA").output.source, .group)
        XCTAssertEqual(h.connection("BBBB").output.source, .group)
        XCTAssertTrue(h.coordinator.isPlaying)

        // What is sent to the viewed board stays on it.
        _ = try await h.connection("OUTSIDER").setFrame(frame(9), playback: .idle, reason: "outsider")
        _ = try await h.connection("OUTSIDER").command(.setBrightness(raw: 33))
        await settle()
        XCTAssertEqual(outsider.receivedFrameBytes.last, frame(9).bytes)
        for id in ["AAAA", "BBBB"] {
            XCTAssertTrue(h.transports[id]!.receivedFrameBytes.isEmpty, id)
            XCTAssertNil(h.transports[id]!.lastCmdField("set_brightness", "raw"), id)
        }
        XCTAssertTrue(h.coordinator.isPlaying)

        // Viewing a member again makes it the primary; the scroll never stopped.
        h.sessions.select(h.session("BBBB"))
        await waitUntilTrue("the viewed member becomes the primary") { h.fanOut.primaryID == "BBBB" }
        XCTAssertTrue(h.coordinator.isPlaying)
        _ = try await h.connection("BBBB").command(.setBrightness(raw: 44))
        await waitUntilTrue("settings mirror again") {
            h.transports["AAAA"]!.lastCmdField("set_brightness", "raw") as? Int == 44
        }
        XCTAssertTrue(h.coordinator.isPlaying, "a setting never ends the scroll")
    }

    /// The viewed board loses its output when another board is viewed,
    /// unless a group scroll owns it.
    func testViewingAnotherBoardInvalidatesTheOldBoardsOwnOutput() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let active = h.sessions.active
        let other = h.sessions.sessions.first { $0 !== active }!
        let token = active.connection.output.begin(.video)

        h.sessions.select(other)

        XCTAssertFalse(active.connection.output.isCurrent(token))
        XCTAssertNil(active.connection.output.source)
    }

    func testFrameAfterSwitchingToAnotherGroupOfTheSameBoardsTakesBothBoardsOutOfTheScroll() async throws {
        let h = try await harness(["AAAA", "BBBB"])
        let mirror = h.store.create(name: "镜像组")
        h.store.setMode(id: mirror.id, mode: .mirror)
        for id in ["AAAA", "BBBB"] {
            try h.store.addMember(groupID: mirror.id, member: .init(physicalBoardID: id, displayName: id))
        }
        h.fanOut.setTarget(.group(h.group.id))
        try await h.coordinator.play(group: h.group, text: "AB", fps: 10, loop: true)

        h.fanOut.setTarget(.group(mirror.id))

        XCTAssertEqual(h.fanOut.primaryID, "AAAA")
        XCTAssertTrue(h.coordinator.isPlaying)
        XCTAssertEqual(h.coordinator.activeGroupID, h.group.id)
        XCTAssertEqual(h.connection("BBBB").output.source, .group)

        _ = try await h.connection("AAAA").setFrame(frame(11), playback: .idle, reason: "other_group")
        await waitUntilTrue("the frame is mirrored to the other member") {
            h.transports["BBBB"]!.receivedFrameBytes.last == self.frame(11).bytes
        }
        let startsA = h.transports["AAAA"]!.sentGroupStartAtUs.count
        let startsB = h.transports["BBBB"]!.sentGroupStartAtUs.count
        await h.coordinator.debugReanchorNow()

        // Both boards have left the scroll and neither is pulled back or told
        // to stop, yet the coordinator still reports the group as playing.
        XCTAssertEqual(h.connection("AAAA").output.source, .manual)
        XCTAssertEqual(h.connection("BBBB").output.source, .groupControl)
        XCTAssertEqual(h.transports["AAAA"]!.sentGroupStartAtUs.count, startsA)
        XCTAssertEqual(h.transports["BBBB"]!.sentGroupStartAtUs.count, startsB)
        XCTAssertFalse(h.transports["BBBB"]!.receivedCmdNames.contains("stop_scroll"))
        XCTAssertTrue(h.coordinator.isPlaying)
        XCTAssertEqual(h.coordinator.activeGroupID, h.group.id)
    }

    // MARK: - A member dropping and returning under fan-out

    func testSinkDropAndReturnDoesNotDisturbTheOtherMembers() async throws {
        var h = try await harness(["AAAA", "BBBB", "CCCC"], mode: .mirror)
        h.fanOut.setTarget(.group(h.group.id))
        _ = try await h.connection("AAAA").setFrame(frame(1), playback: .idle, reason: "before")
        await waitUntilTrue("both sinks show the first frame") {
            h.transports["BBBB"]!.receivedFrameBytes.last == self.frame(1).bytes
                && h.transports["CCCC"]!.receivedFrameBytes.last == self.frame(1).bytes
        }

        let dropped = h.session("BBBB")
        dropped.connection.disconnect()
        await waitUntilTrue("the sink is offline") { dropped.connection.connectionState != .connected }
        XCTAssertEqual(h.fanOut.primaryID, "AAAA")

        // While it is away the rest keep working and it is not reported as failing.
        _ = try await h.connection("AAAA").setFrame(frame(2), playback: .idle, reason: "during")
        _ = try await h.connection("AAAA").command(.setBrightness(raw: 70))
        h.transports["AAAA"]!.rendererBrightness = 70
        _ = try await h.connection("AAAA").getStatus()
        await waitUntilTrue("the remaining sink follows") {
            h.transports["CCCC"]!.receivedFrameBytes.last == self.frame(2).bytes
                && h.transports["CCCC"]!.lastCmdField("set_brightness", "raw") as? Int == 70
        }
        XCTAssertEqual(h.transports["BBBB"]!.receivedFrameBytes.count, 1)
        XCTAssertNil(h.fanOut.memberErrors["BBBB"])
        let framesC = h.transports["CCCC"]!.receivedFrameBytes.count
        let commandsC = h.transports["CCCC"]!.receivedCmdNames
        let framesA = h.transports["AAAA"]!.receivedFrameBytes.count

        let replacement = GroupControlFakeTransport()
        replacement.wifiBoardId = "BBBB"
        _ = await dropped.connection.connect(using: replacement)
        h.transports["BBBB"] = replacement

        // It comes back to the last mirrored frame and to the brightness the
        // primary reports (not a replay of what it missed), without anything
        // being re-sent to the others, and stays a sink.
        await waitUntilTrue("the returning sink gets the last mirrored frame and the primary's brightness") {
            replacement.receivedFrameBytes.last == self.frame(2).bytes
                && replacement.lastCmdField("set_brightness", "raw") as? Int == 70
        }
        await settle()
        XCTAssertEqual(replacement.receivedFrameBytes.count, 1)
        XCTAssertEqual(h.transports["CCCC"]!.receivedFrameBytes.count, framesC)
        XCTAssertEqual(h.transports["CCCC"]!.receivedCmdNames, commandsC)
        XCTAssertEqual(h.transports["AAAA"]!.receivedFrameBytes.count, framesA)
        XCTAssertEqual(h.fanOut.primaryID, "AAAA")
        XCTAssertEqual(dropped.connection.output.source, .groupControl)

        _ = try await h.connection("AAAA").setFrame(frame(3), playback: .idle, reason: "after")
        await waitUntilTrue("every sink follows again") {
            replacement.receivedFrameBytes.last == self.frame(3).bytes
                && h.transports["CCCC"]!.receivedFrameBytes.last == self.frame(3).bytes
        }
    }

    func testPrimaryDropPromotesAMemberAndTheOldPrimaryReturnsAsASink() async throws {
        var h = try await harness(["AAAA", "BBBB", "CCCC"], mode: .mirror)
        h.fanOut.setTarget(.group(h.group.id))
        _ = try await h.connection("AAAA").setFrame(frame(1), playback: .idle, reason: "before")
        await waitUntilTrue("both sinks show the first frame") {
            h.transports["BBBB"]!.receivedFrameBytes.last == self.frame(1).bytes
                && h.transports["CCCC"]!.receivedFrameBytes.last == self.frame(1).bytes
        }

        let old = h.session("AAAA")
        old.connection.disconnect()
        await waitUntilTrue("the next online member is promoted") { h.fanOut.primaryID == "BBBB" }
        XCTAssertTrue(h.sessions.active === h.session("BBBB"), "promotion also switches the viewed board")

        _ = try await h.connection("BBBB").setFrame(frame(2), playback: .idle, reason: "promoted")
        await waitUntilTrue("the remaining sink follows the new primary") {
            h.transports["CCCC"]!.receivedFrameBytes.last == self.frame(2).bytes
        }

        let replacement = GroupControlFakeTransport()
        replacement.wifiBoardId = "AAAA"
        _ = await old.connection.connect(using: replacement)
        h.transports["AAAA"] = replacement

        await waitUntilTrue("the old primary returns to the new primary's frame") {
            replacement.receivedFrameBytes.last == self.frame(2).bytes
        }
        XCTAssertEqual(h.fanOut.primaryID, "BBBB", "the returning board does not take the primary back")
        XCTAssertTrue(h.sessions.active === h.session("BBBB"))
        XCTAssertEqual(old.connection.output.source, .groupControl)
    }

    func testMemberDroppingOutOfAGroupScrollLeavesTheOthersPlayingAndRejoinsOnReturn() async throws {
        var h = try await harness(["AAAA", "BBBB", "CCCC"])
        h.fanOut.setTarget(.group(h.group.id))
        try await h.coordinator.play(group: h.group, text: "ABC", fps: 10, loop: true)

        let dropped = h.session("CCCC")
        dropped.connection.disconnect()
        await waitUntilTrue("the member is offline") { dropped.connection.connectionState != .connected }
        await h.coordinator.debugReanchorNow()

        XCTAssertTrue(h.coordinator.isPlaying)
        XCTAssertEqual(h.connection("AAAA").output.source, .group)
        XCTAssertEqual(h.connection("BBBB").output.source, .group)
        for id in ["AAAA", "BBBB"] {
            XCTAssertFalse(h.transports[id]!.receivedCmdNames.contains("stop_scroll"), id)
        }

        let replacement = GroupControlFakeTransport()
        replacement.wifiBoardId = "CCCC"
        _ = await dropped.connection.connect(using: replacement)
        h.transports["CCCC"] = replacement
        await h.coordinator.debugReanchorNow()

        await waitUntilTrue("the returning member is started on the group timeline again") {
            !replacement.sentGroupStartAtUs.isEmpty
        }
        XCTAssertEqual(dropped.connection.output.source, .group)
        XCTAssertTrue(h.coordinator.isPlaying)
        XCTAssertTrue(replacement.receivedFrameBytes.isEmpty, "a scrolling group replays no mirrored frame")
    }

    // MARK: - Stitched and mirror groups fan out everything but text alike

    /// What one board was sent, without the connection handshake.
    private struct Trace: Equatable {
        var commands: [String]
        var frames: [[UInt8]]
        var brightness: Int?
        var color: String?
        var autoIntervalMs: Int?
        var hintLED: Int?
        var mode: String?
    }

    private func runNonTextControls(mode: BoardGroup.Mode) async throws -> [String: Trace] {
        let h = try await harness(["AAAA", "BBBB", "CCCC"], mode: mode)
        let handshake = h.transports.mapValues { $0.receivedCmdNames.count }
        h.fanOut.setTarget(.group(h.group.id))
        let primary = h.connection("AAAA")
        let sinks = ["BBBB", "CCCC"].map { h.transports[$0]! }
        // One step at a time, so each sink's order is the order sent.
        func mirrored(_ what: String, _ reached: @escaping (GroupControlFakeTransport) -> Bool) async {
            await waitUntilTrue("\(what) reaches every sink (\(mode))") { sinks.allSatisfy(reached) }
        }

        _ = try await primary.command(.setBrightness(raw: 77))
        await mirrored("brightness") { $0.lastCmdField("set_brightness", "raw") as? Int == 77 }
        _ = try await primary.command(.setColor(hex: "#12ab34"))
        await mirrored("colour") { $0.receivedCmdNames.contains("set_color") }
        _ = try await primary.command(.setAutoInterval(ms: 4000))
        await mirrored("auto interval") { $0.receivedCmdNames.contains("set_auto_interval") }
        _ = try await primary.command(.setHintLED(led: 5))
        await mirrored("hint LED") { $0.receivedCmdNames.contains("set_hint_led") }
        _ = try await primary.command(.setMode(mode: "manual"))
        await mirrored("mode") { $0.receivedCmdNames.contains("set_mode") }

        _ = try await primary.setFrame(frame(3), playback: .idle, reason: "editor")
        await mirrored("a frame") { $0.receivedFrameBytes.last == self.frame(3).bytes }

        // A saved face reaches the sinks as the primary's resulting bitmap.
        h.transports["AAAA"]!.applySavedFaceFrameHex = frame(21).hex94
        _ = try await primary.command(.applySavedFace(index: 2, id: nil, reason: nil, playback: nil))
        await mirrored("a saved face") { $0.receivedFrameBytes.last == self.frame(21).bytes }

        // Previous/next is read back from the primary and sent as a bitmap.
        h.transports["AAAA"]!.getFrameReply = frame(30)
        _ = try await primary.command(.button(button: "B1"))
        await mirrored("a face step") { $0.receivedFrameBytes.last == self.frame(30).bytes }

        // Per-board commands stay on the board they were sent to.
        _ = try await primary.command(.identify(number: 1, ttlMs: nil))
        _ = try await primary.command(.setDeviceName(name: "只改这一块"))
        await settle()

        return h.transports.mapValues { transport in
            Trace(
                commands: Array(transport.receivedCmdNames.dropFirst(handshake[transport.wifiBoardId!]!)),
                frames: transport.receivedFrameBytes,
                brightness: transport.lastCmdField("set_brightness", "raw") as? Int,
                color: transport.lastCmdField("set_color", "hex") as? String,
                autoIntervalMs: transport.lastCmdField("set_auto_interval", "ms") as? Int,
                hintLED: transport.lastCmdField("set_hint_led", "led") as? Int,
                mode: transport.lastCmdField("set_mode", "mode") as? String
            )
        }
    }

    func testStitchedAndMirrorGroupsFanOutNonTextControlsIdentically() async throws {
        let stitched = try await runNonTextControls(mode: .stitched)
        let mirror = try await runNonTextControls(mode: .mirror)
        XCTAssertEqual(stitched, mirror)

        // Settings are replayed as sent; faces arrive as bitmaps, never as
        // the primary's face command; per-board commands are not mirrored.
        let sink = Trace(
            commands: ["set_brightness", "set_color", "set_auto_interval", "set_hint_led", "set_mode"],
            frames: [frame(3).bytes, frame(21).bytes, frame(30).bytes],
            brightness: 77, color: "#12ab34", autoIntervalMs: 4000, hintLED: 5, mode: "manual"
        )
        XCTAssertEqual(stitched["BBBB"], sink)
        XCTAssertEqual(stitched["CCCC"], sink)
        XCTAssertEqual(stitched["AAAA"]?.commands, sink.commands + ["apply_saved_face", "button", "identify", "set_device_name"])
        XCTAssertEqual(stitched["AAAA"]?.frames, [frame(3).bytes])
    }
}
