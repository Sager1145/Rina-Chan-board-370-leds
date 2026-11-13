import XCTest
@testable import RinaBoard
@testable import RinaCore

@MainActor
final class GroupAutoCyclerTests: XCTestCase {
    private struct Harness {
        let sessions: BoardSessionStore
        let store: BoardGroupStore
        let coordinator: BoardGroupCoordinator
        let fanOut: GroupControlFanOut
        let faceLibrary: FaceLibraryModel
        let transports: [String: AutoCyclerFakeTransport]
        let group: BoardGroup
    }

    /// Three faces, `order` 3/1/2 — auto-cycle order must read back 1, 2, 3
    /// (`FaceDocument.sortedFaces`, matching the firmware's own
    /// `loadSavedFaces` sort), not JSON/array order.
    private func makeFaces() -> [SavedFace] {
        func frame(_ led: Int) -> [Int] {
            var f = PackedFrame()
            f.set(led)
            return f.bytes.map(Int.init)
        }
        return [
            SavedFace(id: "c", name: "C", type: .default, frameBytes: frame(2), order: 3),
            SavedFace(id: "a", name: "A", type: .default, frameBytes: frame(0), order: 1),
            SavedFace(id: "b", name: "B", type: .custom, frameBytes: frame(1), order: 2),
        ]
    }

    private func harness(
        _ memberIDs: [String],
        interval: Double = 0.05,
        intervalProvider: (() -> Double)? = nil,
        sleeper: ((Double) async -> Void)? = nil
    ) async -> (Harness, GroupAutoCycler) {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let fanOut = GroupControlFanOut(sessions: sessions, groups: store, coordinator: coordinator)
        let faceLibrary = FaceLibraryModel()
        faceLibrary.faceDocument = FaceDocument(faces: makeFaces())

        var transports: [String: AutoCyclerFakeTransport] = [:]
        for id in memberIDs {
            let transport = AutoCyclerFakeTransport()
            transport.wifiBoardId = id
            let session = sessions.session(for: "ble:\(UUID().uuidString)", name: id)
            _ = await session.connection.connect(using: transport)
            transports[id] = transport
        }
        let group = store.create(name: "测试组")
        for id in memberIDs {
            try? store.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id))
        }
        fanOut.setTarget(.group(group.id))

        let cycler = GroupAutoCycler(
            fanOut: fanOut,
            faceLibrary: faceLibrary,
            intervalProvider: intervalProvider ?? { interval },
            sleeper: sleeper ?? { seconds in
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            }
        )
        let h = Harness(sessions: sessions, store: store, coordinator: coordinator, fanOut: fanOut,
                        faceLibrary: faceLibrary, transports: transports, group: store.groups[0])
        return (h, cycler)
    }

    private func session(_ h: Harness, _ id: String) -> BoardSession {
        h.sessions.sessions.first { $0.connection.boardIdentity == id }!
    }

    private func waitUntil(timeout: TimeInterval = 3, _ condition: @escaping () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 10_000_000)
        }
    }

    // MARK: 1. Sends frames in library (sortedFaces) order at the interval

    func testCyclesInLibraryOrderAtInterval() async throws {
        let (h, cycler) = await harness(["AAAA"])
        XCTAssertTrue(cycler.start(by: .user))

        await waitUntil { h.transports["AAAA"]?.receivedFrameBytes.count ?? 0 >= 3 }
        let bytes = h.transports["AAAA"]!.receivedFrameBytes
        XCTAssertGreaterThanOrEqual(bytes.count, 3)

        let faces = h.faceLibrary.faces(in: .board) // sortedFaces: a(1), b(2), c(3)
        let expected = faces.map { PackedFrame(bytes: $0.frameBytes.map(UInt8.init))!.bytes }
        XCTAssertEqual(Array(bytes.prefix(3)), Array(expected.prefix(3)))
        cycler.stop()
    }

    // MARK: 2. Every member receives the identical frame each tick

    func testAllMembersReceiveIdenticalFrames() async throws {
        let (h, cycler) = await harness(["AAAA", "BBBB", "CCCC"])
        XCTAssertTrue(cycler.start(by: .user))

        await waitUntil { (h.transports["BBBB"]?.receivedFrameBytes.count ?? 0) >= 2
            && (h.transports["CCCC"]?.receivedFrameBytes.count ?? 0) >= 2 }

        let a = h.transports["AAAA"]!.receivedFrameBytes
        let b = h.transports["BBBB"]!.receivedFrameBytes
        let c = h.transports["CCCC"]!.receivedFrameBytes
        XCTAssertFalse(a.isEmpty)
        XCTAssertEqual(Array(b.prefix(2)), Array(a.prefix(2)))
        XCTAssertEqual(Array(c.prefix(2)), Array(a.prefix(2)))
        cycler.stop()
    }

    // MARK: 3. Stops on target -> single

    func testStopsOnTargetToSingle() async throws {
        let (h, cycler) = await harness(["AAAA", "BBBB"])
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { h.transports["BBBB"]?.receivedFrameBytes.isEmpty == false }

        h.fanOut.setTarget(.single)
        // The loop's own guard notices the primary is gone on its next tick.
        await waitUntil(timeout: 2) { cycler.isRunning == false }
        XCTAssertFalse(cycler.isRunning)

        let countAtStop = h.transports["BBBB"]!.receivedFrameBytes.count
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(h.transports["BBBB"]?.receivedFrameBytes.count, countAtStop)
    }

    // MARK: 4. Stops on a manual setFrame from another source

    func testStopsOnManualSetFrameFromAnotherSource() async throws {
        let (h, cycler) = await harness(["AAAA"])
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { h.transports["AAAA"]?.receivedFrameBytes.isEmpty == false }
        XCTAssertTrue(cycler.isRunning)

        let primary = session(h, "AAAA")
        let token = primary.connection.output.claim(.manual)
        var manualFrame = PackedFrame()
        manualFrame.set(9)
        _ = try await primary.connection.withOutput(token) {
            try await primary.connection.setFrame(manualFrame, playback: .idle, reason: "manual", outputSession: token)
        }

        await waitUntil { cycler.isRunning == false }
        XCTAssertFalse(cycler.isRunning)
        XCTAssertFalse(cycler.wantsRunning)
    }

    // MARK: 5. Group-mode auto never sends firmware set_mode auto to any board

    func testGroupModeAutoNeverSendsFirmwareSetModeAuto() async throws {
        let (h, cycler) = await harness(["AAAA", "BBBB"])
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { (h.transports["BBBB"]?.receivedFrameBytes.count ?? 0) >= 2 }

        XCTAssertFalse(h.transports["AAAA"]?.receivedCmdNames.contains("set_mode") == true)
        XCTAssertFalse(h.transports["BBBB"]?.receivedCmdNames.contains("set_mode") == true)
        cycler.stop()
    }

    // MARK: 6. H2 — start() without a primary leaves wantsRunning false, and
    // a later foreground never silently auto-starts it.

    func testStartWithoutPrimaryLeavesWantsRunningFalse() async throws {
        let (h, cycler) = await harness([])
        XCTAssertNil(h.fanOut.primaryConnection)

        XCTAssertFalse(cycler.start(by: .user))
        XCTAssertFalse(cycler.wantsRunning)
        XCTAssertFalse(cycler.isRunning)

        cycler.resumeForForeground()
        XCTAssertFalse(cycler.isRunning)
    }

    // MARK: 7. M1 — the cycler keeps running across a primary promotion.

    func testCyclerKeepsRunningAcrossPrimaryPromotion() async throws {
        let (h, cycler) = await harness(["AAAA", "BBBB"], interval: 0.05)
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { h.transports["BBBB"]?.receivedFrameBytes.isEmpty == false }

        let primary = session(h, "AAAA")
        primary.connection.disconnect()

        await waitUntil { h.fanOut.primaryID == "BBBB" }
        XCTAssertTrue(cycler.isRunning)
        XCTAssertTrue(cycler.wantsRunning)

        let countAtPromotion = h.transports["BBBB"]!.receivedFrameBytes.count
        await waitUntil(timeout: 2) { (h.transports["BBBB"]?.receivedFrameBytes.count ?? 0) > countAtPromotion }
        XCTAssertGreaterThan(h.transports["BBBB"]!.receivedFrameBytes.count, countAtPromotion)
        cycler.stop()
    }

    func testDifferentGroupTargetStopsButSameGroupTargetDoesNot() async throws {
        let (h, cycler) = await harness(["AAAA"], interval: 10)
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { h.transports["AAAA"]?.receivedFrameBytes.isEmpty == false }

        cycler.controlTargetDidChange(from: .group(h.group.id), to: .group(h.group.id))
        XCTAssertTrue(cycler.isRunning)
        XCTAssertTrue(cycler.wantsRunning)

        cycler.controlTargetDidChange(from: .group(h.group.id), to: .group(UUID()))
        XCTAssertFalse(cycler.isRunning)
        XCTAssertFalse(cycler.wantsRunning)
    }

    func testIntervalChangeRestartsThePendingSleepFromNow() async throws {
        let interval = AutoCycleInterval(10)
        let recorder = AutoCycleSleepRecorder()
        let (_, cycler) = await harness(
            ["AAAA"],
            intervalProvider: { interval.seconds },
            sleeper: { seconds in await recorder.sleep(seconds) }
        )
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { recorder.intervals.count == 1 }
        XCTAssertEqual(recorder.intervals, [10])

        interval.seconds = 0.2

        await waitUntil { recorder.intervals.count == 2 }
        XCTAssertEqual(recorder.intervals, [10, 0.2])
        cycler.stop()
    }

    // MARK: 8. L1 — a stale, in-flight send completing after a stop must not
    // advance the shared face index.

    func testStaleSendCompletingAfterStopDoesNotSkipAFace() async throws {
        let (h, cycler) = await harness(["AAAA"], interval: 0.05)
        h.transports["AAAA"]?.frameReplyDelay = 0.3
        XCTAssertTrue(cycler.start(by: .user))

        // Let the loop start its first (now slow-replying) send.
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(cycler.currentIndex, 0)
        cycler.stop()

        // Let the stale reply land well after the stop.
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(cycler.currentIndex, 0)
    }

    // MARK: 9. M2 — a freshly-established primary still in firmware auto
    // starts the cycler instead of just being forced manual. Another member
    // in firmware auto is sent no mode command: the cycle's first frame is
    // what takes it out of firmware auto (SET_FRAME does, on the board).

    func testPrimaryInFirmwareAutoStartsCyclerAndMembersFollowByFrame() async throws {
        let sessions = BoardSessionStore()
        let store = BoardGroupStore(defaults: makeIsolatedDefaults())
        let coordinator = BoardGroupCoordinator(store: store, sessions: sessions)
        let fanOut = GroupControlFanOut(sessions: sessions, groups: store, coordinator: coordinator)
        let faceLibrary = FaceLibraryModel()
        faceLibrary.faceDocument = FaceDocument(faces: makeFaces())

        var transports: [String: AutoCyclerFakeTransport] = [:]
        for id in ["AAAA", "BBBB"] {
            let transport = AutoCyclerFakeTransport()
            transport.wifiBoardId = id
            transport.rendererMode = "auto"
            let session = sessions.session(for: "ble:\(UUID().uuidString)", name: id)
            _ = await session.connection.connect(using: transport)
            transports[id] = transport
        }
        let group = store.create(name: "测试组")
        for id in ["AAAA", "BBBB"] {
            try? store.addMember(groupID: group.id, member: .init(physicalBoardID: id, displayName: id))
        }

        let cycler = GroupAutoCycler(
            fanOut: fanOut, faceLibrary: faceLibrary, intervalProvider: { 0.05 },
            sleeper: { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
        )

        fanOut.setTarget(.group(group.id))

        await waitUntil { cycler.isRunning }
        XCTAssertTrue(cycler.isRunning)
        // The app carried the board's own auto over; nobody tapped anything.
        assertOutputGranted(.automatic, by: .automatic, on: try XCTUnwrap(fanOut.primaryConnection))
        await waitUntil { transports["BBBB"]?.receivedFrameBytes.isEmpty == false }
        let followed = try XCTUnwrap(transports["BBBB"]?.receivedFrameBytes.first)
        XCTAssertTrue(transports["AAAA"]?.receivedFrameBytes.contains(followed) == true)
        XCTAssertFalse(transports["BBBB"]?.receivedCmdNames.contains("set_mode") == true)
        XCTAssertFalse(transports["AAAA"]?.receivedCmdNames.contains("set_mode") == true)
        cycler.stop()
    }

    // MARK: 10. R04 — the cursor is the last successfully displayed face.

    func testManualStepIsRelativeToDisplayedFaceAndAutoContinuesAfterIt() async throws {
        let (h, cycler) = await harness(["AAAA"], interval: 0.15)
        let faces = h.faceLibrary.faces(in: .board)
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { self.session(h, "AAAA").connection.currentFrame.bytes == faces[0].packedFrame?.bytes }
        XCTAssertEqual(h.transports["AAAA"]?.receivedFrameBytes.last, faces[0].packedFrame?.bytes)

        await cycler.step(direction: 1)
        XCTAssertEqual(h.transports["AAAA"]?.receivedFrameBytes.last, faces[1].packedFrame?.bytes)

        await waitUntil(timeout: 1) { h.transports["AAAA"]?.receivedFrameBytes.last == faces[2].packedFrame?.bytes }
        XCTAssertEqual(h.transports["AAAA"]?.receivedFrameBytes.last, faces[2].packedFrame?.bytes)
        cycler.stop()
    }

    func testPreviousFromFirstDisplayedFaceWrapsToLast() async throws {
        let (h, cycler) = await harness(["AAAA"], interval: 10)
        let faces = h.faceLibrary.faces(in: .board)
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { self.session(h, "AAAA").connection.currentFrame.bytes == faces[0].packedFrame?.bytes }

        await cycler.step(direction: -1)

        XCTAssertEqual(h.transports["AAAA"]?.receivedFrameBytes.last, faces[2].packedFrame?.bytes)
        XCTAssertEqual(cycler.currentIndex, 2)
        cycler.stop()
    }

    func testStepRelocatesDisplayedFaceByStableIDAfterLibraryReorder() async throws {
        let (h, cycler) = await harness(["AAAA"], interval: 10)
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { self.session(h, "AAAA").connection.currentFrame.bytes == h.faceLibrary.faces(in: .board)[0].packedFrame?.bytes }

        let original = makeFaces()
        h.faceLibrary.faceDocument = FaceDocument(faces: [
            SavedFace(id: "b", name: "B", type: .custom, frameBytes: original[2].frameBytes, order: 1),
            SavedFace(id: "c", name: "C", type: .default, frameBytes: original[0].frameBytes, order: 2),
            SavedFace(id: "a", name: "A", type: .default, frameBytes: original[1].frameBytes, order: 3),
        ])
        await cycler.step(direction: 1)

        XCTAssertEqual(h.transports["AAAA"]?.receivedFrameBytes.last, original[2].packedFrame?.bytes)
        cycler.stop()
    }

    func testDeletedDisplayedFaceFallsBackWithoutCrashingAndEmptyLibraryDoesNothing() async throws {
        let (h, cycler) = await harness(["AAAA"], interval: 10)
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { self.session(h, "AAAA").connection.currentFrame.bytes == h.faceLibrary.faces(in: .board)[0].packedFrame?.bytes }

        var remaining = makeFaces()
        remaining.removeAll { $0.id == "a" }
        h.faceLibrary.faceDocument = FaceDocument(faces: remaining)
        await cycler.step(direction: 1)
        XCTAssertEqual(h.transports["AAAA"]?.receivedFrameBytes.last, remaining.first { $0.id == "b" }?.packedFrame?.bytes)

        let count = h.transports["AAAA"]?.receivedFrameBytes.count
        h.faceLibrary.faceDocument = FaceDocument()
        await cycler.step(direction: 1)
        XCTAssertEqual(h.transports["AAAA"]?.receivedFrameBytes.count, count)
        cycler.stop()
    }

    func testSingleFaceLibraryRepeatsTheOnlyFace() async throws {
        let (h, cycler) = await harness(["AAAA"], interval: 10)
        let only = makeFaces()[1]
        h.faceLibrary.faceDocument = FaceDocument(faces: [only])
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { self.session(h, "AAAA").connection.currentFrame.bytes == only.packedFrame?.bytes }

        await cycler.step(direction: 1)

        XCTAssertEqual(h.transports["AAAA"]?.receivedFrameBytes.count, 2)
        XCTAssertEqual(h.transports["AAAA"]?.receivedFrameBytes.last, only.packedFrame?.bytes)
        cycler.stop()
    }

    // MARK: 11. R03/R05 — stepping cannot revive or detach ownership.

    func testStaleStepCompletionAfterManualTakeoverDoesNotRestartAuto() async throws {
        let (h, cycler) = await harness(["AAAA"], interval: 10)
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { self.session(h, "AAAA").connection.currentFrame.bytes == h.faceLibrary.faces(in: .board)[0].packedFrame?.bytes }

        h.transports["AAAA"]?.frameReplyDelay = 0.3
        let step = Task { @MainActor in await cycler.step(direction: 1) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let primary = session(h, "AAAA").connection
        _ = primary.output.claim(.manual)
        XCTAssertFalse(cycler.isRunning)
        XCTAssertFalse(cycler.wantsRunning)

        await step.value
        XCTAssertEqual(primary.output.source, .manual)
        let countAfterCompletion = h.transports["AAAA"]?.receivedFrameBytes.count
        try? await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(primary.output.source, .manual)
        XCTAssertEqual(h.transports["AAAA"]?.receivedFrameBytes.count, countAfterCompletion)
        XCTAssertFalse(cycler.isRunning)
        XCTAssertFalse(cycler.wantsRunning)
    }

    func testManualTakeoverStillStopsCycleAfterStepResetsTimer() async throws {
        let (h, cycler) = await harness(["AAAA"], interval: 10)
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { self.session(h, "AAAA").connection.currentFrame.bytes == h.faceLibrary.faces(in: .board)[0].packedFrame?.bytes }
        await cycler.step(direction: 1)
        XCTAssertTrue(cycler.isRunning)

        _ = session(h, "AAAA").connection.output.claim(.manual)

        XCTAssertFalse(cycler.isRunning)
        XCTAssertFalse(cycler.wantsRunning)
    }

    func testStepCancelsSleepingTimerBeforeAwaitingItsSend() async throws {
        let (h, cycler) = await harness(["AAAA"], interval: 0.05)
        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { self.session(h, "AAAA").connection.currentFrame.bytes == h.faceLibrary.faces(in: .board)[0].packedFrame?.bytes }

        h.transports["AAAA"]?.frameReplyDelay = 0.3
        await cycler.step(direction: 1)

        XCTAssertEqual(h.transports["AAAA"]?.receivedFrameBytes.count, 2, "the cancelled timer must not send alongside the step")
        cycler.stop()
    }

    func testFailedAutomaticSendStopsTheCurrentRun() async throws {
        let (h, cycler) = await harness(["AAAA"], interval: 10)
        h.faceLibrary.faceDocument = FaceDocument(faces: [
            SavedFace(id: "invalid", name: "Invalid", type: .custom, frameBytes: [], order: 1)
        ])

        XCTAssertTrue(cycler.start(by: .user))
        await waitUntil { !cycler.isRunning }

        XCTAssertFalse(cycler.isRunning)
        XCTAssertFalse(cycler.wantsRunning)
        XCTAssertTrue(h.transports["AAAA"]?.receivedFrameBytes.isEmpty ?? false)
    }
}

@Observable
@MainActor
private final class AutoCycleInterval {
    var seconds: Double

    init(_ seconds: Double) {
        self.seconds = seconds
    }
}

@MainActor
private final class AutoCycleSleepRecorder {
    private(set) var intervals: [Double] = []

    func sleep(_ seconds: Double) async {
        intervals.append(seconds)
        try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
    }
}

// MARK: - Fake transport

/// Minimal transport fake for the auto-cycler tests: connect handshake plus
/// SET_FRAME/CMD recording, independent of `GroupControlFanOutTests`'s
/// private `GroupControlFakeTransport`.
private final class AutoCyclerFakeTransport: RinaTransport {
    let kind: TransportKind = .bluetooth
    let preferredChunkBytes = 512
    var bootId = "aaaaaaaa"
    var caps = ["identify", "clock_sample", "scroll_viewport", "group_start"]
    var wifiBoardId: String?
    /// M2: firmware `renderer.mode`, as reported by `getStatus`.
    var rendererMode = "manual"
    /// L1: delays a SET_FRAME reply, so a test can stop/restart the cycler
    /// while a send is still in flight.
    var frameReplyDelay: TimeInterval = 0
    private(set) var receivedCmdNames: [String] = []
    private(set) var receivedFrameBytes: [[UInt8]] = []

    private let decoder = RinaLinkDecoder()
    private var stateContinuation: AsyncStream<TransportState>.Continuation?
    private var incomingContinuation: AsyncStream<Data>.Continuation?

    func stateStream() -> AsyncStream<TransportState> { AsyncStream { stateContinuation = $0 } }
    func incomingStream() -> AsyncStream<Data> { AsyncStream { incomingContinuation = $0 } }
    func connect() async throws { stateContinuation?.yield(.connected) }
    func disconnect() { stateContinuation?.yield(.disconnected) }

    func send(_ data: Data) async throws {
        for request in decoder.feed(data) {
            if request.type == RinaLinkMessageType.setFrame.rawValue {
                receivedFrameBytes.append(Array(request.payload.suffix(PackedFrame.byteCount)))
            }
            if request.type == RinaLinkMessageType.setFrame.rawValue, frameReplyDelay > 0 {
                let delay = frameReplyDelay
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                    guard let self else { return }
                    self.emitReply(request, payload: self.replyPayload(for: request))
                }
                continue
            }
            emitReply(request, payload: replyPayload(for: request))
        }
    }

    private func emitReply(_ request: RinaLinkFrame, payload: Data) {
        incomingContinuation?.yield(try! RinaLinkEncoder.encode(
            RinaLinkFrame(type: request.type | 0x80, seq: request.seq, flags: 0, payload: payload)
        ))
    }

    private func replyPayload(for request: RinaLinkFrame) -> Data {
        switch RinaLinkMessageType(rawValue: request.type) {
        case .getStatus:
            var wifi: [String: Any] = ["ip": "192.168.4.1"]
            if let wifiBoardId { wifi["boardId"] = wifiBoardId }
            let object: [String: Any] = ["ok": true, "renderer": ["mode": rendererMode], "power": [:], "wifi": wifi]
            return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        case .getPreviewSync:
            return (try? JSONSerialization.data(withJSONObject: ["ok": true, "mode": "manual"])) ?? Data()
        case .getFrame:
            return PackedFrame().data
        case .setFrame:
            return Data(#"{"ok":true}"#.utf8)
        case .cmd:
            guard let object = try? JSONSerialization.jsonObject(with: request.payload) as? [String: Any],
                  let cmd = object["cmd"] as? String else {
                return Data(#"{"ok":true}"#.utf8)
            }
            receivedCmdNames.append(cmd)
            switch cmd {
            case "get_info":
                return (try? JSONSerialization.data(withJSONObject: ["ok": true, "proto": 1, "bootId": bootId, "caps": caps])) ?? Data()
            default:
                return Data(#"{"ok":true}"#.utf8)
            }
        default:
            return Data(#"{"ok":true}"#.utf8)
        }
    }
}
