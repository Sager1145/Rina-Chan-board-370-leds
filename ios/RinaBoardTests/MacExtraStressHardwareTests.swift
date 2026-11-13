import CoreBluetooth
import Foundation
import RinaCore
import XCTest
@testable import RinaBoard

#if targetEnvironment(macCatalyst)
/// Serial, opt-in physical stress beyond `MacBoardStressHardwareTests` and
/// `MacScrollStressHardwareTests`. Disconnect the interactive app first and
/// never run two hardware suites at once. Every method is self-contained:
/// connect both boards over production BLE, snapshot the originals, run,
/// verify, restore, and reach a confirmed terminal disconnect.
///
/// Never sends Wi-Fi credentials, AP settings, a device name, or battery
/// calibration. Methods that upload a scroll timeline reboot each board once
/// in cleanup (as `MacScrollStressHardwareTests` does) so the RAM timeline and
/// its source text are gone again; the others never reboot. A `bootId` that
/// changes anywhere else means the board crashed and fails the method.
@MainActor
final class MacExtraStressHardwareTests: XCTestCase {
    private static let tag = "[MacExtraStressHardwareTests]"
    private let boardIDs = ["80B54EF48E09", "80B54EF74801"]

    private struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    private struct Original: Codable {
        let id: String
        let status: DeviceStatus
        let frameHex: String
        let faces: FaceDocument
        let rawFaces: Data
        let scroll: ScrollMeta
        let name: String?
        let customName: Bool?
        let bootID: String
    }
    /// Everything the firmware reports about its own health. It exposes the
    /// current free heap but no minimum-free-heap watermark.
    private struct Health {
        let bootID: String
        let heapFree: Int?
        let psramFree: Int?
        let uptimeMs: Int?
        let ledRefreshFail: Int?
        let ledRefreshMaxUs: Int?
        let framesAccepted: Int?
        let framesRejected: Int?
        let framesDropped: Int?
        let commandsAccepted: Int?
        let commandsRejected: Int?
    }
    @MainActor private final class Rig {
        let id: String
        let session: BoardSession
        let ble: BLETransport
        var original: Original?
        var healthBefore: Health?
        var touched = false
        var temporaryFaceIDs = Set<String>()
        let temporaryFacePrefix = "XS \(UUID().uuidString.prefix(8))"
        init(id: String, session: BoardSession) throws {
            self.id = id
            self.session = session
            self.ble = try XCTUnwrap(session.bleTransport as? BLETransport)
        }
        var connection: BoardConnection { session.connection }
    }
    @MainActor private final class Bench {
        let scenario: String
        let scratch: URL
        let sessions: BoardSessionStore
        let scanner: BLETransport
        let rigs: [Rig]
        let groups: BoardGroupStore
        let coordinator: BoardGroupCoordinator
        /// Decides which boards a page's output goes to, as in the app.
        let selection: BoardSelectionStore
        let defaults: UserDefaults
        var activeGroup: BoardGroup?
        init(scenario: String, scratch: URL, sessions: BoardSessionStore, scanner: BLETransport, rigs: [Rig],
             groups: BoardGroupStore, coordinator: BoardGroupCoordinator, selection: BoardSelectionStore,
             defaults: UserDefaults) {
            self.defaults = defaults
            self.scenario = scenario
            self.scratch = scratch
            self.sessions = sessions
            self.scanner = scanner
            self.rigs = rigs
            self.groups = groups
            self.coordinator = coordinator
            self.selection = selection
        }
        func peer(of rig: Rig) throws -> Rig { try XCTUnwrap(rigs.first { $0 !== rig }) }
    }
    /// Outcome of every awaited submission. Only `ok`, a board-reported error,
    /// and a rate-pump eviction are definite; the rest mean a request was lost.
    @MainActor private final class Tally {
        var submitted = 0
        var ok = 0
        var linkErrors = 0
        var boardRejected = 0
        var pumpDropped = 0
        var cancelled = 0
        var timeouts = 0
        var notConnected = 0
        var otherTransport = 0
        var unexpected = 0
        var samples: [String] = []
        private func note(_ text: String) { if samples.count < 6 { samples.append(text) } }
        func record(_ error: Error) {
            if let link = error as? RinaLinkError {
                linkErrors += 1
                note("RinaLinkError(code=\(link.code.map(String.init) ?? "nil"), \(link.error))")
            } else if error is RatePumpError {
                pumpDropped += 1
            } else if error is CancellationError {
                cancelled += 1
            } else if let transport = error as? RinaTransportError {
                switch transport {
                case .timeout: timeouts += 1
                case .notConnected: notConnected += 1
                case .cancelled: cancelled += 1
                case .underlying(let message): boardRejected += 1; note("rejected(\(message))")
                default: otherTransport += 1; note("transport(\(transport))")
                }
            } else {
                unexpected += 1
                note("unexpected(\(type(of: error)): \(error.localizedDescription))")
            }
        }
        var answered: Int { ok + linkErrors + boardRejected + pumpDropped + cancelled + timeouts + notConnected + otherTransport + unexpected }
        var summary: String {
            "submitted=\(submitted) ok=\(ok) pumpDropped=\(pumpDropped) rinaLinkErrors=\(linkErrors) boardRejected=\(boardRejected) cancelled=\(cancelled) timeouts=\(timeouts) notConnected=\(notConnected) otherTransport=\(otherTransport) unexpected=\(unexpected)"
        }
    }
    private enum FloodOp {
        case brightness(Int)
        case color(String)
        case interval(Int)
        case face(index: Int, id: String)
        case frame(PackedFrame)
        var property: String {
            switch self {
            case .brightness: return "brightness"
            case .color: return "color"
            case .interval: return "interval"
            case .face: return "face"
            case .frame: return "frame"
            }
        }
        var value: String {
            switch self {
            case .brightness(let raw): return String(raw)
            case .color(let hex): return hex
            case .interval(let ms): return String(ms)
            case .face(let index, _): return String(index)
            case .frame(let frame): return frame.hex94
            }
        }
    }
    @MainActor private final class FloodLedger {
        var lastSubmitted: [String: String] = [:]
        var lastAcked: [String: String] = [:]
        var ackedCount: [String: Int] = [:]
        var lastAckedFrame: PackedFrame?
        var lastAckedFaceFrame: PackedFrame?
        var lastAckedFaceIndex: Int?
    }
    private struct StreamResult {
        let submitted: Int
        let acked: Int
        let pumpDropped: Int
        let elapsed: TimeInterval
        let finalFrame: PackedFrame
        var ackedFPS: Double { elapsed > 0 ? Double(acked) / elapsed : 0 }
    }
    @MainActor private final class FrameBox { var frame: PackedFrame? }
    @MainActor private final class Flag { var raised = false }
    /// The production models one board's tabs use, kept together for a thrash.
    @MainActor private final class ThrashKit {
        let rig: Rig
        let controls = BoardControlCenterModel()
        let editor: ControlViewModel
        let text = TextViewModel() // No restoreDraft: never reads/writes the user's text draft.
        let library: FaceLibraryModel
        var faces: [SavedFace] = []
        init(rig: Rig, scratch: URL, label: String) {
            self.rig = rig
            let editor = ControlViewModel(draftStorage: DraftStorage(directory: scratch.appendingPathComponent("\(label)-draft-\(rig.id)")))
            editor.livePreview = false
            self.editor = editor
            library = FaceLibraryModel(localStore: LocalFaceStore(fileURL: scratch.appendingPathComponent("\(label)-faces-\(rig.id).json")))
        }
        func release() {
            editor.releaseOutput()
            text.releaseOutput()
            text.suspendPreviewLoop()
            controls.connectionChanged()
        }
    }

    // MARK: - 1. Command flood

    func testCommandFloodKeepsFinalStateAndRestore() async throws {
        try await runScenario("commandFlood", clearsScrollRAM: false) { bench in
            for rig in bench.rigs {
                try await self.commandFlood(rig, peer: try bench.peer(of: rig))
            }
        }
    }

    private func commandFlood(_ rig: Rig, peer: Rig) async throws {
        let connection = rig.connection
        let original = try XCTUnwrap(rig.original)
        let faces = original.faces.sortedFaces
        var faceFrames: [String: PackedFrame] = [:]
        for face in faces { faceFrames[face.id] = try XCTUnwrap(face.packedFrame) }
        let peerStatus = try await peer.connection.getStatus()
        let peerFrame = try await readFrame(peer)
        let carrier = connection.carrierGeneration
        let colors = ["#275B8D", "#8D275B", "#5B8D27", "#396FA5", "#A5396F", "#6FA539",
                      "#2D7FA1", "#A17F2D", "#7F2DA1", "#3C6E9A", "#9A3C6E", "#6E9A3C"]
        // One wave: 6 brightness, 6 colour, 2 auto interval, 5 saved face, 5 frame.
        // set_auto_interval persists to flash on every change, so it is the rarest.
        let pattern = "bcfabcfaibcfabcfabcifabc".map { $0 }
        func operation(_ index: Int) -> FloodOp {
            switch pattern[index % pattern.count] {
            case "b": return .brightness(20 + (index * 7) % 41)
            case "c": return .color(colors[(index / 2) % colors.count])
            case "i": return .interval(500 + ((index * 37) % 96) * 100)
            case "a":
                let slot = (index * 3 + 1) % faces.count
                return .face(index: slot, id: faces[slot].id)
            default: return .frame(makeFrame(10_000 + index))
            }
        }
        // The firmware closes a BLE carrier whose inbound buffer (4166 B)
        // overflows. One wave is awaited before the next, so it must fit.
        let longestID = faces.map { $0.id.utf8.count }.max() ?? 0
        let waveBytes = pattern.count * (6 + 56 + longestID)
        try require(waveBytes <= 3000, "\(rig.id): harness wave of \(waveBytes) B could overflow the board's inbound buffer")

        let ledger = FloodLedger()
        let token = connection.output.claim(.manual)
        var next = 0
        let started = Date()

        // Phase A: the app's own command path, every submission issued without
        // waiting. Its depth-4/depth-6 pumps evict the oldest queued entries.
        let pumpTally = Tally()
        var pumpTasks: [Task<Void, Never>] = []
        for _ in 0..<(pattern.count * 4) {
            let op = operation(next)
            next += 1
            pumpTally.submitted += 1
            ledger.lastSubmitted[op.property] = op.value
            pumpTasks.append(Task { @MainActor in
                await self.performFlood(op, rig: rig, reliable: false, token: token, faceFrames: faceFrames, ledger: ledger, tally: pumpTally)
            })
        }
        for task in pumpTasks { await task.value }
        let pumpElapsed = Date().timeIntervalSince(started)
        try require(pumpTally.answered == pumpTally.submitted, "\(rig.id): pump flood lost track of submissions: \(pumpTally.summary)")
        try require(pumpTally.timeouts + pumpTally.notConnected + pumpTally.otherTransport + pumpTally.unexpected == 0,
                    "\(rig.id): pump flood lost a request: \(pumpTally.summary) \(pumpTally.samples)")
        print("\(Self.tag) scenario=commandFlood board=\(rig.id) phase=commandPump \(pumpTally.summary) elapsedSeconds=\(pumpElapsed)")

        // Phase B: the pump-free reliable path, a whole wave on the wire at once.
        let reliableTally = Tally()
        let waves = 14
        let reliableStart = Date()
        for _ in 0..<waves {
            var tasks: [Task<Void, Never>] = []
            for _ in 0..<pattern.count {
                let op = operation(next)
                next += 1
                reliableTally.submitted += 1
                ledger.lastSubmitted[op.property] = op.value
                tasks.append(Task { @MainActor in
                    await self.performFlood(op, rig: rig, reliable: true, token: token, faceFrames: faceFrames, ledger: ledger, tally: reliableTally)
                })
            }
            for task in tasks { await task.value }
            try require(connection.connectionState == .connected && connection.carrierGeneration == carrier,
                        "\(rig.id): carrier dropped during the reliable flood: \(reliableTally.summary) \(reliableTally.samples)")
        }
        let reliableElapsed = Date().timeIntervalSince(reliableStart)
        try require(reliableTally.answered == reliableTally.submitted, "\(rig.id): reliable flood lost track of submissions: \(reliableTally.summary)")
        try require(reliableTally.timeouts + reliableTally.notConnected + reliableTally.otherTransport + reliableTally.unexpected + reliableTally.cancelled == 0,
                    "\(rig.id): a flooded command got neither a reply nor a board error: \(reliableTally.summary) \(reliableTally.samples)")
        print("\(Self.tag) scenario=commandFlood board=\(rig.id) phase=reliable waves=\(waves) inFlightPerWave=\(pattern.count) \(reliableTally.summary) elapsedSeconds=\(reliableElapsed) answeredPerSecond=\(Double(reliableTally.answered) / max(reliableElapsed, 0.001))")

        for property in ["brightness", "color", "interval", "face", "frame"] {
            try require((ledger.ackedCount[property] ?? 0) > 0, "\(rig.id): no \(property) command was ever acknowledged")
        }
        // The board applies requests in arrival order and replies in that
        // order, so the last acknowledged value of each property is its state.
        let brightness = try XCTUnwrap(Int(try XCTUnwrap(ledger.lastAcked["brightness"])))
        let color = try XCTUnwrap(ledger.lastAcked["color"])
        let interval = try XCTUnwrap(Int(try XCTUnwrap(ledger.lastAcked["interval"])))
        let faceIndex = try XCTUnwrap(ledger.lastAckedFaceIndex)
        try await wait("\(rig.id) flood final settings readback", timeout: 5) {
            let renderer = try await connection.getStatus().renderer
            return renderer?.brightness == brightness && renderer?.color?.uppercased() == color &&
                renderer?.autoIntervalMs == interval && renderer?.autoFaceIndex == faceIndex
        }
        // SET_FRAME replies return through the frame pump, so their order
        // against apply_saved_face replies is not observable here. Whichever
        // the board handled last owns the frame.
        let candidates = [ledger.lastAckedFrame, ledger.lastAckedFaceFrame].compactMap { $0 }
        var finalFrame = PackedFrame()
        try await wait("\(rig.id) flood final frame readback", timeout: 5) {
            finalFrame = try await self.readFrame(rig)
            return candidates.contains(finalFrame)
        }
        let after = try await connection.getStatus()
        try require(after.renderer?.mode == "manual" && after.renderer?.firmwareScrollActive != true,
                    "\(rig.id): flood left mode=\(after.renderer?.mode ?? "nil") scroll=\(String(describing: after.renderer?.firmwareScrollActive))")
        let peerAfter = try await peer.connection.getStatus()
        let peerFrameAfter = try await readFrame(peer)
        try require(peerAfter.renderer?.brightness == peerStatus.renderer?.brightness && peerAfter.renderer?.color == peerStatus.renderer?.color &&
                    peerAfter.renderer?.autoIntervalMs == peerStatus.renderer?.autoIntervalMs &&
                    peerAfter.renderer?.autoFaceIndex == peerStatus.renderer?.autoFaceIndex &&
                    peerAfter.renderer?.mode == peerStatus.renderer?.mode && peerFrameAfter == peerFrame,
                    "\(rig.id): flood changed peer \(peer.id)")
        try await assertSameBoot(rig, "after command flood")
        let lastSubmittedWon = ["brightness", "color", "interval", "face"].allSatisfy { ledger.lastSubmitted[$0] == ledger.lastAcked[$0] }
        print("\(Self.tag) scenario=commandFlood board=\(rig.id) totalSubmitted=\(pumpTally.submitted + reliableTally.submitted) totalAcknowledged=\(pumpTally.ok + reliableTally.ok) finalBrightness=\(brightness) finalColor=\(color) finalAutoIntervalMs=\(interval) finalFaceIndex=\(faceIndex) finalFrameOwner=\(finalFrame == ledger.lastAckedFrame ? "set_frame" : "apply_saved_face") finalStateEqualsLastAcknowledged=true finalStateEqualsLastSubmitted=\(lastSubmittedWon) peerUnchanged=true elapsedSeconds=\(Date().timeIntervalSince(started))")
    }

    private func performFlood(_ op: FloodOp, rig: Rig, reliable: Bool, token: UUID, faceFrames: [String: PackedFrame],
                              ledger: FloodLedger, tally: Tally) async {
        let connection = rig.connection
        func send(_ command: RinaCommand) async throws -> CommandReply {
            if reliable { return try await connection.requestReliable(command) }
            return try await connection.command(command)
        }
        do {
            switch op {
            case .brightness(let raw): _ = try await send(.setBrightness(raw: raw))
            case .color(let hex): _ = try await send(.setColor(hex: hex))
            case .interval(let ms): _ = try await send(.setAutoInterval(ms: ms))
            case .face(let index, let id):
                let reply = try await send(.applySavedFace(index: index, id: id, reason: nil, playback: nil))
                ledger.lastAckedFaceIndex = reply.autoFaceIndex ?? index
                ledger.lastAckedFaceFrame = reply.frameHex.flatMap { PackedFrame(hex94: $0) } ?? faceFrames[id]
            case .frame(let frame):
                _ = try await connection.setFrame(frame, playback: .idle, reason: "custom_live_send", outputSession: token)
                ledger.lastAckedFrame = frame
            }
            ledger.lastAcked[op.property] = op.value
            ledger.ackedCount[op.property, default: 0] += 1
            tally.ok += 1
        } catch {
            tally.record(error)
        }
    }

    // MARK: - 2. Mode thrash

    func testModeThrashKeepsOutputOwnershipAndRestore() async throws {
        try await runScenario("modeThrash", clearsScrollRAM: true) { bench in
            for rig in bench.rigs {
                let peer = try bench.peer(of: rig)
                let peerFrame = try await self.readFrame(peer)
                let peerStatus = try await peer.connection.getStatus()
                try await self.singleBoardThrash(rig, cycles: 25, scratch: bench.scratch)
                try await self.playbackOwnership(rig, rounds: 4, scratch: bench.scratch)
                let peerAfter = try await peer.connection.getStatus()
                try self.require(try await self.readFrame(peer) == peerFrame && peerAfter.renderer?.mode == peerStatus.renderer?.mode &&
                                 peerAfter.renderer?.brightness == peerStatus.renderer?.brightness &&
                                 peerAfter.renderer?.firmwareScrollActive != true,
                                 "\(rig.id): mode thrash changed peer \(peer.id)")
                try await self.assertSameBoot(rig, "after single-board mode thrash")
            }
            try await self.interleavedThrash(bench.rigs, cycles: 8, scratch: bench.scratch)
            for rig in bench.rigs { try await self.assertSameBoot(rig, "after interleaved mode thrash") }
        }
    }

    private func makeKit(_ rig: Rig, scratch: URL, label: String) async throws -> ThrashKit {
        let kit = ThrashKit(rig: rig, scratch: scratch, label: label)
        try require(await kit.library.reload(connection: rig.connection), "\(rig.id): face list: \(kit.library.errorMessage ?? "failed")")
        kit.faces = kit.library.faces(in: .board)
        try require(kit.faces.count >= 2 && kit.faces.allSatisfy { $0.packedFrame != nil }, "\(rig.id): thrash needs two valid saved faces")
        return kit
    }
    private func stepFace(_ kit: ThrashKit, _ index: Int) async throws -> SavedFace {
        let face = kit.faces[index % kit.faces.count]
        let applied = await kit.library.apply(face, from: .board, connection: kit.rig.connection)
        try require(applied, "\(kit.rig.id): apply saved face \(face.id): \(kit.library.errorMessage ?? "failed")")
        return face
    }
    /// Reads the mode back (must be manual, with `face` selected) and then
    /// switches to auto through the Control Center model.
    private func stepAuto(_ kit: ThrashKit, after face: SavedFace) async throws {
        let connection = kit.rig.connection
        let before = try await connection.getStatus()
        try require(before.renderer?.mode == "manual" && before.renderer?.firmwareScrollActive != true &&
                    before.renderer?.outputMode == "control" && (before.renderer?.autoFaceId ?? face.id) == face.id,
                    "\(kit.rig.id): manual face readback mode=\(before.renderer?.mode ?? "nil") output=\(before.renderer?.outputMode ?? "nil") face=\(before.renderer?.autoFaceId ?? "nil")")
        kit.controls.connectionChanged()
        kit.controls.sync(from: before)
        try require(!kit.controls.isAutoMode(status: connection.status), "\(kit.rig.id): harness expected the control model to see manual mode")
        await kit.controls.toggleAutoMode(connection: connection)
        try require(kit.controls.errorMessage == nil, "\(kit.rig.id): auto mode: \(kit.controls.errorMessage ?? "")")
    }
    private func stepFrame(_ kit: ThrashKit, seed: Int) async throws -> PackedFrame {
        let connection = kit.rig.connection
        kit.editor.clear(connection: connection)
        kit.editor.toggle(led: seed % 370, connection: connection)
        kit.editor.toggle(led: (seed * 7 + 131) % 370, connection: connection)
        kit.editor.toggle(led: (seed * 13 + 251) % 370, connection: connection)
        await kit.editor.send(connection: connection)
        try require(kit.editor.errorMessage == nil && kit.editor.wasSent(in: connection),
                    "\(kit.rig.id): editor frame \(seed): \(kit.editor.errorMessage ?? "unconfirmed send")")
        return kit.editor.draftFrame
    }
    private func stepScrollStart(_ kit: ThrashKit, text: String, fps: Double) async throws -> String {
        kit.text.text = text
        kit.text.requestedFps = fps
        await kit.text.send(connection: kit.rig.connection)
        try require(kit.text.errorMessage == nil, "\(kit.rig.id): text upload: \(kit.text.errorMessage ?? "")")
        let timeline = try XCTUnwrap(kit.text.boundTimelineId, "\(kit.rig.id): text upload bound no timeline")
        try await forceLoop(kit.rig)
        return timeline
    }
    /// The Text model uploads with the app's stored loop preference, which this
    /// suite must not rewrite. Set looping on the board only, so a short
    /// timeline cannot end and pause itself under a playback assertion; the
    /// original board value is put back by `restore`.
    private func forceLoop(_ rig: Rig) async throws {
        _ = try await rig.connection.requestReliable(.setScrollLoop(loop: true))
    }
    private func stepScrollStop(_ kit: ThrashKit) async throws {
        await kit.text.stop(connection: kit.rig.connection)
        try require(kit.text.errorMessage == nil && kit.text.boundTimelineId == nil, "\(kit.rig.id): text stop: \(kit.text.errorMessage ?? "not accepted")")
    }
    private func expectScroll(_ rig: Rig, timeline: String, paused: Bool, _ label: String) async throws {
        let status = try await rig.connection.getStatus()
        let meta = try await rig.connection.getScrollMeta()
        try require(status.renderer?.outputMode == "text" && status.renderer?.scrollTimelineId == timeline &&
                    meta.scrollTimelineId == timeline && meta.uploadComplete == true && (meta.frameCount ?? 0) > 0 &&
                    status.renderer?.firmwareScrollPaused == paused && (paused || status.renderer?.firmwareScrollActive == true),
                    "\(rig.id): \(label): output=\(status.renderer?.outputMode ?? "nil") timeline=\(meta.scrollTimelineId ?? "nil") active=\(String(describing: status.renderer?.firmwareScrollActive)) paused=\(String(describing: status.renderer?.firmwareScrollPaused))")
    }
    private func expectControl(_ rig: Rig, mode: String, _ label: String) async throws {
        let status = try await rig.connection.getStatus()
        try require(status.renderer?.mode == mode && status.renderer?.firmwareScrollActive != true &&
                    status.renderer?.firmwareScrollPaused != true && status.renderer?.outputMode == "control",
                    "\(rig.id): \(label): mode=\(status.renderer?.mode ?? "nil") output=\(status.renderer?.outputMode ?? "nil") scrollActive=\(String(describing: status.renderer?.firmwareScrollActive))")
    }

    private func singleBoardThrash(_ rig: Rig, cycles: Int, scratch: URL) async throws {
        let kit = try await makeKit(rig, scratch: scratch, label: "thrash")
        defer { kit.release() }
        let started = Date()
        var switches = 0
        var readbacks = 0
        for cycle in 0..<cycles {
            let verify = cycle % 5 == 0 || cycle == cycles - 1
            let face = try await stepFace(kit, cycle * 3 + 1)
            if verify {
                try await waitFrame(rig, equals: try XCTUnwrap(face.packedFrame), "\(rig.id) cycle \(cycle) saved face frame")
                readbacks += 1
            }
            try await stepAuto(kit, after: face) // Reads the manual mode back every cycle.
            readbacks += 1
            if verify {
                try await expectControl(rig, mode: "auto", "cycle \(cycle) auto mode")
                readbacks += 1
            }
            let frame = try await stepFrame(kit, seed: cycle * 5 + 3)
            if verify {
                // SET_FRAME replaces auto ownership: the mode reads manual again.
                try await waitFrame(rig, equals: frame, "\(rig.id) cycle \(cycle) editor frame")
                try await expectControl(rig, mode: "manual", "cycle \(cycle) editor frame ownership")
                readbacks += 2
            }
            let timeline = try await stepScrollStart(kit, text: "RINA \(cycle) 璃奈", fps: 20)
            if verify {
                try await expectScroll(rig, timeline: timeline, paused: false, "cycle \(cycle) scroll playing")
                readbacks += 1
            }
            await kit.text.pause(connection: rig.connection)
            if verify {
                try await expectScroll(rig, timeline: timeline, paused: true, "cycle \(cycle) scroll paused")
                readbacks += 1
            }
            try await Task.sleep(for: .milliseconds(300)) // Production pause/resume tap lockout.
            await kit.text.resume(connection: rig.connection)
            try require(kit.text.errorMessage == nil, "\(rig.id): cycle \(cycle) pause/resume: \(kit.text.errorMessage ?? "")")
            if verify {
                try await expectScroll(rig, timeline: timeline, paused: false, "cycle \(cycle) scroll resumed")
                readbacks += 1
            }
            try await stepScrollStop(kit)
            // The scroll was started from the transient manual mode, so it restores manual.
            try await expectControl(rig, mode: "manual", "cycle \(cycle) scroll stopped")
            readbacks += 1
            switches += 4
        }
        let elapsed = Date().timeIntervalSince(started)
        try require(switches >= 100, "\(rig.id): only \(switches) mode switches ran")
        print("\(Self.tag) scenario=modeThrash board=\(rig.id) phase=single cycles=\(cycles) modeSwitches=\(switches) scrollTransportCommands=\(cycles * 3) readbacks=\(readbacks) elapsedSeconds=\(elapsed) switchesPerSecond=\(Double(switches) / elapsed)")
    }

    /// Settings must not disturb a playing scroll; SET_FRAME, apply_saved_face
    /// and set_mode must each end it (protocol.cpp: takeOverExternalFrame,
    /// stopFirmwareScroll). The scroll never comes back on its own.
    private func playbackOwnership(_ rig: Rig, rounds: Int, scratch: URL) async throws {
        let connection = rig.connection
        let kit = try await makeKit(rig, scratch: scratch, label: "ownership")
        defer { kit.release() }
        let started = Date()
        var settingsDuringPlayback = 0
        var framesDuringPlayback = 0
        for round in 0..<rounds {
            let timelineID = try await stepScrollStart(kit, text: "RINA OWNERSHIP 370 璃奈板 \(round)", fps: 30)
            let timeline = try XCTUnwrap(kit.text.timeline)
            try require(timeline.frameCount > 8, "\(rig.id): ownership timeline too short")
            try await expectScroll(rig, timeline: timelineID, paused: false, "ownership round \(round) start")
            var brightness = 0
            var color = ""
            for burst in 0..<8 {
                brightness = 22 + (round * 8 + burst) % 30
                color = burst % 2 == 0 ? "#3F7CB2" : "#B23F7C"
                _ = try await connection.requestReliable(.setBrightness(raw: brightness))
                _ = try await connection.requestReliable(.setColor(hex: color))
                settingsDuringPlayback += 2
            }
            let status = try await connection.getStatus()
            try require(status.renderer?.brightness == brightness && status.renderer?.color?.uppercased() == color,
                        "\(rig.id): settings burst during playback did not apply")
            try await expectScroll(rig, timeline: timelineID, paused: false, "ownership round \(round) after settings burst")
            let before = try await connection.getPreviewSync()
            try await wait("\(rig.id) scroll still advancing after settings burst", timeout: 4) {
                let now = try await connection.getPreviewSync()
                return now.scrollTimelineId == timelineID && now.scrollAdvanceSeq != nil && now.scrollAdvanceSeq != before.scrollAdvanceSeq
            }
            // Rapid transport controls, no client pacing.
            _ = try await connection.requestReliable(.pauseScroll)
            _ = try await connection.requestReliable(.resumeScroll)
            _ = try await connection.requestReliable(.pauseScroll)
            _ = try await connection.requestReliable(.scrollSeek(frameIndex: 3))
            try await expectScroll(rig, timeline: timelineID, paused: true, "ownership round \(round) paused")
            try await waitFrame(rig, equals: timeline.frame(at: 3), "\(rig.id) paused seek frame 3")
            _ = try await connection.requestReliable(.scrollStep(direction: 1))
            try await waitFrame(rig, equals: timeline.frame(at: 4), "\(rig.id) paused step frame 4")
            _ = try await connection.requestReliable(.resumeScroll)
            try await expectScroll(rig, timeline: timelineID, paused: false, "ownership round \(round) resumed")

            switch round % 4 {
            case 0:
                let frame = try await stepFrame(kit, seed: 900 + round)
                try await waitFrame(rig, equals: frame, "\(rig.id) editor frame over playing scroll")
                try await expectControl(rig, mode: "manual", "SET_FRAME must end the scroll")
            case 1:
                let face = try await stepFace(kit, round + 2)
                try await waitFrame(rig, equals: try XCTUnwrap(face.packedFrame), "\(rig.id) saved face over playing scroll")
                try await expectControl(rig, mode: "manual", "apply_saved_face must end the scroll")
            case 2:
                kit.controls.connectionChanged()
                kit.controls.sync(from: try await connection.getStatus())
                try require(!kit.controls.isAutoMode(status: connection.status), "\(rig.id): harness expected manual before auto")
                await kit.controls.toggleAutoMode(connection: connection)
                try await expectControl(rig, mode: "auto", "set_mode auto must end the scroll")
                kit.controls.connectionChanged()
                kit.controls.sync(from: connection.status)
                await kit.controls.toggleAutoMode(connection: connection)
                try require(kit.controls.errorMessage == nil, "\(rig.id): mode toggle: \(kit.controls.errorMessage ?? "")")
                try await expectControl(rig, mode: "manual", "set_mode manual after auto")
            default:
                let token = connection.output.claim(.manual)
                var last = PackedFrame()
                for item in 0..<10 {
                    last = makeFrame(20_000 + round * 10 + item)
                    _ = try await connection.setFrame(last, playback: .idle, reason: "custom_live_send", outputSession: token)
                    framesDuringPlayback += 1
                }
                try await waitFrame(rig, equals: last, "\(rig.id) frame burst over playing scroll")
                try await expectControl(rig, mode: "manual", "frame burst must end the scroll")
            }
            // Nothing may resurrect the scroll afterwards.
            try await Task.sleep(for: .milliseconds(400))
            let settled = try await connection.getStatus()
            try require(settled.renderer?.firmwareScrollActive != true && settled.renderer?.outputMode != "text",
                        "\(rig.id): scroll came back after an ownership takeover in round \(round)")
            kit.text.releaseOutput()
        }
        print("\(Self.tag) scenario=modeThrash board=\(rig.id) phase=duringPlayback rounds=\(rounds) settingsDuringPlayback=\(settingsDuringPlayback) framesDuringPlayback=\(framesDuringPlayback) takeoversVerified=\(rounds) scrollSurvivedSettings=true elapsedSeconds=\(Date().timeIntervalSince(started))")
    }

    private func interleavedThrash(_ rigs: [Rig], cycles: Int, scratch: URL) async throws {
        var kits: [ThrashKit] = []
        for rig in rigs { kits.append(try await makeKit(rig, scratch: scratch, label: "interleaved")) }
        defer { for kit in kits { kit.release() } }
        let started = Date()
        var switches = 0
        for cycle in 0..<cycles {
            var faces: [SavedFace] = []
            for (slot, kit) in kits.enumerated() { faces.append(try await stepFace(kit, cycle * 2 + slot * 3)) }
            for (slot, kit) in kits.enumerated() {
                try await waitFrame(kit.rig, equals: try XCTUnwrap(faces[slot].packedFrame), "\(kit.rig.id) interleaved face \(cycle)")
                try await stepAuto(kit, after: faces[slot])
            }
            for kit in kits { try await expectControl(kit.rig, mode: "auto", "interleaved cycle \(cycle) auto") }
            var frames: [PackedFrame] = []
            for (slot, kit) in kits.enumerated() { frames.append(try await stepFrame(kit, seed: cycle * 2 + slot * 97 + 40)) }
            try require(frames[0] != frames[1], "harness: interleaved frames must differ per board")
            for (slot, kit) in kits.enumerated() {
                try await waitFrame(kit.rig, equals: frames[slot], "\(kit.rig.id) interleaved own frame \(cycle)")
                try await expectControl(kit.rig, mode: "manual", "interleaved cycle \(cycle) frame")
            }
            var timelines: [String] = []
            for (slot, kit) in kits.enumerated() {
                timelines.append(try await stepScrollStart(kit, text: slot == 0 ? "LEFT \(cycle) 璃奈" : "RIGHT \(cycle) 板子", fps: slot == 0 ? 15 : 30))
            }
            try require(timelines[0] != timelines[1], "harness: interleaved timelines must differ per board")
            for (slot, kit) in kits.enumerated() {
                try await expectScroll(kit.rig, timeline: timelines[slot], paused: false, "interleaved cycle \(cycle) own scroll")
            }
            for kit in kits { try await stepScrollStop(kit) }
            for kit in kits { try await expectControl(kit.rig, mode: "manual", "interleaved cycle \(cycle) stopped") }
            switches += 4 * kits.count
        }
        print("\(Self.tag) scenario=modeThrash boards=both phase=interleaved cycles=\(cycles) modeSwitches=\(switches) perBoardIsolationVerified=true elapsedSeconds=\(Date().timeIntervalSince(started))")
    }

    // MARK: - 3. Max-rate frame stream

    func testMaxRateFrameStreamKeepsNewestFrameAndRestore() async throws {
        try await runScenario("frameStream", clearsScrollRAM: false) { bench in
            for (slot, rig) in bench.rigs.enumerated() {
                let peer = try bench.peer(of: rig)
                let peerFrame = try await self.readFrame(peer)
                let result = try await self.frameStream(rig, seconds: 60, seedBase: 30_000 + slot * 20_000, label: "single")
                try self.require(try await self.readFrame(peer) == peerFrame, "\(rig.id): frame stream reached peer \(peer.id)")
                try await self.assertSameBoot(rig, "after 60 s frame stream")
                print("\(Self.tag) scenario=frameStream board=\(rig.id) phase=single peerUnchanged=true ackedFPS=\(result.ackedFPS)")
            }
            let tasks = bench.rigs.enumerated().map { slot, rig in
                Task { @MainActor () -> Result<StreamResult, Error> in
                    do { return .success(try await self.frameStream(rig, seconds: 30, seedBase: 80_000 + slot * 20_000, label: "bothAtOnce")) }
                    catch { return .failure(error) }
                }
            }
            var results: [StreamResult] = []
            for task in tasks { results.append(try await task.value.get()) }
            try self.require(results[0].finalFrame != results[1].finalFrame, "harness: simultaneous streams must end on different frames")
            for (slot, rig) in bench.rigs.enumerated() {
                // Each board still shows its own newest frame after both streams ended.
                try await self.waitFrame(rig, equals: results[slot].finalFrame, "\(rig.id) own final frame after simultaneous streams")
                try await self.assertSameBoot(rig, "after simultaneous frame streams")
            }
            print("\(Self.tag) scenario=frameStream boards=both phase=bothAtOnce seconds=30 ackedFPSA=\(results[0].ackedFPS) ackedFPSB=\(results[1].ackedFPS) eachBoardHoldsOwnFinalFrame=true")
        }
    }

    /// Submits a distinct frame every 10 ms without waiting for the previous
    /// one. The production frame pump (20 ms spacing, depth 6, drop-oldest) is
    /// the only limiter, so this is the fastest the app can stream.
    private func frameStream(_ rig: Rig, seconds: TimeInterval, seedBase: Int, label: String) async throws -> StreamResult {
        let connection = rig.connection
        let carrier = connection.carrierGeneration
        let before = try await connection.getStatus()
        let token = connection.output.claim(.manual)
        let tally = Tally()
        let lastAcked = FrameBox()
        var tasks: [Task<Void, Never>] = []
        var index = 0
        let started = Date()
        while Date().timeIntervalSince(started) < seconds {
            try require(connection.connectionState == .connected && connection.carrierGeneration == carrier,
                        "\(rig.id): carrier dropped \(Date().timeIntervalSince(started)) s into the \(label) stream: \(tally.summary)")
            let frame = makeFrame(seedBase + index)
            index += 1
            tally.submitted += 1
            tasks.append(Task { @MainActor in
                do {
                    _ = try await connection.setFrame(frame, playback: .idle, reason: "custom_live_send", outputSession: token)
                    tally.ok += 1
                    lastAcked.frame = frame
                } catch {
                    tally.record(error)
                }
            })
            try await Task.sleep(for: .milliseconds(10))
        }
        for task in tasks { await task.value }
        let elapsed = Date().timeIntervalSince(started)
        try require(tally.answered == tally.submitted, "\(rig.id): \(label) stream lost track of submissions: \(tally.summary)")
        try require(tally.ok > 0 && tally.ok + tally.pumpDropped + tally.cancelled == tally.submitted,
                    "\(rig.id): \(label) stream frame neither acknowledged nor coalesced: \(tally.summary) \(tally.samples)")
        // The newest submission is never the one evicted, but only an awaited
        // final frame makes "last submitted" unambiguous for the readback.
        var newest = makeFrame(seedBase + index + 7)
        if newest == lastAcked.frame { newest.toggle(0) }
        _ = try await connection.setFrame(newest, playback: .idle, reason: "custom_live_send", outputSession: token)
        try await waitFrame(rig, equals: newest, "\(rig.id) \(label) stream final frame readback")
        let after = try await connection.getStatus()
        try require(after.renderer?.mode == "manual" && after.renderer?.firmwareScrollActive != true,
                    "\(rig.id): \(label) stream left mode=\(after.renderer?.mode ?? "nil")")
        func delta(_ later: Int?, _ earlier: Int?) -> String {
            guard let later, let earlier else { return "n/a" }
            return String(later - earlier)
        }
        print("\(Self.tag) scenario=frameStream board=\(rig.id) phase=\(label) seconds=\(elapsed) submitted=\(tally.submitted) acknowledged=\(tally.ok) pumpCoalesced=\(tally.pumpDropped) cancelled=\(tally.cancelled) submittedFPS=\(Double(tally.submitted) / elapsed) acknowledgedFPS=\(Double(tally.ok) / elapsed) boardFramesAcceptedDelta=\(delta(after.stats?.framesAccepted, before.stats?.framesAccepted)) boardFramesCoalescedDelta=\(delta(after.stats?.framesDropped, before.stats?.framesDropped)) boardFramesRejectedDelta=\(delta(after.stats?.framesRejected, before.stats?.framesRejected)) finalFrameReadbackVerified=true")
        return StreamResult(submitted: tally.submitted, acked: tally.ok, pumpDropped: tally.pumpDropped, elapsed: elapsed, finalFrame: newest)
    }

    // MARK: - 4. Upload interruption

    func testInterruptedScrollUploadsLeaveCleanUploadAndRestore() async throws {
        try await runScenario("uploadInterruption", clearsScrollRAM: true) { bench in
            for rig in bench.rigs {
                let peer = try bench.peer(of: rig)
                let peerFrame = try await self.readFrame(peer)
                try await self.uploadInterruptions(rig, attempts: 8)
                try await self.cleanUploadAndPlayback(rig)
                let peerMeta = try await peer.connection.getScrollMeta()
                try self.require(try await self.readFrame(peer) == peerFrame && peerMeta.firmwareScrollActive != true,
                                 "\(rig.id): upload interruptions reached peer \(peer.id)")
                try await self.assertSameBoot(rig, "after upload interruptions")
            }
        }
    }

    private func longScrollText(tag: String) throws -> String {
        let font = try BoardGroupCoordinator.loadDefaultFont()
        var repeats = 24
        while repeats >= 4 {
            let candidate = "XS \(tag) " + String(repeating: "璃奈板压力测试上传中断", count: repeats)
            if let timeline = try? ScrollRasterizer.makeTimeline(text: candidate, font: font, fps: 20),
               timeline.frameCount <= 2600 {
                return candidate
            }
            repeats -= 2
        }
        throw Failure(message: "harness: could not build a long scroll text within the frame limit")
    }

    private func uploadInterruptions(_ rig: Rig, attempts: Int) async throws {
        let connection = rig.connection
        let original = try XCTUnwrap(rig.original)
        let base = try longScrollText(tag: String(rig.id.suffix(4)))
        var midBlob = 0
        var completedBeforeInterrupt = 0
        var carrierResets = 0
        var variants: [String: Int] = [:]
        let started = Date()
        for attempt in 0..<attempts {
            let variant = ["cancel", "secondUpload", "disconnect"][attempt % 3]
            variants[variant, default: 0] += 1
            let carrier = connection.carrierGeneration
            let model = TextViewModel()
            model.text = "\(base) \(attempt)"
            model.requestedFps = 20
            let upload = Task { @MainActor in await model.send(connection: connection) }
            // Interrupt once BLOB_BEGIN and at least one chunk were acknowledged
            // (the model maps the blob's progress onto 0.36...0.86).
            var progress = 0.0
            let deadline = Date().addingTimeInterval(20)
            var admitted = false
            while Date() < deadline {
                if model.isUploading { admitted = true }
                progress = model.uploadProgress
                if model.localPhase == "UPLOADING", progress > 0.42 { break }
                if admitted, !model.isUploading { break }
                try await Task.sleep(for: .milliseconds(2))
            }
            try require(admitted, "\(rig.id): harness upload \(attempt) was never admitted: \(model.errorMessage ?? "")")
            let blobFraction = max(0, min(1, (progress - 0.36) / 0.5))
            switch variant {
            case "cancel":
                model.releaseOutput() // Leaving the Text tab: cancels the upload task.
                await upload.value
            case "secondUpload":
                let second = TextViewModel()
                second.text = "RINA SECOND \(attempt)"
                second.requestedFps = 20
                await second.send(connection: connection) // Takes the text lease from the first upload.
                await upload.value
                try require(second.errorMessage == nil, "\(rig.id): second upload after interrupting the first: \(second.errorMessage ?? "")")
                let secondID = try XCTUnwrap(second.boundTimelineId)
                let meta = try await connection.getScrollMeta()
                try require(meta.scrollTimelineId == secondID && meta.uploadComplete == true && meta.frameCount == second.frameCount &&
                            meta.sourceText == second.text,
                            "\(rig.id): board timeline after a superseding upload is \(meta.scrollTimelineId ?? "nil"), expected \(secondID)")
                second.releaseOutput()
                second.suspendPreviewLoop()
            default:
                connection.disconnect(userInitiated: true)
                let terminal = try await rig.ble.disconnectAndWait(timeout: 8)
                await upload.value
                try require(terminal, "\(rig.id): terminal disconnect unconfirmed after interrupting upload \(attempt)")
                try await Task.sleep(for: .milliseconds(300))
                _ = try await connectMeasured(rig)
            }
            let reachedBoard = model.boundTimelineId != nil
            model.releaseOutput()
            model.suspendPreviewLoop()
            // A cancelled upload sends BLOB_ABORT; an unanswered abort makes the
            // production connection replace its carrier. Wait for either outcome.
            try await wait("\(rig.id) link ready after interrupted upload \(attempt)", timeout: 25) {
                connection.connectionState == .connected && connection.boardIdentity == rig.id
            }
            if variant != "disconnect", connection.carrierGeneration != carrier { carrierResets += 1 }
            let info = try await connection.requestReliable(.getInfo)
            try require(info.bootId == original.bootID, "\(rig.id): UNEXPECTED REBOOT after interrupted upload \(attempt) (\(variant)): bootId \(original.bootID) -> \(info.bootId ?? "nil")")
            let meta = try await connection.getScrollMeta()
            let status = try await connection.getStatus()
            let active = meta.firmwareScrollActive == true
            try require(meta.ok != false && active == (status.renderer?.firmwareScrollActive == true),
                        "\(rig.id): scroll meta and status disagree after interrupted upload \(attempt)")
            if active {
                try require(meta.uploadComplete == true && (meta.frameCount ?? 0) > 0 && !(meta.scrollTimelineId ?? "").isEmpty,
                            "\(rig.id): board plays an incomplete timeline after interrupted upload \(attempt) (\(variant))")
                _ = try await connection.requestReliable(.stopScroll(restoreAuto: false, clear: false))
                try require((try await connection.getStatus()).renderer?.firmwareScrollActive != true, "\(rig.id): stop after interrupted upload \(attempt)")
            }
            if reachedBoard {
                completedBeforeInterrupt += 1
            } else if blobFraction > 0, blobFraction < 1 {
                midBlob += 1
            }
            print("\(Self.tag) scenario=uploadInterruption board=\(rig.id) attempt=\(attempt + 1) variant=\(variant) blobFractionAtInterrupt=\(blobFraction) firstUploadCompleted=\(reachedBoard) boardScrollActiveAfter=\(active) metaConsistent=true")
        }
        try require(midBlob >= attempts / 2, "\(rig.id): harness interrupted only \(midBlob) of \(attempts) uploads mid-blob")
        print("\(Self.tag) scenario=uploadInterruption board=\(rig.id) interruptions=\(attempts) midBlob=\(midBlob) completedBeforeInterrupt=\(completedBeforeInterrupt) cancel=\(variants["cancel"] ?? 0) secondUpload=\(variants["secondUpload"] ?? 0) disconnect=\(variants["disconnect"] ?? 0) carrierResetsAfterAbort=\(carrierResets) elapsedSeconds=\(Date().timeIntervalSince(started))")
    }

    private func cleanUploadAndPlayback(_ rig: Rig) async throws {
        let connection = rig.connection
        let text = TextViewModel()
        defer { text.releaseOutput(); text.suspendPreviewLoop() }
        text.text = "RINA CLEAN 370 璃奈板 \(rig.id.suffix(4))"
        text.requestedFps = 15
        await text.send(connection: connection)
        try require(text.errorMessage == nil, "\(rig.id): clean upload after interruptions: \(text.errorMessage ?? "")")
        let timelineID = try XCTUnwrap(text.boundTimelineId)
        let timeline = try XCTUnwrap(text.timeline)
        try await forceLoop(rig)
        let meta = try await connection.getScrollMeta()
        try require(meta.uploadComplete == true && meta.sourceText == text.text && meta.frameCount == text.frameCount &&
                    meta.scrollTimelineId == timelineID && meta.firmwareScrollActive == true &&
                    meta.scrollIntervalMs == ScrollRasterizer.intervalMs(forFps: 15),
                    "\(rig.id): clean upload meta frames=\(String(describing: meta.frameCount)) expected=\(text.frameCount) timeline=\(meta.scrollTimelineId ?? "nil")")
        let first = try await connection.getPreviewSync()
        try await wait("\(rig.id) clean scroll progression", timeout: 5) {
            let next = try await connection.getPreviewSync()
            return next.scrollTimelineId == timelineID && next.scrollAdvanceSeq != nil && next.scrollAdvanceSeq != first.scrollAdvanceSeq
        }
        await text.pause(connection: connection)
        try await wait("\(rig.id) clean scroll paused") { (try await connection.getStatus()).renderer?.firmwareScrollPaused == true }
        await text.seek(toFrame: 2, connection: connection)
        try await waitFrame(rig, equals: timeline.frame(at: 2), "\(rig.id) clean scroll exact seek frame")
        try await Task.sleep(for: .milliseconds(300)) // Production pause/resume tap lockout.
        await text.resume(connection: connection)
        try await wait("\(rig.id) clean scroll resumed") { (try await connection.getStatus()).renderer?.firmwareScrollPaused == false }
        await text.stop(connection: connection)
        let stopped = try await connection.getStatus()
        try require(text.errorMessage == nil && stopped.renderer?.firmwareScrollActive == false,
                    "\(rig.id): clean scroll stop: \(text.errorMessage ?? "still active")")
        print("\(Self.tag) scenario=uploadInterruption board=\(rig.id) cleanUploadFrames=\(timeline.frameCount) metaMatchesUpload=true playbackPauseSeekResumeStopVerified=true")
    }

    // MARK: - 5. Connect/disconnect churn

    func testConnectDisconnectChurnReachesTerminalStateAndRestore() async throws {
        try await runScenario("connectChurn", clearsScrollRAM: false) { bench in
            for rig in bench.rigs {
                let peer = try bench.peer(of: rig)
                let peerGeneration = peer.connection.connectionGeneration
                let peerCarrier = peer.connection.carrierGeneration
                try await self.connectChurn(rig, cycles: 30)
                let peerInfo = try await peer.connection.requestReliable(.getInfo)
                try self.require(peer.connection.connectionState == .connected && peer.connection.connectionGeneration == peerGeneration &&
                                 peer.connection.carrierGeneration == peerCarrier && peerInfo.bootId == peer.original?.bootID,
                                 "\(rig.id): churn disturbed peer \(peer.id)'s carrier")
            }
        }
    }

    private func connectChurn(_ rig: Rig, cycles: Int) async throws {
        let connection = rig.connection
        let original = try XCTUnwrap(rig.original)
        let brightness = try XCTUnwrap(original.status.renderer?.brightness)
        let frame = try XCTUnwrap(PackedFrame(hex94: original.frameHex))
        var reconnects: [TimeInterval] = []
        var disconnects: [TimeInterval] = []
        var retries = 0
        let inFlight = Tally()
        let started = Date()
        for cycle in 0..<cycles {
            try require(connection.connectionState == .connected && connection.boardIdentity == rig.id && connection.transportKind == .bluetooth,
                        "\(rig.id): churn cycle \(cycle) did not start on a ready BLE carrier")
            let info = try await connection.requestReliable(.getInfo)
            try require(info.bootId == original.bootID, "\(rig.id): UNEXPECTED REBOOT in churn cycle \(cycle): bootId \(original.bootID) -> \(info.bootId ?? "nil")")
            var pending: [Task<Void, Never>] = []
            switch cycle % 3 {
            case 0:
                // One completed command. Re-sending the original value changes nothing.
                _ = try await connection.requestReliable(.setBrightness(raw: brightness))
            case 1:
                inFlight.submitted += 1
                pending.append(Task { @MainActor in
                    do { _ = try await connection.requestReliable(.setBrightness(raw: brightness)); inFlight.ok += 1 }
                    catch { inFlight.record(error) }
                })
            default:
                let token = connection.output.claim(.manual)
                for _ in 0..<6 {
                    inFlight.submitted += 1
                    pending.append(Task { @MainActor in
                        do {
                            _ = try await connection.setFrame(frame, playback: .idle, reason: "custom_live_send", outputSession: token)
                            inFlight.ok += 1
                        } catch { inFlight.record(error) }
                    })
                }
            }
            // Let the submissions reach the transport before the link goes away.
            if !pending.isEmpty { try await Task.sleep(for: .milliseconds(4)) }
            let disconnectStart = Date()
            connection.disconnect(userInitiated: true)
            let terminal = try await rig.ble.disconnectAndWait(timeout: 8)
            disconnects.append(Date().timeIntervalSince(disconnectStart))
            for task in pending { await task.value }
            try require(terminal, "\(rig.id): churn cycle \(cycle) terminal BLE disconnect unconfirmed")
            try require(connection.connectionState == .disconnected, "\(rig.id): churn cycle \(cycle) connection state after disconnect")
            let outcome = try await connectMeasured(rig)
            reconnects.append(outcome.seconds)
            retries += outcome.retries
        }
        try require(inFlight.answered == inFlight.submitted && inFlight.unexpected == 0 && inFlight.timeouts == 0,
                    "\(rig.id): a request in flight at disconnect neither completed nor failed promptly: \(inFlight.summary) \(inFlight.samples)")
        // Only the original brightness and frame were ever sent.
        let status = try await connection.getStatus()
        try await waitFrame(rig, equals: frame, "\(rig.id) original frame after churn")
        let info = try await connection.requestReliable(.getInfo)
        try require(info.bootId == original.bootID && status.renderer?.brightness == brightness &&
                    status.renderer?.color?.uppercased() == original.status.renderer?.color?.uppercased() &&
                    status.renderer?.firmwareScrollActive != true,
                    "\(rig.id): board state changed across connect churn")
        let slowest = reconnects.max() ?? 0
        let mean = reconnects.reduce(0, +) / Double(max(1, reconnects.count))
        print("\(Self.tag) scenario=connectChurn board=\(rig.id) cycles=\(cycles) terminalDisconnectsConfirmed=\(disconnects.count) reconnects=\(reconnects.count) connectRetries=\(retries) slowestReconnectSeconds=\(slowest) meanReconnectSeconds=\(mean) fastestReconnectSeconds=\(reconnects.min() ?? 0) slowestTerminalDisconnectSeconds=\(disconnects.max() ?? 0) inFlightAtDisconnect: \(inFlight.summary) bootIdUnchanged=true elapsedSeconds=\(Date().timeIntervalSince(started))")
    }

    // MARK: - 6. Face CRUD churn

    func testFaceChurnLeavesExactOriginalLibraryAndRestore() async throws {
        try await runScenario("faceChurn", clearsScrollRAM: false) { bench in
            for rig in bench.rigs {
                let peer = try bench.peer(of: rig)
                try await self.faceChurn(rig, rounds: 6, scratch: bench.scratch)
                let peerFaces = try FaceDocument(jsonData: await peer.connection.getFaces())
                try self.require(peerFaces == peer.original?.faces, "\(rig.id): face churn changed peer \(peer.id)'s library")
                try await self.assertSameBoot(rig, "after face churn")
            }
        }
    }

    private func faceChurn(_ rig: Rig, rounds: Int, scratch: URL) async throws {
        let connection = rig.connection
        let original = try XCTUnwrap(rig.original)
        let originalFrame = try XCTUnwrap(PackedFrame(hex94: original.frameHex))
        try require(original.faces.faces.count + 2 <= RinaLinkConstants.maxFaces, "\(rig.id): face churn needs two free face slots")
        let library = FaceLibraryModel(localStore: LocalFaceStore(fileURL: scratch.appendingPathComponent("churn-faces-\(rig.id).json")))
        try require(await library.reload(connection: connection), "\(rig.id): face list: \(library.errorMessage ?? "failed")")
        let originalIDs = original.faces.sortedFaces.map(\.id)
        var writes = 0
        var refusedOverlaps = 0
        let started = Date()
        for round in 0..<rounds {
            let idA = "user_" + UUID().uuidString.lowercased()
            let idB = "user_" + UUID().uuidString.lowercased()
            rig.temporaryFaceIDs.formUnion([idA, idB])
            let nameA = "\(rig.temporaryFacePrefix) A\(round)"
            let nameB = "\(rig.temporaryFacePrefix) B\(round)"
            var frame = makeFrame(50_000 + round * 16)
            var outcome = await library.save(.init(id: idA, name: nameA, type: "custom", frameHex: frame.hex94), createOnly: true, connection: connection)
            try require(outcome == .saved(id: idA), "\(rig.id): round \(round) create A: \(library.errorMessage ?? "\(outcome)")")
            writes += 1
            // Back-to-back overwrites of the same id, each guarded by the previous content.
            for update in 0..<3 {
                let next = makeFrame(50_000 + round * 16 + 1 + update)
                outcome = await library.save(.init(id: idA, name: nameA, type: "custom", frameHex: next.hex94,
                                                   expect: FaceExpectation(name: nameA, frameHex: frame.hex94)), connection: connection)
                try require(outcome == .saved(id: idA), "\(rig.id): round \(round) update \(update): \(library.errorMessage ?? "\(outcome)")")
                frame = next
                writes += 1
            }
            // A second save issued while the first is on the wire is refused by
            // the model, so the board keeps exactly the first one's content.
            let winnerFrame = makeFrame(50_000 + round * 16 + 5)
            let loserFrame = makeFrame(50_000 + round * 16 + 6)
            let baseline = FaceExpectation(name: nameA, frameHex: frame.hex94)
            let winner = Task { @MainActor in
                await library.save(.init(id: idA, name: nameA, type: "custom", frameHex: winnerFrame.hex94, expect: baseline), connection: connection)
            }
            let admission = Date().addingTimeInterval(3)
            while !library.isSaving, Date() < admission { await Task.yield() }
            try require(library.isSaving, "\(rig.id): harness first overlapping save was not admitted")
            let loser = await library.save(.init(id: idA, name: nameA, type: "custom", frameHex: loserFrame.hex94, expect: baseline), connection: connection)
            let winnerOutcome = await winner.value
            try require(loser == .failed && winnerOutcome == .saved(id: idA),
                        "\(rig.id): round \(round) overlapping saves: first=\(winnerOutcome) second=\(loser)")
            frame = winnerFrame
            writes += 1
            refusedOverlaps += 1
            let storedA = try XCTUnwrap(library.face(id: idA, in: .board))
            try require(await library.rename(storedA, to: nameA + " r", in: .board, connection: connection),
                        "\(rig.id): round \(round) rename: \(library.errorMessage ?? "failed")")
            writes += 1
            let frameB = makeFrame(50_000 + round * 16 + 9)
            outcome = await library.save(.init(id: idB, name: nameB, type: "custom", frameHex: frameB.hex94), createOnly: true, connection: connection)
            try require(outcome == .saved(id: idB), "\(rig.id): round \(round) create B: \(library.errorMessage ?? "\(outcome)")")
            writes += 1
            // The board itself, not the model's cache.
            let board = try FaceDocument(jsonData: await connection.getFaces())
            let boardA = try XCTUnwrap(board.faces.first { $0.id == idA })
            let boardB = try XCTUnwrap(board.faces.first { $0.id == idB })
            try require(boardA.name == nameA + " r" && boardA.packedFrame == frame && boardB.name == nameB && boardB.packedFrame == frameB &&
                        board.faces.count == original.faces.faces.count + 2 && Array(board.sortedFaces.map(\.id).prefix(originalIDs.count)) == originalIDs,
                        "\(rig.id): round \(round) board readback of temporary faces")
            let faceA = try XCTUnwrap(library.face(id: idA, in: .board))
            try require(await library.delete(faceA, from: .board, connection: connection), "\(rig.id): round \(round) delete A: \(library.errorMessage ?? "failed")")
            let faceB = try XCTUnwrap(library.face(id: idB, in: .board))
            try require(await library.delete(faceB, from: .board, connection: connection), "\(rig.id): round \(round) delete B: \(library.errorMessage ?? "failed")")
            writes += 2
        }
        let elapsed = Date().timeIntervalSince(started)
        let raw = try await connection.getFaces()
        let after = try FaceDocument(jsonData: raw)
        let temporaryLeft = after.faces.filter { rig.temporaryFaceIDs.contains($0.id) || $0.name.hasPrefix(rig.temporaryFacePrefix) }
        try require(temporaryLeft.isEmpty, "\(rig.id): temporary faces left behind: \(temporaryLeft.map(\.id))")
        try require(after.sortedFaces.map(\.id) == originalIDs && after.sortedFaces.map(\.order) == original.faces.sortedFaces.map(\.order) &&
                    after.sortedFaces.map(\.packedFrame) == original.faces.sortedFaces.map(\.packedFrame) &&
                    after.sortedFaces.map(\.name) == original.faces.sortedFaces.map(\.name),
                    "\(rig.id): face ids/order/bitmaps/names differ from the original library")
        try require(after == original.faces, "\(rig.id): saved-face document differs from the original")
        let actualJSON = try JSONSerialization.jsonObject(with: raw) as? NSDictionary
        let originalJSON = try JSONSerialization.jsonObject(with: original.rawFaces) as? NSDictionary
        let rawEqual = actualJSON != nil && actualJSON == originalJSON
        let status = try await connection.getStatus()
        try require(try await readFrame(rig) == originalFrame, "\(rig.id): face churn changed the displayed frame")
        try require(writes >= 50, "\(rig.id): only \(writes) face writes ran")
        print("\(Self.tag) scenario=faceChurn board=\(rig.id) rounds=\(rounds) boardWrites=\(writes) refusedOverlappingSaves=\(refusedOverlaps) writesPerSecond=\(Double(writes) / elapsed) elapsedSeconds=\(elapsed) temporaryFacesLeft=0 documentEqualsOriginal=true rawJSONEqualsOriginal=\(rawEqual) facesGeneration=\(status.facesGeneration.map(String.init) ?? "n/a") autoFaceCount=\(status.renderer?.autoFaceCount.map(String.init) ?? "n/a") autoFaceIndex=\(status.renderer?.autoFaceIndex.map(String.init) ?? "n/a") displayedFrameUnchanged=true")
    }

    // MARK: - 7. Two boards, different workloads

    func testSimultaneousFrameStreamAndScrollStayIndependentAndRestore() async throws {
        try await runScenario("dualWorkload", clearsScrollRAM: true) { bench in
            try await self.dualWorkload(streamer: bench.rigs[0], scroller: bench.rigs[1], seedBase: 120_000)
            try await self.dualWorkload(streamer: bench.rigs[1], scroller: bench.rigs[0], seedBase: 150_000)
            for rig in bench.rigs { try await self.assertSameBoot(rig, "after dual workloads") }
        }
    }

    private func dualWorkload(streamer: Rig, scroller: Rig, seedBase: Int) async throws {
        let text = TextViewModel()
        defer { text.releaseOutput(); text.suspendPreviewLoop() }
        text.text = "RINA 370 DUAL WORKLOAD 璃奈板 双板不同负载 \(scroller.id.suffix(4))"
        text.requestedFps = 20
        await text.send(connection: scroller.connection)
        try require(text.errorMessage == nil, "\(scroller.id): dual workload text upload: \(text.errorMessage ?? "")")
        let timelineID = try XCTUnwrap(text.boundTimelineId)
        try await forceLoop(scroller)
        let scrollerBefore = try await scroller.connection.getStatus()
        let scrollerCarrier = scroller.connection.carrierGeneration
        let rates = [10, 60, 20, 30]
        let streamSeconds = 26.0
        let stream = Task { @MainActor () -> Result<StreamResult, Error> in
            do { return .success(try await self.frameStream(streamer, seconds: streamSeconds, seedBase: seedBase, label: "whilePeerScrolls")) }
            catch { return .failure(error) }
        }
        var measured: [String] = []
        var measurements = 0
        do {
            let streamStart = Date()
            for fps in rates where Date().timeIntervalSince(streamStart) < streamSeconds - 6 {
                text.setRequestedFps(Double(fps), connection: scroller.connection)
                let actual = try await measureScrollRate(scroller, timeline: timelineID, fps: fps, duration: 2.5)
                measured.append("\(fps):\(actual)")
                measurements += 1
                // The streaming board must never pick up the peer's scroll.
                let streamerStatus = try await streamer.connection.getStatus()
                try require(streamerStatus.renderer?.firmwareScrollActive != true && streamerStatus.renderer?.outputMode != "text",
                            "\(streamer.id): frame-streaming board entered scroll playback")
            }
        } catch {
            stream.cancel()
            _ = await stream.value
            throw error
        }
        let result = try await stream.value.get()
        try require(measurements >= 2, "harness: only \(measurements) scroll rates were measured during the stream")
        // Streamer: its own newest frame, no scroll, not the peer's timeline.
        try await waitFrame(streamer, equals: result.finalFrame, "\(streamer.id) final stream frame while peer scrolls")
        let streamerMeta = try await streamer.connection.getScrollMeta()
        try require(streamerMeta.firmwareScrollActive != true && streamerMeta.scrollTimelineId != timelineID,
                    "\(streamer.id): streaming board reports the scrolling peer's timeline")
        // Scroller: still playing the same timeline, untouched settings, same carrier.
        let scrollerStatus = try await scroller.connection.getStatus()
        let scrollerMeta = try await scroller.connection.getScrollMeta()
        try require(scrollerStatus.renderer?.firmwareScrollActive == true && scrollerStatus.renderer?.firmwareScrollPaused == false &&
                    scrollerMeta.scrollTimelineId == timelineID && scrollerStatus.renderer?.outputMode == "text" &&
                    scrollerStatus.renderer?.brightness == scrollerBefore.renderer?.brightness &&
                    scrollerStatus.renderer?.color == scrollerBefore.renderer?.color &&
                    scroller.connection.carrierGeneration == scrollerCarrier && text.errorMessage == nil,
                    "\(scroller.id): scroll playback was disturbed by the peer's frame stream: \(text.errorMessage ?? "")")
        try require(try await readFrame(scroller) != result.finalFrame, "\(scroller.id): scrolling board shows the streaming peer's frame")
        await text.stop(connection: scroller.connection)
        try require((try await scroller.connection.getStatus()).renderer?.firmwareScrollActive == false, "\(scroller.id): dual workload scroll stop")
        try await Task.sleep(for: .milliseconds(200)) // stop_scroll restores an idle face after 90 ms.
        print("\(Self.tag) scenario=dualWorkload streamer=\(streamer.id) scroller=\(scroller.id) streamSubmitted=\(result.submitted) streamAcknowledged=\(result.acked) streamAckedFPS=\(result.ackedFPS) scrollRequestedFPS:measuredPhysicalFPS=\(measured.joined(separator: ",")) scrollTimelineUnchanged=true streamerFinalFrameVerified=true")
    }

    /// Board-clock scroll rate between two rate-eligible presentation samples.
    private func measureScrollRate(_ rig: Rig, timeline: String, fps: Int, duration: TimeInterval) async throws -> Double {
        let interval = ScrollRasterizer.intervalMs(forFps: fps)
        let expected = 1000.0 / Double(interval)
        try await wait("\(rig.id) scroll retuned to \(fps) FPS", timeout: 8) {
            let sample = try await rig.connection.getPreviewSync()
            return sample.scrollTimelineId == timeline && sample.scrollIntervalMs == interval && sample.rateEligible == true &&
                sample.firmwareScrollActive == true && sample.firmwareScrollPaused == false
        }
        var first: PreviewSync?
        var last: PreviewSync?
        let deadline = Date().addingTimeInterval(duration)
        repeat {
            let sample = try await rig.connection.getPreviewSync()
            try require(sample.scrollTimelineId == timeline && sample.scrollIntervalMs == interval &&
                        sample.firmwareScrollActive == true && sample.firmwareScrollPaused == false,
                        "\(rig.id): scroll lost its timeline/interval or paused at \(fps) FPS")
            if sample.rateEligible == true {
                if first == nil { first = sample }
                last = sample
            }
            try await Task.sleep(for: .milliseconds(150))
        } while Date() < deadline
        let begin = try XCTUnwrap(first), end = try XCTUnwrap(last)
        let elapsedUs = try XCTUnwrap(end.presentedAtUs) - XCTUnwrap(begin.presentedAtUs)
        let advances = try XCTUnwrap(end.scrollAdvanceSeq) &- XCTUnwrap(begin.scrollAdvanceSeq)
        try require(elapsedUs > 0 && advances >= 2, "\(rig.id): insufficient scroll tick evidence at \(fps) FPS")
        let actual = Double(advances) * 1_000_000 / Double(elapsedUs)
        try require(abs(actual - expected) / expected <= 0.15,
                    "\(rig.id): measured \(actual) FPS while the peer streamed, expected \(expected) from \(interval) ms; advances=\(advances) elapsedUs=\(elapsedUs)")
        return actual
    }

    // MARK: - 8. Group thrash

    func testGroupModeAndPlaybackThrashKeepsMembersConsistentAndRestore() async throws {
        try await runScenario("groupThrash", clearsScrollRAM: true) { bench in
            try await self.groupThrash(bench, rounds: 6)
            try await self.singleControlAfterGroup(bench)
            for rig in bench.rigs { try await self.assertSameBoot(rig, "after group thrash") }
        }
    }

    private func groupThrash(_ bench: Bench, rounds: Int) async throws {
        let rigs = bench.rigs
        let coordinator = bench.coordinator
        try require(rigs.allSatisfy { $0.connection.supports(.groupStart) && $0.connection.supports(.scrollViewport) &&
                                      $0.connection.supports(.clockSample) && $0.connection.supports(.group60Fps) },
                    "Both boards must advertise the board-group capabilities")
        let created = bench.groups.create(name: "Temporary extra stress group")
        for rig in rigs { try bench.groups.addMember(groupID: created.id, member: .init(physicalBoardID: rig.id, displayName: rig.id)) }
        let started = Date()
        var modeChanges = 0
        var plays = 0
        var stops = 0
        var settingsBursts = 0
        for round in 0..<rounds {
            let mode: BoardGroup.Mode = round % 2 == 0 ? .mirror : .stitched
            // Rapid mirror <-> stitched flips with nothing awaited between them.
            for flip in 0..<5 {
                bench.groups.setMode(id: created.id, mode: (flip % 2 == 0) == (mode == .mirror) ? .mirror : .stitched)
                modeChanges += 1
            }
            if mode == .stitched { try bench.groups.setGap(groupID: created.id, afterSlot: 0, columns: 2) }
            let group = try XCTUnwrap(bench.groups.groups.first { $0.id == created.id })
            try require(group.mode == mode, "harness: group mode after flips")
            bench.activeGroup = group
            bench.selection.target = .group(group.id)
            // The board the pages show, one of the group's members: what is
            // asked of it goes to every member alike.
            let shown = bench.sessions.active.connection
            try require(rigs.contains { $0.connection === shown }, "harness: the shown board is not a group member")
            let text = "RINA GROUP \(mode.rawValue.uppercased()) \(round) 璃奈板"

            // Start/stop repeatedly; the last start keeps playing.
            for start in 0..<2 {
                try await coordinator.play(group: group, text: text, fps: 20, loop: true)
                plays += 1
                try require(coordinator.isPlaying && coordinator.activeGroupID == group.id, "\(mode) round \(round): group play \(start) not active")
                for rig in rigs {
                    try await wait("\(mode) round \(round) \(rig.id) group-timed playback \(start)") {
                        let meta = try await rig.connection.getScrollMeta()
                        return meta.groupTimed == true && meta.uploadComplete == true && meta.firmwareScrollActive == true
                    }
                }
                if start == 0 {
                    await coordinator.stop(group: group)
                    stops += 1
                    for rig in rigs {
                        try require((try await rig.connection.getStatus()).renderer?.firmwareScrollActive != true, "\(mode) round \(round) \(rig.id): group stop readback")
                    }
                }
            }
            let timeline = try XCTUnwrap(coordinator.debugTimelineId)

            // Settings burst while the group plays: every member gets the
            // newest value and the playback is not superseded.
            let controls = groupControlCenterModel(
                group: group.id, sessions: bench.sessions, groups: bench.groups, defaults: bench.defaults)
            var brightness = 0
            var color = ""
            for burst in 0..<6 {
                brightness = 24 + (round * 6 + burst) % 30
                color = (round + burst) % 2 == 0 ? "#4477AA" : "#AA4477"
                controls.setBrightness(brightness, connection: shown)
                await controls.setColor(hex: color, connection: shown)
                settingsBursts += 1
            }
            for rig in rigs {
                try await wait("\(mode) round \(round) \(rig.id) group settings during playback") {
                    let renderer = try await rig.connection.getStatus().renderer
                    return renderer?.brightness == brightness && renderer?.color?.uppercased() == color
                }
            }
            controls.connectionChanged()
            try require(coordinator.isPlaying && coordinator.debugTimelineId == timeline, "\(mode) round \(round): settings burst superseded group playback")
            for rig in rigs {
                let meta = try await rig.connection.getScrollMeta()
                try require(meta.groupTimed == true && meta.firmwareScrollActive == true && meta.scrollTimelineId == timeline,
                            "\(mode) round \(round) \(rig.id): settings burst disturbed group-timed playback")
            }

            // Rate burst: the last requested rate wins on every member.
            let finalFps = round % 2 == 0 ? 30 : 60
            try await rapidGroupRates(group, coordinator: coordinator, finalFps: finalFps)
            let interval = ScrollRasterizer.intervalMs(forFps: finalFps)
            for rig in rigs {
                try await wait("\(mode) round \(round) \(rig.id) group rate \(finalFps)") {
                    let meta = try await rig.connection.getScrollMeta()
                    return meta.scrollIntervalMs == interval && meta.groupTimed == true && meta.scrollTimelineId == timeline
                }
            }

            // Pause + step: every member holds its exact window of the shared bitmap.
            await coordinator.pause(group: group)
            try require(coordinator.isPaused, "\(mode) round \(round): group pause not accepted")
            await coordinator.step(group: group, direction: 3)
            let snapshot = try XCTUnwrap(coordinator.playbackSnapshot)
            let pausedIndex = coordinator.pausedFrame
            for (slot, member) in snapshot.memberOrder.enumerated() {
                let rig = try XCTUnwrap(rigs.first { $0.id == member.physicalBoardID })
                let expected = GroupScrollBitmap.frame(bitmap: snapshot.bitmap, viewportX: snapshot.viewportXs[slot], frameIndex: pausedIndex)
                try await waitFrame(rig, equals: expected, "\(mode) round \(round) \(rig.id) paused group window \(pausedIndex)")
                try require((try await rig.connection.getScrollMeta()).firmwareScrollPaused == true, "\(mode) round \(round) \(rig.id): group pause readback")
            }
            await coordinator.resume(group: group)
            try require(coordinator.isPlaying && !coordinator.isPaused, "\(mode) round \(round): group resume")
            for rig in rigs {
                try await wait("\(mode) round \(round) \(rig.id) group resumed") {
                    let meta = try await rig.connection.getScrollMeta()
                    return meta.groupTimed == true && meta.firmwareScrollPaused == false && meta.firmwareScrollActive == true
                }
            }

            if round % 2 == 1 {
                // A face-editor frame takes the whole group over.
                let editor = ControlViewModel(draftStorage: DraftStorage(directory: bench.scratch.appendingPathComponent("group-editor-\(round)")))
                editor.livePreview = false
                editor.clear(connection: shown)
                editor.toggle(led: (round * 11 + 5) % 370, connection: shown)
                editor.toggle(led: (round * 17 + 190) % 370, connection: shown)
                await editor.send(connection: shown)
                try require(editor.errorMessage == nil && editor.wasSent(in: shown), "\(mode) round \(round): group editor takeover: \(editor.errorMessage ?? "unconfirmed")")
                let expected = editor.draftFrame
                for rig in rigs {
                    try await waitFrame(rig, equals: expected, "\(mode) round \(round) \(rig.id) editor frame over group playback", timeout: 5)
                    try require((try await rig.connection.getStatus()).renderer?.firmwareScrollActive != true,
                                "\(mode) round \(round) \(rig.id): group scroll survived a control frame")
                }
                try require(!coordinator.isPlaying && !coordinator.isPaused, "\(mode) round \(round): coordinator still claims playback after a control takeover")
                editor.releaseOutput()
            } else {
                await coordinator.stop(group: group)
                stops += 1
                for rig in rigs {
                    try require((try await rig.connection.getStatus()).renderer?.firmwareScrollActive != true, "\(mode) round \(round) \(rig.id): final group stop readback")
                }
            }
            try require(bench.sessions.arbiter.sendErrors.isEmpty, "\(mode) round \(round): group member send errors")
            bench.selection.target = .single
            bench.activeGroup = nil
            for rig in rigs {
                let status = try await rig.connection.getStatus()
                try require(rig.connection.connectionState == .connected && status.renderer?.brightness == brightness &&
                            status.renderer?.color?.uppercased() == color && status.renderer?.firmwareScrollActive != true,
                            "\(mode) round \(round) \(rig.id): member state after the round")
            }
            print("\(Self.tag) scenario=groupThrash round=\(round + 1) mode=\(mode.rawValue) playsSoFar=\(plays) stopsSoFar=\(stops) pausedWindowIndex=\(pausedIndex) finalFPS=\(finalFps) bothMembersVerified=true")
        }
        bench.groups.remove(id: created.id)
        print("\(Self.tag) scenario=groupThrash boards=both rounds=\(rounds) modeChanges=\(modeChanges) groupPlays=\(plays) groupStops=\(stops) settingsBurstEditsDuringPlayback=\(settingsBursts) controlTakeovers=\(rounds / 2) elapsedSeconds=\(Date().timeIntervalSince(started))")
    }

    private func rapidGroupRates(_ group: BoardGroup, coordinator: BoardGroupCoordinator, finalFps: Int) async throws {
        // Ensure the first request reaches its clock-sampling await before
        // subsequent calls coalesce into the coordinator's pending intent.
        let admitted = Flag()
        let first = Task { @MainActor in
            admitted.raised = true
            await coordinator.updatePlayback(group: group, fps: 10, loop: true)
        }
        while !admitted.raised { await Task.yield() }
        for edit in [60, 10, 20, 40, 60, finalFps] { await coordinator.updatePlayback(group: group, fps: edit, loop: true) }
        await first.value
        try require(coordinator.isPlaying, "\(group.mode): rapid rate edits lost group playback")
    }

    private func singleControlAfterGroup(_ bench: Bench) async throws {
        bench.selection.target = .single
        for (slot, rig) in bench.rigs.enumerated() {
            let peer = try bench.peer(of: rig)
            // Let any last queued item drain before sampling the held peer.
            try await Task.sleep(for: .milliseconds(400))
            let peerFrame = try await readFrame(peer)
            let peerStatus = try await peer.connection.getStatus()
            bench.sessions.select(rig.session)
            let editor = ControlViewModel(draftStorage: DraftStorage(directory: bench.scratch.appendingPathComponent("after-group-\(rig.id)")))
            editor.livePreview = false
            editor.clear(connection: rig.connection)
            editor.toggle(led: 40 + slot * 90, connection: rig.connection)
            editor.toggle(led: 300 - slot * 70, connection: rig.connection)
            await editor.send(connection: rig.connection)
            try require(editor.errorMessage == nil && editor.wasSent(in: rig.connection), "\(rig.id): single editor after group: \(editor.errorMessage ?? "unconfirmed")")
            try await waitFrame(rig, equals: editor.draftFrame, "\(rig.id) single frame after group")
            let brightness = 31 + slot * 6
            let color = slot == 0 ? "#2E8B57" : "#8B2E57"
            let controls = BoardControlCenterModel()
            controls.setBrightness(brightness, connection: rig.connection)
            await controls.setColor(hex: color, connection: rig.connection)
            try await wait("\(rig.id) single settings after group") {
                let renderer = try await rig.connection.getStatus().renderer
                return renderer?.brightness == brightness && renderer?.color?.uppercased() == color
            }
            controls.connectionChanged()
            editor.releaseOutput()
            try await Task.sleep(for: .milliseconds(400))
            let peerAfter = try await peer.connection.getStatus()
            try require(try await readFrame(peer) == peerFrame && peerAfter.renderer?.brightness == peerStatus.renderer?.brightness &&
                        peerAfter.renderer?.color == peerStatus.renderer?.color,
                        "\(rig.id): single-board control still mirrors to \(peer.id) after the group target ended")
            print("\(Self.tag) scenario=groupThrash board=\(rig.id) singleControlAfterGroup=true peerHeld=true")
        }
    }

    // MARK: - Scenario scaffold

    private func runScenario(_ scenario: String, clearsScrollRAM: Bool,
                             _ body: @MainActor (Bench) async throws -> Void) async throws {
        let environment = ProcessInfo.processInfo.environment
        func enabled(_ key: String) -> Bool {
            environment[key] == "1" || environment["TEST_RUNNER_\(key)"] == "1"
        }
        guard enabled("RINA_MAC_HARDWARE_TESTS"), enabled("RINA_MAC_STRESS_TESTS"), enabled("RINA_MAC_EXTRA_STRESS") else {
            throw XCTSkip("Set TEST_RUNNER_RINA_MAC_HARDWARE_TESTS=1, TEST_RUNNER_RINA_MAC_STRESS_TESTS=1 and TEST_RUNNER_RINA_MAC_EXTRA_STRESS=1; run serially")
        }
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("rina-extra-stress-\(UUID())")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let suiteName = "rina.mac.extra.stress.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: scratch)
        }
        let sessions = BoardSessionStore()
        let scanner = try XCTUnwrap(sessions.scanner as? BLETransport)
        let rigs = try boardIDs.map { try Rig(id: $0, session: sessions.session(for: $0, name: "RinaBoard-\($0)")) }
        let groups = BoardGroupStore(defaults: defaults)
        let coordinator = BoardGroupCoordinator(store: groups, sessions: sessions)
        let selection = BoardSelectionStore(
            groups: groups, sessions: sessions, boards: BoardStore(defaults: defaults),
            defaults: defaults, lastBoardID: nil
        )
        sessions.arbiter.scope = { selection.outputMembers }
        let bench = Bench(scenario: scenario, scratch: scratch, sessions: sessions, scanner: scanner, rigs: rigs,
                          groups: groups, coordinator: coordinator, selection: selection, defaults: defaults)
        let started = Date()
        var testError: Error?
        do {
            try await connect(rigs, scanner: scanner)
            for rig in rigs { rig.original = try await snapshot(rig) }
            // Kept after the run for manual recovery: telemetry and faces only.
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let recoveryURL = FileManager.default.temporaryDirectory.appendingPathComponent("rina-extra-stress-originals-\(scenario).json")
            try encoder.encode(rigs.compactMap(\.original)).write(to: recoveryURL, options: .atomic)
            print("\(Self.tag) scenario=\(scenario) recoverySnapshot=\(recoveryURL.path)")
            for rig in rigs { try admit(rig) }
            for rig in rigs {
                let before = try await health(rig)
                rig.healthBefore = before
                print("\(Self.tag) scenario=\(scenario) board=\(rig.id) health=before \(describe(before))")
            }
            for rig in rigs { rig.touched = true } // Arm before any potentially applied write.
            try await body(bench)
            print("\(Self.tag) scenario=\(scenario) bodyCompleted=true bodySeconds=\(Date().timeIntervalSince(started))")
        } catch {
            testError = error
            print("\(Self.tag) scenario=\(scenario) FAIL \(error.localizedDescription)")
        }

        // Uncancelled cleanup still runs when the scenario throws or the test
        // is cancelled. App producers stop before any board is restored.
        let cleanup = Task.detached { @MainActor in
            bench.selection.target = .single
            if let group = bench.activeGroup {
                let current = bench.groups.groups.first { $0.id == group.id } ?? group
                await bench.coordinator.stop(group: current)
            }
            bench.coordinator.stopIdentifyLoop()
            scanner.stopScan()
            var failures: [String] = []
            for rig in rigs {
                if rig.touched, let original = rig.original {
                    var ready = true
                    if rig.connection.connectionState != .connected || rig.connection.boardIdentity != rig.id {
                        do { _ = try await self.connectMeasured(rig) }
                        catch {
                            ready = false
                            failures.append("\(rig.id): cleanup could not reach the board: \(error.localizedDescription)")
                        }
                    }
                    if ready {
                        do {
                            let after = try await self.health(rig)
                            print("\(Self.tag) scenario=\(scenario) board=\(rig.id) health=after \(self.describe(after)) \(self.describeDelta(rig.healthBefore, after))")
                            if after.bootID != original.bootID {
                                failures.append("\(rig.id): UNEXPECTED REBOOT during \(scenario): bootId \(original.bootID) -> \(after.bootID); the board crashed")
                            } else if let earlier = rig.healthBefore?.uptimeMs, let later = after.uptimeMs, later < earlier {
                                failures.append("\(rig.id): UNEXPECTED REBOOT during \(scenario): uptime went back from \(earlier) ms to \(later) ms")
                            }
                        } catch { failures.append("\(rig.id): health after \(scenario): \(error.localizedDescription)") }
                        do {
                            try await self.restore(rig, original: original)
                            if clearsScrollRAM {
                                var rebootFailure: Error?
                                do { try await self.clearTestRAMAndReconnect(rig, original: original) }
                                catch { rebootFailure = error }
                                // Runtime colour/brightness/frame are not persisted by a reboot.
                                try await self.restore(rig, original: original)
                                if let rebootFailure { throw rebootFailure }
                            }
                        } catch { failures.append("\(rig.id): restoration: \(error.localizedDescription)") }
                    }
                }
                rig.connection.disconnect(userInitiated: true)
                do {
                    let terminal = try await rig.ble.disconnectAndWait(timeout: 8)
                    if !terminal { failures.append("\(rig.id): terminal BLE disconnect unconfirmed") }
                    print("\(Self.tag) scenario=\(scenario) board=\(rig.id) terminalDisconnectConfirmed=\(terminal)")
                } catch { failures.append("\(rig.id): disconnect: \(error.localizedDescription)") }
            }
            return failures
        }
        let failures = await cleanup.value
        for failure in failures { XCTFail(failure) }
        print("\(Self.tag) scenario=\(scenario) finished=true passed=\(testError == nil && failures.isEmpty) totalSeconds=\(Date().timeIntervalSince(started))")
        if let testError { throw testError }
        try require(failures.isEmpty, failures.joined(separator: "; "))
    }

    private func require(_ condition: Bool, _ message: String) throws {
        guard condition else { throw Failure(message: message) }
    }
    private func wait(_ label: String, timeout: TimeInterval = 8,
                      condition: @MainActor () async throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            try Task.checkCancellation()
            if try await condition() { return }
            try require(Date() < deadline, "Timed out: \(label)")
            try await Task.sleep(for: .milliseconds(50))
        }
    }
    /// `getFrame()` discards a reply when the output lease changed while it was
    /// in flight. That is a property of the read, not of the board, so retry.
    private func readFrame(_ rig: Rig) async throws -> PackedFrame {
        for _ in 0..<3 {
            do { return try await rig.connection.getFrame() }
            catch is CancellationError {
                try Task.checkCancellation()
                try await Task.sleep(for: .milliseconds(40))
            }
        }
        return try await rig.connection.getFrame()
    }
    /// The firmware publishes a queued frame at most every 33 ms, so a
    /// readback right after an acknowledgement may still be one frame behind.
    private func waitFrame(_ rig: Rig, equals expected: PackedFrame, _ label: String, timeout: TimeInterval = 3) async throws {
        try await wait(label, timeout: timeout) { try await self.readFrame(rig) == expected }
    }
    private func makeFrame(_ seed: Int) -> PackedFrame {
        var frame = PackedFrame()
        for led in [seed % 370, (seed * 7 + 131) % 370, (seed * 13 + 251) % 370, ((seed / 370) * 17 + 5) % 370] {
            frame.set(led)
        }
        return frame
    }

    private func connect(_ rigs: [Rig], scanner: BLETransport) async throws {
        try await wait("Bluetooth scan readiness", timeout: 35) {
            try self.require(CBManager.authorization != .denied && CBManager.authorization != .restricted, "Mac host Bluetooth permission denied")
            if !scanner.isScanning { scanner.startScan() }
            return scanner.isScanning
        }
        try await wait("Exact two physical advertisements", timeout: 35) {
            rigs.allSatisfy { rig in scanner.discoveredPeripherals.contains { $0.advertisedName == "RinaBoard-\(rig.id)" } }
        }
        for rig in rigs {
            rig.ble.peripheralIdentifier = try XCTUnwrap(scanner.discoveredPeripherals.first { $0.advertisedName == "RinaBoard-\(rig.id)" }?.id)
        }
        scanner.stopScan()
        for rig in rigs {
            try require(await rig.connection.connect(using: rig.ble), "\(rig.id): production BLE handshake: \(rig.connection.lastError ?? "failed")")
            try require(rig.connection.boardIdentity == rig.id && rig.connection.transportKind == .bluetooth, "\(rig.id): physical identity/carrier mismatch")
        }
        try require(rigs.allSatisfy { $0.connection.connectionState == .connected }, "Both independent BLE carriers must stay ready")
    }
    /// One production connect, timed. A failed attempt is torn down to a
    /// terminal disconnect and retried at most twice; retries are reported.
    private func connectMeasured(_ rig: Rig, attempts: Int = 3) async throws -> (seconds: TimeInterval, retries: Int) {
        let started = Date()
        var lastError = "failed"
        for attempt in 0..<attempts {
            if await rig.connection.connect(using: rig.ble) {
                try require(rig.connection.boardIdentity == rig.id && rig.connection.transportKind == .bluetooth,
                            "\(rig.id): reconnect reached \(rig.connection.boardIdentity ?? "nil")")
                return (Date().timeIntervalSince(started), attempt)
            }
            lastError = rig.connection.lastError ?? "failed"
            print("\(Self.tag) board=\(rig.id) connectAttempt=\(attempt + 1) failed=\(lastError)")
            rig.connection.disconnect(userInitiated: true)
            _ = try? await rig.ble.disconnectAndWait(timeout: 8)
            try await Task.sleep(for: .milliseconds(500))
        }
        throw Failure(message: "\(rig.id): BLE reconnect failed \(attempts) times: \(lastError)")
    }

    private func snapshot(_ rig: Rig) async throws -> Original {
        let connection = rig.connection
        let status = try await connection.getStatus()
        let frame = try await connection.getFrame()
        let rawFaces = try await connection.getFaces()
        let faces = try FaceDocument(jsonData: rawFaces)
        let scroll = try await connection.getScrollMeta()
        let info = try await connection.requestReliable(.getInfo)
        let bootID = try XCTUnwrap(info.bootId)
        try require(!bootID.isEmpty, "\(rig.id): boot identity snapshot")
        return Original(id: rig.id, status: status, frameHex: frame.hex94, faces: faces, rawFaces: rawFaces, scroll: scroll,
                        name: info.name, customName: info.customName, bootID: bootID)
    }
    /// Refuses to write anything unless the original state can be put back.
    private func admit(_ rig: Rig) throws {
        let original = try XCTUnwrap(rig.original)
        let renderer = try XCTUnwrap(original.status.renderer)
        try require(rig.connection.boardIdentity == rig.id && original.status.wifi?.boardId?.uppercased() == rig.id &&
                    rig.connection.transportKind == .bluetooth, "\(rig.id): exact physical BLE identity")
        try require(["manual", "auto"].contains(renderer.mode ?? "") && renderer.firmwareScrollActive != true &&
                    renderer.firmwareScrollPaused != true && original.scroll.firmwareScrollActive != true &&
                    !["text", "video", "performance", "lipSync"].contains(renderer.outputMode ?? ""),
                    "\(rig.id): original output is not the safely restorable manual/auto state; refusing to run")
        try require((original.scroll.frameCount ?? 0) == 0,
                    "\(rig.id): a resident scroll timeline cannot be backed up; refusing to replace it")
        _ = try XCTUnwrap(renderer.brightness)
        _ = try XCTUnwrap(renderer.color)
        _ = try XCTUnwrap(renderer.autoIntervalMs)
        _ = try XCTUnwrap(PackedFrame(hex94: original.frameHex))
        try require(!original.faces.faces.isEmpty && original.faces.faces.allSatisfy { $0.packedFrame != nil } &&
                    Set(original.faces.faces.map(\.id)).count == original.faces.faces.count,
                    "\(rig.id): saved-face backup is incomplete; refusing to run")
    }

    private func health(_ rig: Rig) async throws -> Health {
        let info: DeviceInfo = try await rig.connection.requestReliableDecoding(.getInfo)
        let status = try await rig.connection.getStatus()
        return Health(bootID: try XCTUnwrap(info.bootId), heapFree: info.heapFree, psramFree: info.psramFree,
                      uptimeMs: info.uptimeMs ?? status.uptimeMs, ledRefreshFail: status.renderer?.ledRefreshFail,
                      ledRefreshMaxUs: status.renderer?.ledRefreshMaxUs, framesAccepted: status.stats?.framesAccepted,
                      framesRejected: status.stats?.framesRejected, framesDropped: status.stats?.framesDropped,
                      commandsAccepted: status.stats?.commandsAccepted, commandsRejected: status.stats?.commandsRejected)
    }
    private func describe(_ health: Health) -> String {
        func text(_ value: Int?) -> String { value.map(String.init) ?? "n/a" }
        return "bootId=\(health.bootID) heapFree=\(text(health.heapFree)) minFreeHeap=n/a(notReportedByFirmware) psramFree=\(text(health.psramFree)) uptimeMs=\(text(health.uptimeMs)) ledRefreshFail=\(text(health.ledRefreshFail)) ledRefreshMaxUs=\(text(health.ledRefreshMaxUs)) framesAccepted=\(text(health.framesAccepted)) framesRejected=\(text(health.framesRejected)) framesDropped=\(text(health.framesDropped)) commandsAccepted=\(text(health.commandsAccepted)) commandsRejected=\(text(health.commandsRejected))"
    }
    private func describeDelta(_ before: Health?, _ after: Health) -> String {
        func delta(_ later: Int?, _ earlier: Int?) -> String {
            guard let later, let earlier else { return "n/a" }
            return String(later - earlier)
        }
        return "bootIdUnchanged=\(before?.bootID == after.bootID) heapFreeDelta=\(delta(after.heapFree, before?.heapFree)) psramFreeDelta=\(delta(after.psramFree, before?.psramFree)) ledRefreshFailDelta=\(delta(after.ledRefreshFail, before?.ledRefreshFail)) framesRejectedDelta=\(delta(after.framesRejected, before?.framesRejected)) commandsRejectedDelta=\(delta(after.commandsRejected, before?.commandsRejected))"
    }
    private func assertSameBoot(_ rig: Rig, _ context: String) async throws {
        let original = try XCTUnwrap(rig.original)
        let info = try await rig.connection.requestReliable(.getInfo)
        try require(info.bootId == original.bootID,
                    "\(rig.id): UNEXPECTED REBOOT \(context): bootId \(original.bootID) -> \(info.bootId ?? "nil"); the board crashed")
    }

    private func storedDataUnchanged(_ rig: Rig, original: Original) async throws {
        let faces = try FaceDocument(jsonData: await rig.connection.getFaces())
        let info = try await rig.connection.requestReliable(.getInfo)
        let status = try await rig.connection.getStatus()
        try require(faces == original.faces, "\(rig.id): saved-face document differs from the original")
        try require(info.name == original.name && info.customName == original.customName, "\(rig.id): device name changed")
        try require(status.wifi?.mode == original.status.wifi?.mode && status.wifi?.homeSsid == original.status.wifi?.homeSsid &&
                    status.wifi?.hotspotSsid == original.status.wifi?.hotspotSsid && status.wifi?.apSsid == original.status.wifi?.apSsid &&
                    status.wifi?.staConnected == original.status.wifi?.staConnected,
                    "\(rig.id): Wi-Fi configuration changed")
    }

    private func restore(_ rig: Rig, original: Original) async throws {
        let connection = rig.connection
        connection.output.invalidate()
        var failures: [String] = []
        func attempt(_ label: String, _ operation: () async throws -> Void) async {
            do { try await operation() } catch { failures.append("\(label): \(error.localizedDescription)") }
        }
        let renderer = try XCTUnwrap(original.status.renderer)
        let mode = renderer.mode ?? "manual"
        await attempt("stop scroll") { _ = try await connection.requestReliable(.stopScroll(restoreAuto: false, clear: false)) }
        // Never delete a pre-existing face: only ids/names this run created.
        let originalIDs = Set(original.faces.faces.map(\.id))
        await attempt("find temporary faces") {
            let current = try FaceDocument(jsonData: await connection.getFaces())
            for face in current.faces where !originalIDs.contains(face.id) &&
                (rig.temporaryFaceIDs.contains(face.id) || face.name.hasPrefix(rig.temporaryFacePrefix)) {
                await attempt("delete temporary face \(face.id)") { _ = try await connection.faceDelete(id: face.id) }
            }
        }
        await attempt("original saved faces") {
            if try FaceDocument(jsonData: await connection.getFaces()) != original.faces {
                // Last resort: put the exact original bytes back, conditionally.
                let boot = try XCTUnwrap(connection.bootId)
                let generation = try XCTUnwrap(connection.currentFacesGeneration)
                _ = try await connection.uploadBlob(kind: .faces, meta: ["expectedBootId": boot, "expectedGen": generation], data: original.rawFaces)
                print("\(Self.tag) board=\(rig.id) originalFacesBlobRestored=true")
            }
        }
        // SET_FRAME and apply_saved_face switch to manual without persisting
        // it, and set_mode persists only on a change. Passing through the
        // other mode makes the firmware save the original one again.
        await attempt("persisted mode") {
            _ = try await connection.requestReliable(.setMode(mode: mode == "auto" ? "manual" : "auto"))
            _ = try await connection.requestReliable(.setMode(mode: mode))
        }
        await attempt("brightness") { _ = try await connection.requestReliable(.setBrightness(raw: XCTUnwrap(renderer.brightness))) }
        await attempt("color") { _ = try await connection.requestReliable(.setColor(hex: XCTUnwrap(renderer.color))) }
        await attempt("auto interval") { _ = try await connection.requestReliable(.setAutoInterval(ms: XCTUnwrap(renderer.autoIntervalMs))) }
        await attempt("scroll loop") {
            if let loop = original.scroll.scrollLoop { _ = try await connection.requestReliable(.setScrollLoop(loop: loop)) }
        }
        await attempt("saved face selection") {
            if let index = renderer.autoFaceIndex, original.faces.sortedFaces.indices.contains(index) {
                _ = try await connection.requestReliable(.applySavedFace(index: index, id: original.faces.sortedFaces[index].id,
                                                                         reason: renderer.lastReason ?? "extra_stress_restore", playback: "idle"))
            }
        }
        await attempt("original frame") {
            // Let a queued face frame or a delayed post-stop face restore settle first.
            try await Task.sleep(for: .milliseconds(250))
            let frame = try XCTUnwrap(PackedFrame(hex94: original.frameHex))
            if try await connection.getFrame() != frame {
                _ = try await connection.sendManualFrame(frame, reason: renderer.lastReason ?? "extra_stress_restore")
            }
            try await waitFrame(rig, equals: frame, "original displayed frame")
        }
        await attempt("original mode/pause") {
            if mode == "auto" { _ = try await connection.requestReliable(.setMode(mode: "auto")) }
            if renderer.paused == true { _ = try await connection.requestReliable(.pause) }
        }
        await attempt("renderer settings readback") {
            let status = try await connection.getStatus()
            try require(status.renderer?.brightness == renderer.brightness && status.renderer?.color?.uppercased() == renderer.color?.uppercased() &&
                        status.renderer?.autoIntervalMs == renderer.autoIntervalMs && status.renderer?.mode == renderer.mode &&
                        (mode == "auto" || status.renderer?.autoFaceIndex == renderer.autoFaceIndex) &&
                        status.renderer?.firmwareScrollActive != true && (renderer.paused != true || status.renderer?.paused == true),
                        "brightness/colour/interval/mode/face index not restored: mode=\(status.renderer?.mode ?? "nil") brightness=\(String(describing: status.renderer?.brightness)) color=\(status.renderer?.color ?? "nil") interval=\(String(describing: status.renderer?.autoIntervalMs)) face=\(String(describing: status.renderer?.autoFaceIndex))")
        }
        await attempt("stored data") { try await storedDataUnchanged(rig, original: original) }
        try require(failures.isEmpty, failures.joined(separator: "; "))
        print("\(Self.tag) board=\(rig.id) originalFacesNameWiFiSettingsModeFrameRestored=true")
    }

    /// The one deliberate reboot of a scroll-uploading method: a fresh boot is
    /// the only way to drop the test's RAM timeline and its source text.
    private func clearTestRAMAndReconnect(_ rig: Rig, original: Original) async throws {
        // Firmware settings persistence debounce is 1000 ms.
        try await Task.sleep(for: .milliseconds(1200))
        _ = try await rig.connection.requestReliable(.reboot)
        rig.connection.disconnect(userInitiated: true)
        try require(try await rig.ble.disconnectAndWait(timeout: 8), "\(rig.id): reboot terminal disconnect unconfirmed")
        try await Task.sleep(for: .seconds(2))
        _ = try await connectMeasured(rig)
        let info = try await rig.connection.requestReliable(.getInfo)
        let meta = try await rig.connection.getScrollMeta()
        let status = try await rig.connection.getStatus()
        try require(rig.connection.boardIdentity == rig.id && info.bootId != nil && info.bootId != original.bootID &&
                    meta.firmwareScrollActive != true && (meta.frameCount ?? 0) == 0 && meta.hasSourceText != true,
                    "\(rig.id): cleanup reboot failed to clear the test RAM timeline")
        // Read-only, before the post-boot restore writes anything.
        try require(status.renderer?.mode == original.status.renderer?.mode &&
                    status.renderer?.autoIntervalMs == original.status.renderer?.autoIntervalMs,
                    "\(rig.id): persisted mode/auto interval after the cleanup reboot is mode=\(status.renderer?.mode ?? "nil") interval=\(String(describing: status.renderer?.autoIntervalMs)), expected mode=\(original.status.renderer?.mode ?? "nil") interval=\(String(describing: original.status.renderer?.autoIntervalMs))")
        try await storedDataUnchanged(rig, original: original)
        print("\(Self.tag) board=\(rig.id) cleanupRebootVerified=true testRAMTimelineCleared=true persistedModeAndIntervalVerified=true newBootId=\(info.bootId ?? "nil")")
    }
}
#endif
