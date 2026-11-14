import Foundation
import RinaCore

/// Auto face cycling on more than one board (user requirement:
/// "自动轮播表情必须同步"). Firmware `auto` mode is per-board free-running, so
/// two boards cannot be trusted to land on the same face at the same moment.
/// With several boards in scope "自动" therefore sends no `set_mode auto`:
/// the boards stay in manual mode and this type shows them entry
/// `floor((now − t0) / interval) mod n` of a playlist, read off the device
/// clock, as peers through an `OutputGroup`. No board is the source of what
/// another shows, and a board that returns is shown the entry that is due.
///
/// The playlist is a snapshot of the faces the Faces page lists when the
/// cycle starts (in the firmware's own auto order, `FaceDocument
/// .sortedFaces`), kept on the device: the boards' own libraries may differ.
///
/// `isRunning` is what a multi-board UI reads for "auto": the boards'
/// firmware `renderer.mode` never leaves `manual` while this runs.
@Observable
@MainActor
final class SyncedAutoCycle {
    private let faceLibrary: FaceLibraryModel
    private let intervalProvider: () -> Double
    private let nowUs: () -> Int64
    private let sleeper: (Double) async -> Void

    private(set) var isRunning = false
    /// The playlist entry last shown.
    private(set) var currentIndex = 0

    @ObservationIgnored private var playlist: [(id: String, frame: PackedFrame)] = []
    @ObservationIgnored private var timeline: SyncTimeline?
    @ObservationIgnored private var output: OutputGroup?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Identifies the current tick loop; a restarted loop ends the old one.
    @ObservationIgnored private var loopRevision = 0
    /// The entry the boards were last sent, so a restarted loop does not
    /// send it again.
    @ObservationIgnored private var sentIndex: Int?
    @ObservationIgnored private var isSuspended = false
    /// The face last shown, by id: stepping by hand goes on from it even
    /// after the library was reordered.
    @ObservationIgnored private var displayedFaceID: String?
    @ObservationIgnored private var intervalObservationEpoch = 0

    init(
        faceLibrary: FaceLibraryModel,
        intervalProvider: @escaping () -> Double,
        nowUs: @escaping () -> Int64 = { BoardGroupCoordinator.continuousNowUs() },
        sleeper: @escaping (Double) async -> Void = { seconds in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        }
    ) {
        self.faceLibrary = faceLibrary
        self.intervalProvider = intervalProvider
        self.nowUs = nowUs
        self.sleeper = sleeper
        observeInterval()
    }

    /// Whether auto and previous/next asked of `connection` are driven from
    /// here: more than one board is in scope around it.
    func isSynced(around connection: BoardConnection) -> Bool {
        connection.arbiter.members(around: connection).count > 1
    }

    /// Whether the cycle runs on `connection`: it is one of the boards the
    /// running cycle holds, whatever the control target is now.
    func isCycling(_ connection: BoardConnection) -> Bool {
        isRunning && output?.contains(connection) == true
    }

    /// Whether auto asked of `connection` finds the cycle running: it holds
    /// a board of the scope around `connection`. The pages read this, since
    /// the board they are bound to can be outside the targeted group.
    func isCycling(around connection: BoardConnection) -> Bool {
        guard isRunning, let output else { return false }
        return connection.arbiter.members(around: connection, limited: false)
            .contains { $0.connection().map(output.contains) == true }
    }

    // MARK: - Start / stop

    /// Turns the synced cycle on for the boards in scope around
    /// `connection`. Returns false, and starts nothing, when none of them is
    /// connected or there is no face to show.
    ///
    /// `initiator` is who asked: the user toggling auto, or the watch.
    @discardableResult
    func start(by initiator: OutputArbitration.Initiator, around connection: BoardConnection) -> Bool {
        if isRunning {
            if isCycling(around: connection) { return true }
            // A cycle on boards beyond the ones asked about is not ended by
            // this request: nobody asked about those boards. The ones asked
            // about may take it over, one cycle runs at a time.
            guard cyclingBeyond(around: connection).isEmpty else { return false }
            stop()
        }
        let faces = faceLibrary.faces(in: .board).compactMap { face in
            face.packedFrame.map { (id: face.id, frame: $0) }
        }
        guard !faces.isEmpty else { return false }
        var started: OutputGroup?
        let group = connection.arbiter.begin(.automatic, by: initiator, around: connection,
                                             continuing: true) { [weak self] end in
            // Boards whose links dropped get the cycle again when they
            // return; only other output taking every board ends it.
            guard let self, end == .taken, self.output === started else { return }
            self.finish()
        }
        started = group
        guard group.isCurrent else { return false }
        let first = displayedFaceID.flatMap { id in faces.firstIndex { $0.id == id } }.map { $0 + 1 }
            ?? min(currentIndex, faces.count - 1)
        playlist = faces
        timeline = SyncTimeline(startUs: nowUs(), intervalMs: intervalMs, count: faces.count, startIndex: first)
        output = group
        sentIndex = nil
        isSuspended = false
        isRunning = true
        restartLoop()
        return true
    }

    /// The boards the running cycle holds that are not in the scope around
    /// `connection`: what an explicit start or stop there must leave alone.
    func cyclingBeyond(around connection: BoardConnection) -> [BoardConnection] {
        guard isRunning, let output else { return [] }
        let scope = connection.arbiter.members(around: connection).compactMap { $0.connection() }
        return connection.arbiter.members(of: output.activityID).filter { held in
            !scope.contains { $0 === held }
        }
    }

    /// Auto turned off by an explicit action on the boards in scope around
    /// `connection`.
    func stop(around connection: BoardConnection) {
        stop(on: connection.arbiter.members(around: connection))
    }

    /// Auto turned off by an explicit action on `boards`: those boards leave
    /// the cycle and keep the face they show; it goes on for every board
    /// outside them and ends when none is left (table 3.4 row 30).
    func stop(on boards: [OutputGroup.Member]) {
        guard isRunning, let output else { return }
        if output.playingMemberIDs?.isSubset(of: Set(boards.map(\.id))) ?? true {
            stop()
            return
        }
        for member in boards {
            guard let board = member.connection(), output.contains(board) else { continue }
            // Giving up the board's lease takes it out of the cycle alone.
            board.arbiter.release(on: board)
        }
    }

    /// Turns the synced cycle off and gives its boards up. They keep the
    /// face they show.
    func stop() {
        let group = output
        finish()
        group?.end()
    }

    private func finish() {
        loopRevision += 1
        task?.cancel()
        task = nil
        output = nil
        timeline = nil
        playlist = []
        isRunning = false
    }

    /// Previous/next with several boards in scope: every board is sent the
    /// same bitmap, never a button press each would resolve in its own
    /// library. While the cycle runs this moves its timeline; otherwise it
    /// is one face sent by hand.
    func step(direction: Int, around connection: BoardConnection) async {
        if isCycling(around: connection), let current = timeline {
            timeline = current.stepped(by: direction, atUs: nowUs())
            restartLoop()
            return
        }
        let faces = faceLibrary.faces(in: .board)
        guard !faces.isEmpty else { return }
        let candidate = steppedIndex(in: faces, direction: direction)
        guard let frame = faces[candidate].packedFrame else { return }
        let group = connection.arbiter.begin(.manual, by: .user, around: connection, continuing: true)
        // The boards keep the face, and the lease it was sent under.
        defer { group.detach() }
        guard (try? await group.send(frame, playback: .idle, reason: "group_auto_cycle")) != nil else { return }
        displayedFaceID = faces[candidate].id
        currentIndex = candidate
    }

    /// The app left the foreground: the cycle holds on the face it shows.
    func suspendForBackground() {
        guard isRunning, !isSuspended else { return }
        isSuspended = true
        loopRevision += 1
        task?.cancel()
        task = nil
    }

    /// Back in the foreground: goes straight to the entry the clock says is
    /// due now.
    func resumeForForeground() {
        guard isRunning, isSuspended else { return }
        isSuspended = false
        restartLoop()
    }

    // MARK: - Interval

    private var intervalMs: Int { max(50, Int((intervalProvider() * 1000).rounded())) }

    /// `intervalProvider` reads the Control Center's observable draft. Re-arm
    /// around every read so changing the slider starts a complete window at
    /// the new interval immediately.
    private func observeInterval() {
        intervalObservationEpoch += 1
        let epoch = intervalObservationEpoch
        withObservationTracking {
            _ = intervalProvider()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, epoch == self.intervalObservationEpoch else { return }
                self.observeInterval()
                guard self.isRunning, let current = self.timeline else { return }
                self.timeline = current.retimed(intervalMs: self.intervalMs, atUs: self.nowUs())
                if !self.isSuspended { self.restartLoop() }
            }
        }
    }

    // MARK: - Loop

    private func restartLoop() {
        loopRevision += 1
        let revision = loopRevision
        task?.cancel()
        task = Task { [weak self] in await self?.run(revision: revision) }
    }

    private func run(revision: Int) async {
        while revision == loopRevision, !Task.isCancelled, let timeline, let output {
            let due = timeline.index(atUs: nowUs())
            if due != sentIndex {
                sentIndex = due
                // A send no board took is not retried: the entry due at the
                // next change goes out instead, and a board that returns is
                // shown the latest one by the group.
                if (try? await output.send(playlist[due].frame, playback: .idle, reason: "group_auto_cycle")) != nil,
                   revision == loopRevision {
                    currentIndex = due
                    displayedFaceID = playlist[due].id
                }
                guard revision == loopRevision else { return }
            }
            let now = nowUs()
            await sleeper(max(0.05, Double(timeline.nextChangeUs(afterUs: now) - now) / 1_000_000))
        }
    }

    private func steppedIndex(in faces: [SavedFace], direction: Int) -> Int {
        if let displayedFaceID {
            if let displayed = faces.firstIndex(where: { $0.id == displayedFaceID }) {
                return ((displayed + direction) % faces.count + faces.count) % faces.count
            }
            // The displayed face was deleted. `currentIndex` now denotes the
            // gap it occupied: next selects the item that shifted into that
            // gap, previous selects the item immediately before it.
            let gap = min(currentIndex, faces.count)
            let candidate = direction >= 0 ? min(gap, faces.count - 1) : gap - 1
            return ((candidate % faces.count) + faces.count) % faces.count
        }
        let initial = min(currentIndex, faces.count - 1)
        return ((initial + direction) % faces.count + faces.count) % faces.count
    }
}
