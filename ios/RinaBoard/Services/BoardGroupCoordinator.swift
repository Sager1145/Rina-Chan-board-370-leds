import Foundation
import RinaCore

/// How a group shows its text. Scrolling runs the text across the stitched
/// display with the configured gaps. Static holds it on one frame; with
/// `ignoresGaps` the boards then show consecutive columns, so no text is
/// hidden behind a gap. Both are positions of the same uploaded text, so
/// changing between them sends commands only.
public struct GroupTextDisplay: Equatable, Sendable {
    public var isStatic: Bool
    public var ignoresGaps: Bool

    public static let scrolling = GroupTextDisplay(isStatic: false, ignoresGaps: false)
    public static func staticText(ignoringGaps: Bool) -> GroupTextDisplay {
        GroupTextDisplay(isStatic: true, ignoresGaps: ignoringGaps)
    }
}

/// A move of static text: from where it is held (or from its home frame,
/// which shows the text from its first column) by a number of columns.
public struct StaticTextMove: Equatable, Sendable {
    public var fromHome: Bool
    public var columns: Int

    public static let home = StaticTextMove(fromHome: true, columns: 0)
    /// Same position; sent again when the gap setting changed.
    public static let keep = StaticTextMove(fromHome: false, columns: 0)
    public static func columns(_ columns: Int) -> StaticTextMove { StaticTextMove(fromHome: false, columns: columns) }

    /// This move followed by `next`.
    func then(_ next: StaticTextMove) -> StaticTextMove {
        next.fromHome ? next : StaticTextMove(fromHome: fromHome, columns: columns + next.columns)
    }
}

/// Drives a `BoardGroup`'s live behaviour (BOARD_GROUP_SPEC.md §3): resolves
/// members to connected `BoardSession`s and runs `play`/`stop`/re-anchoring.
/// Holds no UI; a separate session builds the screens on top of this.
@Observable
@MainActor
public final class BoardGroupCoordinator {
    /// Per-member live status, keyed by `physicalBoardID`.
    public enum MemberStatus: Equatable, Sendable {
        case offline
        case connected
        /// Missing one or more of the four board-group caps.
        case unsupported
        case uploading(progress: Double)
        case ready
        case playing
        /// The board plays in another set (named here) of this app.
        case playingInOtherSet(String)
        case error(String)
    }

    public enum GroupPlayError: Error, Sendable, Equatable, LocalizedError {
        case tooFewMembers
        case offlineMembers([String])
        case unsupportedMembers([String])
        case aborted
        /// The text scrolls: the member order and gaps wait for Stop.
        case layoutLocked
        case buildFailed(String)

        public var errorDescription: String? {
            switch self {
            case .tooFewMembers: return String(localized: "至少需要 2 块板")
            case .offlineMembers(let names):
                return String(localized: "有板子未连接：\(names.joined(separator: "、"))")
            case .unsupportedMembers(let names):
                return String(localized: "以下面板固件过旧，不支持多板组：\(names.joined(separator: "、"))")
            case .aborted: return String(localized: "多板组已变化，播放已取消")
            case .layoutLocked: return String(localized: "播放中不能修改布局，请先停止。")
            case .buildFailed(let message): return message
            }
        }
    }

    /// A board that successfully joined the currently-running play (via
    /// `play()` or a re-anchor rejoin): the exact session/generation/bootId
    /// it joined with, and the output-lease token it holds. Re-anchoring may
    /// only touch a board while its live state still matches this record —
    /// it must never call `output.claim`/`begin` itself (C1: re-anchor must
    /// never steal a board).
    private struct Participant {
        let member: BoardGroup.Member
        let session: BoardSession
        var generation: UUID
        var bootId: String
        var token: UUID
    }

    /// One member resolved to a connected session at `play()` time.
    private struct CapturedMember {
        let member: BoardGroup.Member
        let slot: Int
        let session: BoardSession
        let generation: UUID
    }

    /// Everything a re-anchor rejoin needs to re-upload the same bitmap to a
    /// board that missed the original `play()` upload (reconnected with a
    /// new generation or bootId).
    private struct PlayState {
        let bitmap: ScrollBitmap
        let layout: StitchedScreenLayout
        let mode: BoardGroup.Mode
        let virtualWidth: Int
        /// Requested UI rate, retained separately from the rounded interval.
        var fps: Int
        let timelineId: String
        let sourceText: String
        let loop: Bool
        /// The member order captured at `play()` time, used to look up each
        /// board's slot (and so its `viewportX`) during a rejoin.
        let memberOrder: [BoardGroup.Member]

        /// Where the uploaded text sits at each frame.
        var playback: ScrollPlayback { ScrollPlayback(textWidth: bitmap.width, virtualWidth: virtualWidth) }
    }

    /// Where a start puts the group.
    private enum StartPosition {
        /// Scrolling from `frame`, every board on one clock.
        case playing(frame: Int)
        /// Held on `frame` (nil: the home frame). Nothing moves, so no clock
        /// is needed and no `group_start` is sent.
        case held(frame: Int?)
    }

    private let store: BoardGroupStore
    private let sessions: BoardSessionStore
    /// Injectable monotonic microsecond clock, so tests can script it.
    private let nowUs: @Sendable () -> Int64
    private let loadFont: () async throws -> ArkPixelFont

    public private(set) var memberStatus: [String: MemberStatus] = [:]
    public private(set) var activeGroupID: UUID?
    public private(set) var isPlaying = false
    /// The active group has no currently-online members. Playback state and
    /// the rejoin loop stay alive so the first board back can continue.
    public private(set) var allMembersOffline = false
    /// The latest group-level resume/step failure that could not fall back to
    /// any still-live participant. Cleared by the next successful operation.
    public private(set) var lastPlayError: String?
    private(set) var lastPlayErrorGroupID: UUID?
    /// `true` between a successful `pause()` and the next `resume()`/`stop()`/
    /// `play()` — app-level group pause (no firmware timed-pause support,
    /// BOARD_GROUP_SPEC.md §1.5): every participant sits on `pausedFrame` via
    /// `pause_scroll` + `scroll_seek`, exited on `resume()`/`step()`.
    public private(set) var isPaused = false
    /// The global frame index every participant is seeked to while
    /// `isPaused` — the base `step()` nudges and `resume()` restarts from.
    public private(set) var pausedFrame = 0
    /// How the engaged group shows its text. It decides the left edge every
    /// board is sent (`viewportX(for:mode:layout:)`) and, for static text,
    /// the frames a step may reach.
    public private(set) var display = GroupTextDisplay.scrolling
    /// `true` from the moment a `play()` call starts preparation
    /// until it either starts playing or aborts — lets the Text tab show its
    /// send pill's uploading spinner for a group the same way it does for a
    /// single board, before `isPlaying` flips (BOARD_GROUP_SPEC.md §3).
    public private(set) var isStarting = false
    /// The group a `play()` currently in flight (`isStarting`) targets, so a
    /// UI watching a *different* group doesn't show its spinner.
    public private(set) var startingGroupID: UUID?
    /// Whether re-anchoring should keep running; set from `RinaBoardApp` via
    /// `scenePhase` (BOARD_GROUP_SPEC §3 "while the app is active"). Going
    /// inactive only pauses re-anchor passes, it never ends playback.
    public var isAppActive = true

    private var estimators: [String: ClockOffsetEstimator] = [:]
    private var reanchorTask: Task<Void, Never>?
    /// Groups whose `stop` is in flight, counted. Until its last board has
    /// stopped and been read again, boards still report the old "scrolling":
    /// that is no orphaned scroll to take over (B8).
    private var stoppingGroups: [UUID: Int] = [:]
    /// The in-flight `adoptRunningScrollIfNeeded` attempt, if any — an
    /// unstructured `Task` (so it outlives whichever caller's own `.task(id:)`
    /// got cancelled and restarted while it was running). A second caller for
    /// the SAME group awaits this one's result instead of starting a
    /// redundant `adoptRunningScroll` pass.
    private var adoptTask: (groupID: UUID, loop: Bool, attemptID: UUID, task: Task<Bool, Never>)?
    private var preparationID = UUID()
    /// The group and time a just-finished `adoptRunningScrollIfNeeded` last
    /// failed for — `adoptRunningScrollIfNeeded` refuses to retry the same
    /// group within 5 s of this, without any BLE traffic, so a caller that
    /// keeps re-requesting adoption (e.g. a `.task(id:)` that restarts every
    /// time `isStarting` flips) can't hammer disagreeing/offline boards with
    /// `GET_SCROLL_META` on every restart.
    private var lastAdoptFailure: (groupID: UUID, at: ContinuousClock.Instant)?
    private var currentAnchor: GroupSchedule.Anchor?
    /// Retain the requested rate while paused, even with no live boards;
    /// reconnect must clamp against the new connections' capabilities.
    private var requestedPausedFps: Int?
    /// Paused edits must survive resume delivery awaits without invalidating
    /// an in-flight pause/step's control generation.
    private var pausedPlaybackRevision = 0
    /// R6b: the group bitmap content each board's connection last
    /// successfully uploaded — a `rejoin` whose entry here still matches
    /// (same `bootId`/timeline) AND whose live `GET_SCROLL_META` confirms
    /// the board still holds it skips re-uploading. The board's left edge
    /// is not part of the content: every start and seek sends it.
    /// A stale entry is harmless: the timeline id must also match, and a new
    /// `play()`'s fresh `timelineId` never collides with an old one.
    private var uploadedContent: [String: (bootId: String, timelineId: String)] = [:]
    private var participants: [String: Participant] = [:]
    private var playState: PlayState?
    /// The `(groupID, layoutRevision, playEpoch)` a successful `play()` was
    /// last started with — frozen for `debugReanchorNow()` and re-anchoring,
    /// so a later live read of the group's revision can't defeat the
    /// staleness checks in `reanchor(groupID:revision:epoch:)` (B4/N3).
    private var activeRevision: Int?
    private var activeEpoch: Int?
    /// Members dropped from `participants` because something else took over
    /// their output lease (source changed away from `.group`) rather than
    /// because their connection generation/bootId changed. These must never
    /// be auto-rejoined — that would steal the board back from whatever
    /// single-board action now owns it (N1). Cleared at the start of the
    /// next `play()`.
    private var evictedByOwnership: Set<String> = []
    /// R6a: members a `rejoinReconnected`/`reanchor` pass is currently
    /// rejoining — skipped by any other pass that finds the same member so
    /// two concurrent rejoins for the same board can never race each other.
    private var rejoinInFlight: Set<String> = []
    /// R6a: the last time a rejoin attempt for a member left it still not a
    /// participant, so the once-a-second cheap pass backs off that member
    /// for 5 s instead of hammering an offline/disagreeing board every tick.
    private var lastRejoinFailureAt: [String: ContinuousClock.Instant] = [:]
    /// Bumped every `stop()`/`play()`; a `play()` call captures it and
    /// refuses to act (and its re-anchor loop refuses to run) once it no
    /// longer matches.
    private var playEpoch = 0
    /// The output activity of the current `play()`: every member's lease,
    /// and a member rejoining later, is granted as part of it.
    @ObservationIgnored private var playbackActivity = UUID()
    /// Who started the current `play()`. A rejoin asks in this name: the
    /// arbiter forgets an activity once every member's link is down, and the
    /// first board back must not turn the user's playback into the app's own.
    @ObservationIgnored private var playbackInitiator = OutputArbitration.Initiator.user
    /// Bumped synchronously (before any await) by `pause()`, `resume()`,
    /// `step()`, and `stop()` — separate from `playEpoch` (which changes
    /// only on `play()`/`stop()`/`markSupersededByControl()`, and which
    /// `resume()`/`step()` still need unchanged to validate against
    /// `activeEpoch`). Lets a pause/resume/step call invalidate an
    /// in-flight `reanchor()`/`rejoin()`/`updatePlayback()` pass — which
    /// captures this at its own start and rechecks it after every await,
    /// immediately before sending any `group_start` — without disturbing
    /// those play-time guards (B1: an in-flight re-anchor must never
    /// outlive a pause).
    private var controlGeneration = 0
    /// Serializes `pause()`/`resume()`/`step()` so overlapping taps can't
    /// send different frame indices to different boards (N5): a
    /// `pause()`/`resume()` call made while one is already in flight is
    /// ignored outright; a `step()` call made while one is in flight has
    /// its `direction` coalesced into `pendingStepDirection` and applied
    /// (as one further step) once the in-flight call finishes.
    private var isControlBusy = false
    private var pendingStepDirection = 0
    /// A static move that arrived while another control was in flight, with
    /// the gap setting it asked for. Later moves are folded into it.
    private var pendingStaticMove: (move: StaticTextMove, ignoringGaps: Bool)?
    /// A static move is in flight. A resume that arrives then is the
    /// selector going back to scrolling: it waits for the move instead of
    /// being dropped like a second tap on the same button.
    private var isStaticMoveInFlight = false
    private var pendingResume = false
    /// A resume is sampling clocks or sending its starts. The group still
    /// reads as paused then, but a board held now would miss the start: no
    /// held rejoin begins or completes until the resume is over. The Text
    /// page's transport shows it as busy rather than "Resume".
    public private(set) var isResuming = false
    /// The board IDs the latest `play()` attempt claimed output leases for
    /// (set synchronously alongside `tokens` when it claims them, before the
    /// upload/clock-sync phases even start — so it already covers an
    /// in-flight `isStarting` attempt, not just a fully joined one).
    /// `claim(.group)` on a board whose source is already `.group` returns
    /// the SAME token a stale attempt's own captured `tokens` map still
    /// holds, so token equality alone can never tell a newer attempt's claim
    /// on a reused board apart from a stale attempt's own claim on it — this
    /// set is what `stop()`/`abortStartedBoards` consult instead, to never
    /// touch a board a newer attempt has claimed while still acting on every
    /// other board a stale attempt legitimately owns (cross-group stop).
    /// Cleared when the attempt owning it (matching `playEpoch`) finishes its
    /// own `stop()`/`abortStartedBoards`/`markSupersededByControl` pass, or
    /// overwritten wholesale by the next `play()`'s own claim.
    private var claimedBoardIDs: Set<String> = []

    /// The one group this engine drives when it belongs to a `BoardGroupPlayback`
    /// (nil for an engine used on its own). A board it reports on, and an
    /// orphaned scroll it takes back, are this group's alone.
    var ownGroupID: UUID?
    /// The other engines of the same pool. A board whose output lease belongs to
    /// one of them is theirs: this engine never stops, re-anchors or rejoins it.
    var peers: () -> [BoardGroupCoordinator] = { [] }

    /// Whether `connection` holds this engine's current playback lease.
    func holdsLease(on connection: BoardConnection) -> Bool {
        connection.arbiter.activity(on: connection)?.id == playbackActivity
    }

    /// Whether another engine's playback currently holds the board.
    private func isOwnedElsewhere(_ connection: BoardConnection) -> Bool {
        guard let activity = connection.arbiter.activity(on: connection)?.id else { return false }
        return peers().contains { $0 !== self && $0.playbackActivity == activity }
    }

    /// Takes the board's `.group` lease for this engine's playback. A board another
    /// engine plays gets a fresh lease (the continued one would carry that engine's
    /// callbacks along), and that engine is told it lost the board.
    private func claimLease(on connection: BoardConnection, by initiator: OutputArbitration.Initiator) -> UUID {
        let previous = peers().first { $0 !== self && connection.arbiter.activity(on: connection)?.id == $0.playbackActivity }
        let token = connection.arbiter.request(
            .group, on: connection, by: initiator, continuing: previous == nil, activity: playbackActivity,
            onLeave: { [weak self] in self?.leaseEnded(on: $0) }).token
        previous?.boardTaken(connection)
        return token
    }

    public init(
        store: BoardGroupStore,
        sessions: BoardSessionStore,
        nowUs: @escaping @Sendable () -> Int64 = { BoardGroupCoordinator.continuousNowUs() },
        loadFont: @escaping () async throws -> ArkPixelFont = BoardGroupCoordinator.sharedDefaultFont
    ) {
        self.store = store
        self.sessions = sessions
        self.nowUs = nowUs
        self.loadFont = loadFont
    }

    /// The default `nowUs`: monotonic microseconds that keep counting while
    /// the phone sleeps (`CLOCK_MONOTONIC_RAW`, i.e. `mach_continuous_time`).
    /// The boards' clocks never stop, so an uptime clock (`DispatchTime`,
    /// which pauses during sleep) would leave the group anchor and every
    /// cached clock offset behind the boards by the time slept.
    public nonisolated static func continuousNowUs() -> Int64 {
        Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1000)
    }

    /// Parses the bundled font (`ark12.json`, 2.5 MB) on the calling thread.
    public nonisolated static func loadDefaultFont() throws -> ArkPixelFont {
        guard let url = Bundle.main.url(forResource: "ark12", withExtension: "json") else {
            throw RinaTransportError.underlying(String(localized: "字体资源缺失"))
        }
        return try ArkPixelFont.loadBundled(url: url)
    }

    /// The bundled font, parsed once off the main actor and shared by every
    /// play and adoption after that.
    public nonisolated static func sharedDefaultFont() async throws -> ArkPixelFont {
        try await DefaultFontCache.shared.font()
    }

    // MARK: - Member resolution

    /// Resolves `member` to its session, if any, via the shared
    /// `BoardSessionStore.session(matchingGroupMember:)` helper (M3) —
    /// `BoardConnection.boardIdentity` of a CONNECTED session first, or
    /// (falling back, including once cleared by a disconnect) the last
    /// identity that connection ever reported — never BLE UUID, host, name,
    /// or `boardID`. Resolves offline-but-known sessions too (for
    /// status); callers that need "and currently online" must check
    /// `connection.connectionState` themselves.
    public func session(for member: BoardGroup.Member) -> BoardSession? {
        sessions.session(matchingGroupMember: member.physicalBoardID)
    }

    public func status(for member: BoardGroup.Member) -> MemberStatus {
        // 4.4: a board that has actually gone offline must read `.offline`
        // even if `memberStatus` still holds a stale `.playing`/`.uploading`
        // entry from before the disconnect (cleared lazily, on the next
        // prune/reanchor/rejoin pass that happens to touch it) -- never a UI
        // that goes on showing an offline board as still playing.
        guard let session = session(for: member), session.connection.connectionState == .connected else {
            return .offline
        }
        return memberStatus[member.physicalBoardID] ?? computeIdleStatus(for: member)
    }

    /// `true` iff `member` is a live participant of the currently running
    /// play: it has a `Participant` record AND still satisfies the same
    /// liveness conditions `pruneParticipants()` checks (connected, same
    /// connection generation it joined with, output source still `.group`,
    /// and its output-lease token still current). Used by the group preview
    /// to decide whether a cell may show live boards' content instead of a
    /// static placeholder — it must never report `true` for a board
    /// `pruneParticipants()` would evict.
    public func isLiveParticipant(_ member: BoardGroup.Member) -> Bool {
        guard let participant = participants[member.physicalBoardID] else { return false }
        let connection = participant.session.connection
        let sameConnection = connection.connectionState == .connected
            && connection.connectionGeneration == participant.generation
        return sameConnection && connection.output.source == .group
            && connection.output.isCurrent(participant.token)
    }

    /// N6: the send pill's determinate upload progress while `group` is
    /// uploading (`isStarting`/`startingGroupID` — the group-play upload
    /// phase): the average of every member's own `.uploading(progress:)`
    /// status, or `nil` if none are currently uploading (so the caller falls
    /// back to an indeterminate spinner instead of a stuck 0% ring).
    public func uploadProgress(for group: BoardGroup) -> Double? {
        let progresses: [Double] = group.members.compactMap {
            if case .uploading(let progress) = memberStatus[$0.physicalBoardID] { return progress }
            return nil
        }
        guard !progresses.isEmpty else { return nil }
        return progresses.reduce(0, +) / Double(progresses.count)
    }

    private func computeIdleStatus(for member: BoardGroup.Member) -> MemberStatus {
        guard let session = session(for: member), session.connection.connectionState == .connected else {
            return .offline
        }
        guard hasAllCaps(session.connection) else { return .unsupported }
        return .connected
    }

    /// The four caps every board-group feature requires. `.group60Fps` and
    /// `.applyFaceFrame` are deliberately excluded. `group60Fps` is an
    /// optional speed upgrade (`maxFps(for:)`/`groupIntervalMs(forFps:)`),
    /// not a baseline requirement, so a board that lacks it must still read
    /// `.connected` / join a group, just capped at the legacy 50 fps.
    /// `applyFaceFrame` only means `apply_saved_face` replies include
    /// `frameHex`; missing it keeps the frame readback.
    private static let requiredCaps: [BoardCapability] = [.identify, .clockSample, .scrollView, .groupStart]

    private func hasAllCaps(_ connection: BoardConnection) -> Bool {
        Self.requiredCaps.allSatisfy(connection.supports)
    }

    // MARK: - Play

    /// 4.1: firmware `group_start` rejects `intervalMs < 20`
    /// (`RinaLinkConstants.groupStartIntervalMsMinLegacy`) — every
    /// `group_start` this coordinator ever sends (`play()`,
    /// `updatePlayback()`) must clamp to that floor rather than pass through
    /// whatever `ScrollRasterizer.intervalMs(forFps:)` computes for a
    /// >50fps request. `capable` lifts the floor to `intervalMinMs` (17,
    /// 60 fps) — the caller must pass `true` only when EVERY board this
    /// specific command is about to reach (not the group's full, possibly-
    /// offline membership) advertises `group_60fps` (BOARD_GROUP_SPEC §1.1).
    private func groupIntervalMs(forFps fps: Int, capable: Bool) -> Int {
        let floor = capable ? RinaLinkConstants.intervalMinMs : RinaLinkConstants.groupStartIntervalMsMinLegacy
        return max(floor, ScrollRasterizer.intervalMs(forFps: fps))
    }

    private func groupFps(forIntervalMs intervalMs: Int) -> Int {
        if intervalMs == RinaLinkConstants.intervalMinMs { return RinaLinkConstants.scrollFpsMax }
        return max(1, Int((1000.0 / Double(max(intervalMs, 1))).rounded()))
    }

    /// The fastest fps `group`'s currently-connected members support in
    /// concert: 60 if every connected member advertises `group_60fps`,
    /// else the legacy 50 fps cap. A group with no members connected yet
    /// reads 60 (display-only default; the actual floor used by
    /// `play()`/`updatePlayback()` is always recomputed from the boards
    /// really being sent to, never from this display value).
    public func maxFps(for group: BoardGroup) -> Int {
        let connected = group.members.compactMap { session(for: $0) }
            .filter { $0.connection.connectionState == .connected }
        guard !connected.isEmpty else { return RinaLinkConstants.scrollFpsMax }
        return connected.allSatisfy { $0.connection.supports(.group60Fps) }
            ? RinaLinkConstants.scrollFpsMax
            : RinaLinkConstants.groupScrollFpsMaxLegacy
    }

    /// Builds one group bitmap, uploads it to every member concurrently,
    /// clock-samples every member, and starts synchronized playback
    /// (BOARD_GROUP_SPEC §3). Captures `(group.id, group.layoutRevision,
    /// each member's session + connection generation)` up front; if any of
    /// those changes after an `await`, aborts and reports instead of writing
    /// to the group. Requires every member online and supported (L2): a
    /// group never plays with a silently-skipped gap.
    ///
    /// With a static `display` the text is uploaded the same way and every
    /// member is then held on the home frame, so the leftmost board shows
    /// the start of the text at once.
    public func play(group: BoardGroup, text: String, fps: Int, loop: Bool,
                     display: GroupTextDisplay = .scrolling) async throws {
        // A drop released in the preview that is still settling is stored
        // first, so the stitch starts in the order the row shows (O5).
        let group = try applyPendingMove(to: group)
        try await startGroup(group: group, text: text, fps: fps, loop: loop,
                             start: display.isStatic ? .held(frame: nil) : .playing(frame: 0),
                             display: display, adoption: nil)
    }

    /// A member move the group preview released but has not stored yet (it
    /// waits for the board to settle, O5). Whoever reads the store before
    /// that must apply it first: `play` does, the preview's own delayed
    /// commit finds it gone and does nothing.
    @ObservationIgnored var pendingMove: (source: String, target: String)?

    /// Stores `pendingMove` now and returns `group` as the store has it.
    func applyPendingMove(to group: BoardGroup) throws -> BoardGroup {
        if let move = pendingMove {
            pendingMove = nil
            try moveMember(group: group, from: move.source, to: move.target)
        }
        return store.groups.first { $0.id == group.id } ?? group
    }

    /// The `stop_scroll` that ends a stitch on one board. A stitch never
    /// changes the firmware mode, so a board that reports auto was in auto
    /// before it; asking for `restoreAuto` makes the firmware go back to
    /// auto when the scroll ends (otherwise its default-face restore leaves
    /// the board in manual). A manual board leaves the field out.
    static func stopScroll(on connection: BoardConnection) -> RinaCommand {
        var wasAuto = false
        if let status = connection.status {
            wasAuto = BoardResumeMode.isAuto(status: status, preview: connection.preview)
        }
        return .stopScroll(restoreAuto: wasAuto ? true : nil, clear: nil)
    }

    /// Whether a board reports a scroll timeline loaded or running.
    static func isScrolling(_ connection: BoardConnection) -> Bool {
        let renderer = connection.status?.renderer
        if let count = renderer?.scrollFrameCount, count > 0 { return true }
        return (renderer?.firmwareScrollActive ?? connection.preview?.firmwareScrollActive) == true
    }

    /// Some member of `group` is still scrolling although this coordinator
    /// isn't driving the group (state lost to a relaunch or reconnect). The
    /// Text tab keeps Stop available for exactly this case.
    public func hasOrphanedScroll(group: BoardGroup) -> Bool {
        guard !(activeGroupID == group.id && (isPlaying || isPaused)), stoppingGroups[group.id] == nil else { return false }
        return group.members.contains { member in
            guard let session = session(for: member), session.connection.connectionState == .connected else { return false }
            let source = session.connection.output.source
            return (source == nil || source == .group) && !isOwnedElsewhere(session.connection)
                && Self.isScrolling(session.connection)
        }
    }

    /// Takes back control of `group`'s scroll after an app relaunch or a
    /// reconnect wiped this coordinator's in-memory state while the boards
    /// kept playing their `group_start` schedule. Every member must be
    /// connected and report the same group-timed timeline, text, length and
    /// rate; the text is rebuilt with the current layout and must produce the
    /// same frame count. On success the group is playing (or paused, if the
    /// boards were) from where the boards are — with no re-upload while the
    /// store's `PlayedLayout` proves every board still holds the viewport
    /// the current layout gives it, else re-uploaded with the current layout
    /// (a reorder made while orphaned changes nothing the boards report).
    /// Returns whether it adopted; a no-op while this coordinator already
    /// drives or is starting anything.
    @discardableResult
    func adoptRunningScroll(group: BoardGroup, loop: Bool,
                            by initiator: OutputArbitration.Initiator = .user) async -> Bool {
        guard !isStarting, !(isPlaying || isPaused),
              group.members.count >= BoardGroup.minMembersToPlay else { return false }
        let intent = preparationID
        var firstReadAt: Int64?
        var metas: [ScrollMeta] = []
        for member in group.members {
            guard let session = session(for: member), session.connection.connectionState == .connected,
                  hasAllCaps(session.connection),
                  let meta = try? await session.connection.getScrollMeta() else { return false }
            guard !Task.isCancelled, preparationID == intent else { return false }
            if firstReadAt == nil { firstReadAt = nowUs() }
            metas.append(meta)
        }
        let readAt = firstReadAt ?? nowUs()
        guard let first = metas.first,
              let timelineId = first.scrollTimelineId, !timelineId.isEmpty,
              let text = first.sourceText, !text.isEmpty,
              let frameCount = first.frameCount, frameCount > 0,
              let intervalMs = first.scrollIntervalMs, intervalMs > 0,
              metas.allSatisfy({
                  // A user pause (`pause_scroll`, step, seek — what `pause(group:)`
                  // sends) makes the firmware leave group-timed mode, so a paused
                  // group reports `groupTimed == false`. The shared timeline id
                  // below still proves it is one group upload.
                  ($0.groupTimed == true || $0.firmwareScrollPaused == true)
                      && $0.firmwareScrollActive == true && $0.uploadComplete != false
                      && $0.scrollTimelineId == timelineId && $0.sourceText == text
                      && $0.frameCount == frameCount && $0.scrollIntervalMs == intervalMs
              }) else { return false }
        // Re-checked after the awaits above: someone may have started a play.
        guard !isStarting, !(isPlaying || isPaused),
              let live = store.groups.first(where: { $0.id == group.id }) else { return false }
        let wasPaused = first.firmwareScrollPaused == true
        // The reports were read in `group`'s order; they say which edge each
        // slot holds only while the stored order is still that one.
        let sameOrder = live.members.map(\.physicalBoardID) == group.members.map(\.physicalBoardID)
        let adoptedDisplay = sameOrder
            ? Self.heldDisplay(metas: metas, group: live, paused: wasPaused) : .scrolling
        let fps: Int
        if let uiFps = first.uiFps, (1...RinaLinkConstants.scrollFpsMax).contains(uiFps),
           groupIntervalMs(forFps: uiFps, capable: intervalMs < RinaLinkConstants.groupStartIntervalMsMinLegacy) == intervalMs {
            fps = uiFps
        } else {
            fps = max(1, Int((1000.0 / Double(intervalMs)).rounded()))
        }
        do {
            // Boards found paused are held where they are: no clock, no start.
            try await startGroup(
                group: live, text: text, fps: fps, loop: loop,
                start: wasPaused ? .held(frame: first.frameIndex ?? 0) : .playing(frame: 0),
                display: adoptedDisplay,
                adoption: Adoption(timelineId: timelineId, frameCount: frameCount,
                                   frameIndex: first.frameIndex ?? 0, readAtPhoneUs: wasPaused ? .max : readAt,
                                   reupload: !playedLayoutMatches(live, timelineId: timelineId),
                                   initiator: initiator)
            )
        } catch {
            return false
        }
        return isPlaying || isPaused
    }

    /// The display of boards found holding a text: static without gaps when
    /// every member reports the left edge that ignoring the gaps gives its
    /// slot (and the layout has a gap to ignore), else scrolling. Scrolling
    /// boards always use the layout's own edges.
    private static func heldDisplay(metas: [ScrollMeta], group: BoardGroup, paused: Bool) -> GroupTextDisplay {
        guard paused, group.mode == .stitched, metas.count == group.members.count,
              group.gapsAfter.contains(where: { $0 > 0 }),
              let layout = try? StitchedScreenLayout(slotCount: group.members.count, gapsAfter: group.gapsAfter),
              metas.indices.allSatisfy({ metas[$0].viewportX == layout.gaplessViewportX(slot: $0) })
        else { return .scrolling }
        return .staticText(ignoringGaps: true)
    }

    /// Whether this app uploaded `timelineId` to `group` for a display as
    /// wide as its current layout. Without a matching record (re-gapped
    /// while orphaned, uploaded by another install) the boards hold a text
    /// placed for another width and must be uploaded again. The order of the
    /// boards needs no record: every start and seek sends each its left edge.
    private func playedLayoutMatches(_ group: BoardGroup, timelineId: String) -> Bool {
        guard let played = store.playedLayout(groupID: group.id), played.timelineId == timelineId,
              let layout = try? StitchedScreenLayout(slotCount: group.members.count, gapsAfter: group.gapsAfter)
        else { return false }
        return played.virtualWidth == (group.mode == .mirror ? MatrixGeometry.cols : layout.virtualWidth)
    }

    /// Coalescing, caller-cancellation-immune wrapper around
    /// `adoptRunningScroll`. A SwiftUI `.task(id:)` cancels and restarts on
    /// every ID change, and `adoptRunningScroll`'s BLE requests inherit that
    /// cancellation — which throws `CancellationError` mid-flight and, worse,
    /// can happen because of `adoptRunningScroll` itself (it flips
    /// `isStarting`, which a naively-derived task id would include, so the
    /// task cancels its own in-flight call and restarts forever). This entry
    /// point runs the real attempt in an unstructured `Task` (does not
    /// inherit the caller's cancellation), coalesces a second caller for the
    /// SAME group onto the one already in flight rather than starting a
    /// redundant pass, and — once an attempt fails — refuses to retry that
    /// group for 5 s with no BLE traffic at all, so a caller that keeps
    /// re-requesting adoption can't hammer disagreeing/offline boards with
    /// `GET_SCROLL_META` on every restart.
    @discardableResult
    func adoptRunningScrollIfNeeded(group: BoardGroup, loop: Bool,
                                    by initiator: OutputArbitration.Initiator = .user) async -> Bool {
        if let adoptTask, adoptTask.groupID == group.id, adoptTask.loop == loop {
            return await adoptTask.task.value
        }
        // A view can still see the previous scroll while an explicit play
        // prepares. Adoption must be a no-op before changing preparationID,
        // or it cancels that play and strands its starting state.
        guard !isStarting, !(isPlaying || isPaused) else { return false }
        if let lastAdoptFailure, lastAdoptFailure.groupID == group.id,
           ContinuousClock.now - lastAdoptFailure.at < .seconds(5) {
            return false
        }
        let groupID = group.id
        adoptTask?.task.cancel()
        preparationID = UUID()
        let attemptID = UUID()
        let task = Task { await self.adoptRunningScroll(group: group, loop: loop, by: initiator) }
        adoptTask = (groupID: groupID, loop: loop, attemptID: attemptID, task: task)
        let result = await task.value
        guard adoptTask?.attemptID == attemptID else { return false }
        adoptTask = nil
        if result {
            lastAdoptFailure = nil
        } else {
            lastAdoptFailure = (groupID: groupID, at: ContinuousClock.now)
        }
        return result
    }

    /// A group scroll that is already running on every member (left behind
    /// by an app relaunch or a BLE drop), to be taken over without
    /// re-uploading: the boards keep their timeline and are re-anchored in
    /// step from `startFrame`.
    private struct Adoption {
        let timelineId: String
        let frameCount: Int
        /// Where the boards were (`frameIndex` from their scroll meta) and
        /// when that was read, so the anchor can be projected forward.
        let frameIndex: Int
        let readAtPhoneUs: Int64
        /// The boards' viewports can't be proven to match the current
        /// layout: keep the projected position, but upload the bitmap again
        /// (as a new timeline) instead of trusting what they hold.
        let reupload: Bool
        /// A person's transport tap, or the app following a board's report.
        let initiator: OutputArbitration.Initiator
    }

    /// Called with the group's rate once a scroll is taken over by itself.
    @ObservationIgnored var onScrollAdopted: ((Int) -> Void)?

    /// A board reported its state. When every board of a group it belongs
    /// to still scrolls an upload this app made with the group's current
    /// layout, the scroll is taken over again, so its transport works
    /// without a tap first. Nothing is uploaded and no board changes what
    /// it shows; a scroll this app has no matching record of is left alone.
    /// This follows the boards, not the pages: it does not matter which
    /// page is showing or what is in scope.
    func boardReported(_ connection: BoardConnection) {
        guard isAppActive, !isStarting, connection.connectionState == .connected,
              let boardID = connection.boardIdentity,
              let renderer = connection.status?.renderer,
              let timelineId = renderer.scrollTimelineId, !timelineId.isEmpty else { return }
        for group in store.groups where (ownGroupID == nil || group.id == ownGroupID)
            && group.members.contains(where: { $0.physicalBoardID == boardID }) {
            guard hasOrphanedScroll(group: group), playedLayoutMatches(group, timelineId: timelineId),
                  group.members.allSatisfy({ member in
                      guard let other = session(for: member)?.connection,
                            other.connectionState == .connected else { return false }
                      // A board holding other output (a face sent by hand)
                      // is not taken back into a scroll it was taken out of.
                      guard other.output.source == nil || other.output.source == .group else { return false }
                      return Self.isScrolling(other) && other.status?.renderer?.scrollTimelineId == timelineId
                  }) else { continue }
            let loop = renderer.scrollLoop ?? true
            Task {
                guard await adoptRunningScrollIfNeeded(group: group, loop: loop, by: .automatic),
                      let fps = activeFps else { return }
                onScrollAdopted?(fps)
            }
            return
        }
    }

    private func startGroup(
        group: BoardGroup, text: String, fps: Int, loop: Bool, start: StartPosition,
        display requestedDisplay: GroupTextDisplay, adoption: Adoption?
    ) async throws {
        let intent = UUID()
        preparationID = intent
        isStarting = true
        startingGroupID = group.id
        defer {
            if preparationID == intent {
                isStarting = false
                startingGroupID = nil
            }
        }
        let capturedGroupID = group.id
        let capturedRevision = group.layoutRevision
        guard group.members.count >= BoardGroup.minMembersToPlay else { throw GroupPlayError.tooFewMembers }

        // 4.4: every preflight step -- online/caps resolution, layout, font
        // load, bitmap build -- runs *before* any of this coordinator's own
        // playback state is touched. A failed `play()` (bad text, missing font, an
        // offline member) must never strand a still-running previous play by
        // wiping its state first and only then discovering the new attempt
        // can't proceed.
        var online: [CapturedMember] = []
        var offlineNames: [String] = []
        var unsupportedNames: [String] = []
        for (slot, member) in group.members.enumerated() {
            guard let session = session(for: member), session.connection.connectionState == .connected else {
                offlineNames.append(member.displayName)
                continue
            }
            guard hasAllCaps(session.connection) else {
                unsupportedNames.append(member.displayName)
                continue
            }
            online.append(CapturedMember(member: member, slot: slot, session: session, generation: session.connection.connectionGeneration))
        }
        guard offlineNames.isEmpty else { throw GroupPlayError.offlineMembers(offlineNames) }
        guard unsupportedNames.isEmpty else { throw GroupPlayError.unsupportedMembers(unsupportedNames) }

        // Re-checked after the font-load await (and again just below, after
        // building the bitmap) -- neither touches any of this coordinator's
        // state, so "not still valid" here just means throwing `.aborted`
        // rather than releasing anything.
        func preflightStillValid() -> Bool {
            guard !Task.isCancelled, preparationID == intent else { return false }
            guard let live = store.groups.first(where: { $0.id == capturedGroupID }),
                  live.layoutRevision == capturedRevision else { return false }
            for captured in online {
                guard captured.session.connection.connectionState == .connected,
                      captured.session.connection.connectionGeneration == captured.generation else { return false }
            }
            return true
        }

        guard let layout = try? StitchedScreenLayout(slotCount: group.members.count, gapsAfter: group.gapsAfter) else {
            throw GroupPlayError.buildFailed(String(localized: "布局无效"))
        }
        let mode = group.mode
        let virtualWidth = mode == .mirror ? MatrixGeometry.cols : layout.virtualWidth
        let font: ArkPixelFont
        do {
            font = try await loadFont()
        } catch {
            throw GroupPlayError.buildFailed(RinaErrorText.message(for: error))
        }
        guard preflightStillValid() else { throw GroupPlayError.aborted }
        let bitmap: ScrollBitmap
        do {
            bitmap = try await Task.detached(priority: .userInitiated) {
                try GroupScrollBitmap.build(text: text, font: font, virtualWidth: virtualWidth)
            }.value
        } catch {
            throw GroupPlayError.buildFailed(RinaErrorText.message(for: error))
        }
        guard preflightStillValid() else { throw GroupPlayError.aborted }
        let playback = ScrollPlayback(textWidth: bitmap.width, virtualWidth: virtualWidth)
        if let adoption {
            // Taking over only works if this layout and text rebuild exactly
            // the timeline the boards are playing.
            guard playback.frameCount == adoption.frameCount else { throw GroupPlayError.aborted }
        }

        // Part B: whatever the previous attempt/active group was doing —
        // playing, paused, or itself mid-`play()` — snapshot the boards it
        // was driving (`claimedBoardIDs` covers a still-`isStarting` attempt
        // too, `participants` covers a fully joined one) before any of that
        // gets torn down below. Diffed against this new group's own
        // membership once its own claim lands (below), and stopped
        // concurrently with the new upload (`stopBoardsNotInNewGroup`).
        let previouslyClaimedIDs = claimedBoardIDs.union(participants.keys)

        // B4: a fresh play supersedes whatever the previous one was doing.
        // No `stop_scroll` here — the upload below replaces the timeline on
        // every board it reaches — but the old re-anchor loop, participant
        // set, and anchor must not keep acting once this one has started.
        // Everything above this point preserved playback state; only now (with every
        // preflight check already satisfied) does this attempt start
        // touching state a failure would need to unwind.
        playEpoch += 1
        reanchorTask?.cancel()
        reanchorTask = nil
        participants.removeAll()
        allMembersOffline = false
        currentAnchor = nil
        requestedPausedFps = nil
        playState = nil
        isPlaying = false
        isPaused = false
        pausedFrame = 0
        display = requestedDisplay
        pendingStaticMove = nil
        pendingResume = false
        evictedByOwnership.removeAll()
        rejoinInFlight.removeAll()
        lastRejoinFailureAt.removeAll()

        let capturedEpoch = playEpoch

        // 4.2: one output-lease token per board, claimed synchronously here
        // (no `await` since the previous statement) and reused at every site
        // below that touches these boards' output — upload, `group_start`,
        // and the `Participant` records. `play()` itself must never call
        // `output.claim` again after this point: a manual claim that lands
        // on one of these boards during the clock-sync phase changes its
        // `output.source`/session away from what's captured here, and
        // `stillValid()` below is what must catch that — re-claiming inside
        // `play()` would instead silently take the board back and paper over
        // the takeover.
        var tokens: [String: UUID] = [:]
        playbackActivity = UUID()
        playbackInitiator = adoption?.initiator ?? .user
        for captured in online {
            let connection = captured.session.connection
            tokens[captured.member.physicalBoardID] = claimLease(on: connection, by: playbackInitiator)
        }
        claimedBoardIDs = Set(tokens.keys)

        // Part B: starting this group must stop any board a previous group
        // was driving that isn't a member of THIS one — run concurrently
        // (unstructured Task, never awaited here) so it can never delay this
        // group's own upload/start. `stopBoardsNotInNewGroup` re-checks
        // `claimedBoardIDs` itself (which is already this new group's own
        // set as of the line above) before touching anything, so a board a
        // later `play()` claims while this cleanup is still in flight is
        // never stepped on.
        let boardsToStop = previouslyClaimedIDs.subtracting(claimedBoardIDs)
        if !boardsToStop.isEmpty {
            Task { [weak self] in await self?.stopBoardsNotInNewGroup(boardsToStop) }
        }

        func stillValid() -> Bool {
            guard !Task.isCancelled, preparationID == intent, playEpoch == capturedEpoch else { return false }
            guard let live = store.groups.first(where: { $0.id == capturedGroupID }),
                  live.layoutRevision == capturedRevision else { return false }
            for captured in online {
                guard captured.session.connection.connectionState == .connected,
                      captured.session.connection.connectionGeneration == captured.generation,
                      let token = tokens[captured.member.physicalBoardID],
                      captured.session.connection.output.source == .group,
                      captured.session.connection.output.isCurrent(token) else { return false }
            }
            return true
        }

        let keepsUploadedTimeline = adoption?.reupload == false
        let timelineId = (keepsUploadedTimeline ? adoption?.timelineId : nil) ?? UUID().uuidString
        let capable60 = online.allSatisfy { $0.session.connection.supports(.group60Fps) }
        let intervalMs = groupIntervalMs(forFps: fps, capable: capable60)
        let effectiveFps = groupFps(forIntervalMs: intervalMs)

        // B3: from the upload phase through the final `group_start`, one
        // do/catch. Any throw here — upload failure, a `stillValid()` abort,
        // a clock-phase failure, H5's missing-command guard, or H3's
        // partial-start guard — must release every board this attempt
        // touched, not just the ones reached by the last sub-phase.
        isStarting = true
        startingGroupID = capturedGroupID
        do {
            // Upload concurrently, each board's own (already-claimed) output
            // lease. Skipped when adopting a timeline every board is known to
            // hold with this layout's viewports.
            if !keepsUploadedTimeline {
            // One encode for every member. Viewport meta still differs per board.
            let bitmapBytes = bitmap.packedBytes()
            try await withThrowingTaskGroup(of: Void.self) { taskGroup in
                for captured in online {
                    let viewportX = self.viewportX(for: captured.slot, mode: mode, layout: layout)
                    let token = tokens[captured.member.physicalBoardID]!
                    taskGroup.addTask { @MainActor in
                        self.memberStatus[captured.member.physicalBoardID] = .uploading(progress: 0)
                        do {
                            try await captured.session.connection.withOutput(token) {
                                _ = try await captured.session.connection.uploadScrollBitmap(
                                    bitmap: bitmap, packedBytes: bitmapBytes,
                                    playback: playback, viewportX: viewportX,
                                    fps: effectiveFps, intervalMs: intervalMs,
                                    timelineId: timelineId, sourceText: text, start: false,
                                    onProgress: { progress in
                                        self.memberStatus[captured.member.physicalBoardID] = .uploading(progress: progress)
                                    }
                                )
                            }
                        } catch {
                            // Member-scoped failure: recorded so the play panel can
                            // show which board failed, in addition to the throw
                            // that aborts the whole `play()` (BOARD_GROUP_SPEC §3).
                            self.memberStatus[captured.member.physicalBoardID] = .error(RinaErrorText.message(for: error))
                            throw error
                        }
                        self.memberStatus[captured.member.physicalBoardID] = .ready
                        // R6b: recorded so a later rejoin of this exact board
                        // can skip re-uploading if it still holds this content.
                        if let bootId = captured.session.connection.bootId {
                            self.uploadedContent[captured.member.physicalBoardID] = (bootId: bootId, timelineId: timelineId)
                        }
                    }
                }
                try await taskGroup.waitForAll()
            }
            }
            guard stillValid() else { throw GroupPlayError.aborted }

            // What each board is sent last, and what it is once that lands:
            // a held frame (`.ready`) or a scheduled `group_start` (`.playing`).
            let commands: [String: RinaCommand]
            let sentStatus: MemberStatus
            let firstFrame: Int
            // The playing start is planned before sending; a held frame is
            // stamped once every board holds it.
            let plannedStart: Int64?
            switch start {
            case .held(let frame):
                // Every board holds the same frame; nothing runs on a clock.
                let heldFrame = min(max(frame ?? playback.homeFrame, 0), playback.frameCount - 1)
                let edges = viewportXs(order: group.members, mode: mode, layout: layout)
                var seeks: [String: RinaCommand] = [:]
                for captured in online {
                    let id = captured.member.physicalBoardID
                    seeks[id] = .scrollSeek(frameIndex: heldFrame, viewportX: edges[id], hold: true)
                }
                commands = seeks
                sentStatus = .ready
                firstFrame = heldFrame
                plannedStart = nil
            case .playing(let startFrame):
                // 8 clock samples per board, sequential per board, boards in parallel.
                try await withThrowingTaskGroup(of: (String, ClockOffsetEstimator).self) { taskGroup in
                    for captured in online {
                        taskGroup.addTask { @MainActor in
                            var estimator = self.estimators[captured.member.physicalBoardID] ?? ClockOffsetEstimator()
                            estimator.removeAllSamples()
                            for _ in 0..<8 {
                                let sample = try await self.takeClockSample(connection: captured.session.connection)
                                if let sample, let bootId = captured.session.connection.bootId {
                                    estimator.addSample(sample, bootId: bootId)
                                }
                            }
                            return (captured.member.physicalBoardID, estimator)
                        }
                    }
                    for try await (id, estimator) in taskGroup {
                        self.estimators[id] = estimator
                    }
                }
                guard stillValid() else { throw GroupPlayError.aborted }

                let worstRtt = online.compactMap { estimators[$0.member.physicalBoardID]?.bestRttUs }.max() ?? 0
                let startUs = nowUs() + max(400_000, 3 * worstRtt)
                var bootIds: [String: String] = [:]
                var ests: [String: ClockOffsetEstimator] = [:]
                for captured in online {
                    if let bootId = captured.session.connection.bootId {
                        bootIds[captured.member.physicalBoardID] = bootId
                    }
                    if let estimator = estimators[captured.member.physicalBoardID] {
                        ests[captured.member.physicalBoardID] = estimator
                    }
                }
                var startingFrame = startFrame
                if let adoption, adoption.frameCount > 0 {
                    // Where the still-running boards will be at `phoneStart`,
                    // at the rate they were running when their meta was read.
                    let elapsedFrames = Int((startUs - adoption.readAtPhoneUs) / Int64(max(intervalMs, 1) * 1000))
                    let projected = adoption.frameIndex + max(0, elapsedFrames)
                    startingFrame = loop ? projected % adoption.frameCount : min(projected, adoption.frameCount - 1)
                }
                commands = GroupSchedule.startCommands(
                    phoneStartUs: startUs, estimators: ests, bootIds: bootIds, intervalMs: intervalMs,
                    startFrame: startingFrame, loop: loop,
                    viewportXs: viewportXs(order: group.members, mode: mode, layout: layout),
                    timelineId: timelineId
                )

                // H5: every online member must have a `group_start` command (a valid
                // clock estimate + bootId) before any board is sent one — never
                // start some boards and leave others silently unsynced.
                let missing = online.filter { commands[$0.member.physicalBoardID] == nil }
                guard missing.isEmpty else {
                    let names = missing.map(\.member.displayName).joined(separator: "、")
                    throw GroupPlayError.buildFailed(String(localized: "时钟同步失败：\(names)"))
                }

                sentStatus = .playing
                firstFrame = startingFrame
                plannedStart = startUs
            }

            // H3: partial-start abort. If any board fails to receive its
            // `group_start` or held seek (or the captured state went stale),
            // best-effort stop every board that did start, release their
            // leases, and rethrow — never leave a mix of started/unstarted
            // boards claiming "playing".
            try await withThrowingTaskGroup(of: Void.self) { taskGroup in
                for captured in online {
                    guard let cmd = commands[captured.member.physicalBoardID] else { continue }
                    let token = tokens[captured.member.physicalBoardID]!
                    taskGroup.addTask { @MainActor in
                        do {
                            try await captured.session.connection.withOutput(token) {
                                _ = try await captured.session.connection.requestReliable(cmd)
                            }
                        } catch let linkError as RinaLinkError where linkError.code == 409 && linkError.error == "timeline_mismatch" {
                            self.memberStatus[captured.member.physicalBoardID] = .error("时间线不一致")
                            throw linkError
                        } catch {
                            self.memberStatus[captured.member.physicalBoardID] = .error(RinaErrorText.message(for: error))
                            throw error
                        }
                        self.memberStatus[captured.member.physicalBoardID] = sentStatus
                    }
                }
                try await taskGroup.waitForAll()
            }
            guard stillValid() else { throw GroupPlayError.aborted }
            let phoneStart = plannedStart ?? nowUs()
            let held = { if case .held = start { return true } else { return false } }()

            activeGroupID = capturedGroupID
            activeRevision = capturedRevision
            activeEpoch = capturedEpoch
            isPlaying = !held
            isPaused = held
            pausedFrame = held ? firstFrame : 0
            lastPlayError = nil
            lastPlayErrorGroupID = nil
            allMembersOffline = false
            currentAnchor = GroupSchedule.Anchor(phoneUs: phoneStart, startFrame: firstFrame, intervalMs: intervalMs, loop: loop)
            playState = PlayState(
                bitmap: bitmap, layout: layout, mode: mode, virtualWidth: virtualWidth, fps: fps,
                timelineId: timelineId, sourceText: text, loop: loop, memberOrder: group.members
            )
            // Persisted so a relaunched app can tell that the boards hold a
            // text it placed for this display width before adopting it.
            store.recordPlayedLayout(.init(timelineId: timelineId, virtualWidth: virtualWidth),
                                     groupID: capturedGroupID)
            participants.removeAll()
            for captured in online {
                guard let bootId = captured.session.connection.bootId,
                      let token = tokens[captured.member.physicalBoardID] else { continue }
                participants[captured.member.physicalBoardID] = Participant(
                    member: captured.member, session: captured.session,
                    generation: captured.session.connection.connectionGeneration, bootId: bootId, token: token
                )
            }
            startReanchorLoop(groupID: capturedGroupID, revision: capturedRevision, epoch: capturedEpoch)
        } catch {
            // A newer `play()` may already have bumped `playEpoch` (and so
            // captured its own `isStarting`/`startingGroupID`) while this
            // stale attempt was still failing — only this attempt's own
            // epoch may clear them, never a newer attempt's in-flight state.
            if preparationID == intent {
                isStarting = false
                startingGroupID = nil
            }
            // Cleanup must outlive producer cancellation. An unstructured
            // task starts uncancelled, while the existing epoch/lease checks
            // still protect boards claimed by a newer attempt.
            let cleanup = Task { @MainActor in
                await self.abortStartedBoards(online, tokens: tokens, epoch: capturedEpoch)
            }
            await cleanup.value
            // A member disconnecting (or any other generation change) mid-flight
            // surfaces here as `CancellationError` from the in-flight request
            // whose connection generation moved out from under it — not a
            // distinct failure the UI should show differently from any other
            // "the group changed underneath us" abort.
            if error is CancellationError {
                throw GroupPlayError.aborted
            }
            throw error
        }
    }

    /// Best-effort: `stop_scroll` + release the lease on every captured board
    /// still owned by this group attempt, so a partial start never leaves a
    /// board scrolling under a stale group anchor while the coordinator
    /// reports nothing is playing (H3, M3, B3). If a newer `play()` has since
    /// bumped `playEpoch`, this attempt must never touch a board the newer
    /// attempt claimed (`claimedBoardIDs` — token equality can't tell them
    /// apart on a reused board, see its declaration) — but a sibling board
    /// the newer attempt left alone still belongs to this stale attempt and
    /// must still be stopped/released (cross-group stop: a second group
    /// starting mid-abort must never strand the boards it didn't touch).
    private func abortStartedBoards(_ online: [CapturedMember], tokens: [String: UUID], epoch: Int) async {
        for captured in online {
            let id = captured.member.physicalBoardID
            // 4.3: rechecked on every iteration (not just once up front) — a
            // newer `play()` can start mid-loop while an earlier board's
            // best-effort `stop_scroll` is still in flight, and this attempt
            // must stop touching any board that newer attempt claimed the
            // instant that happens.
            if playEpoch != epoch, claimedBoardIDs.contains(id) { continue }
            guard let token = tokens[id], captured.session.connection.output.isCurrent(token) else {
                memberStatus.removeValue(forKey: id)
                continue
            }
            _ = try? await captured.session.connection.withOutput(token) {
                _ = try await captured.session.connection.requestReliable(Self.stopScroll(on: captured.session.connection), timeout: 2)
            }
            if playEpoch != epoch, claimedBoardIDs.contains(id) { continue }
            // Conditional on `token` still being current: a newer play that
            // reused this exact board (source unchanged, so its own claim
            // returned the same token) must never have its lease invalidated
            // out from under it by this stale abort.
            captured.session.connection.arbiter.release(token, on: captured.session.connection)
            memberStatus.removeValue(forKey: id)
        }
        guard playEpoch == epoch else { return }
        participants.removeAll()
        currentAnchor = nil
        requestedPausedFps = nil
        playState = nil
        isPlaying = false
        allMembersOffline = false
        isPaused = false
        pausedFrame = 0
        activeGroupID = nil
        activeRevision = nil
        activeEpoch = nil
        claimedBoardIDs.removeAll()
    }

    /// Part B: stops every board in `boardIDs` that a previous group left
    /// running/claimed and that this new group's own `play()` didn't just
    /// claim for itself — called as a fire-and-forget `Task` from `play()`
    /// right after it claims its own `claimedBoardIDs`, so it runs
    /// concurrently with (never delays) the new group's upload. Same
    /// cross-group-stop shape as `stop()`/`abortStartedBoards`: only acts on
    /// a board still actually owned by a group (`output.source == .group`)
    /// — never one a single-board action already took over — and rechecks
    /// `claimedBoardIDs` (this coordinator's single running total, already
    /// overwritten to the new group's own set by the time this task starts)
    /// both before claiming and before invalidating, so a later `play()`
    /// that re-claims one of these same boards while this cleanup is still
    /// in flight is never stepped on.
    private func stopBoardsNotInNewGroup(_ boardIDs: Set<String>) async {
        for id in boardIDs {
            guard !claimedBoardIDs.contains(id) else { continue }
            guard let session = sessions.session(matchingGroupMember: id),
                  session.connection.output.source == .group,
                  !isOwnedElsewhere(session.connection) else { continue }
            let token = session.connection.arbiter.request(
                .group, on: session.connection, by: .user, continuing: true).token
            _ = try? await session.connection.withOutput(token) {
                _ = try? await session.connection.requestReliable(Self.stopScroll(on: session.connection))
            }
            guard !claimedBoardIDs.contains(id) else { continue }
            session.connection.arbiter.release(token, on: session.connection)
            memberStatus.removeValue(forKey: id)
        }
    }

    /// R6e: a board's `.group` lease ended, so a takeover is recorded the
    /// instant it happens rather than waiting for the next
    /// `reanchor`/`pruneParticipants` pass to notice. The board's new state
    /// is already in place when this runs: another feature's output
    /// (non-nil, non-`.group`) or a plain disconnect/stop (`nil`, still
    /// rejoin-eligible). Without this, a takeover followed by a disconnect
    /// before the next re-anchor pass would be forgotten entirely, and a
    /// later rejoin would steal the board back from whatever now owns it.
    private func leaseEnded(on connection: BoardConnection) {
        guard let source = connection.output.source, source != .group else { return }
        boardLost(connection)
    }

    /// Another engine's playback took `connection` for its own group.
    private func boardTaken(_ connection: BoardConnection) { boardLost(connection) }

    private func boardLost(_ connection: BoardConnection) {
        if let match = participants.first(where: {
            $0.value.session.connection === connection && $0.value.generation == connection.connectionGeneration
        }) {
            evictedByOwnership.insert(match.key)
        }
        // Other output on one board leaves the scroll to the rest. Once it
        // has taken every board that held this scroll, the scroll is over:
        // nothing may re-anchor it or report it as playing.
        let boards = claimedBoardIDs.union(participants.keys)
        guard let id = connection.boardIdentity, boards.contains(id) else { return }
        // A member whose link merely dropped still holds its half: it was
        // not taken, it rejoins when it returns (R9).
        let stillHeld = boards.contains { id in
            let member = sessions.session(matchingGroupMember: id)?.connection
            if member?.output.source == .group, !(member.map(isOwnedElsewhere) ?? false) { return true }
            return member?.connectionState != .connected && !evictedByOwnership.contains(id)
        }
        if !stillHeld { markSupersededByControl() }
    }

    /// The left edge a board shows now. Every upload, `group_start` and
    /// `scroll_seek` of this engine takes it from here, so all members agree
    /// whatever was sent last. Mirror mode: every board shows the same V=22
    /// display at X=0, with no gap to ignore.
    private func viewportX(for slot: Int, mode: BoardGroup.Mode, layout: StitchedScreenLayout) -> Int {
        if mode == .mirror { return 0 }
        return display.ignoresGaps ? layout.gaplessViewportX(slot: slot) : layout.viewportX(slot: slot)
    }

    /// `viewportX` of every member in `order`, by board.
    private func viewportXs(order: [BoardGroup.Member], mode: BoardGroup.Mode,
                            layout: StitchedScreenLayout) -> [String: Int] {
        var edges: [String: Int] = [:]
        for (slot, member) in order.enumerated() {
            edges[member.physicalBoardID] = viewportX(for: slot, mode: mode, layout: layout)
        }
        return edges
    }

    /// `viewportX` of every member of the engaged group, by board.
    private func currentViewportXs() -> [String: Int] {
        guard let playState else { return [:] }
        return viewportXs(order: playState.memberOrder, mode: playState.mode, layout: playState.layout)
    }

    /// The columns of the display the boards show: all of it, or the boards
    /// alone when the gaps are ignored.
    private func visibleWidth(_ playState: PlayState) -> Int {
        if playState.mode == .mirror { return MatrixGeometry.cols }
        return display.ignoresGaps ? playState.layout.gaplessWidth : playState.layout.virtualWidth
    }

    /// One `clock_sample` round trip (BOARD_GROUP_SPEC §1.3/§2).
    private func takeClockSample(connection: BoardConnection) async throws -> ClockSample? {
        let m1 = nowUs()
        let reply: ClockSampleReply = try await connection.requestReliableDecoding(.clockSample)
        let m4 = nowUs()
        guard reply.ok == true, let rx = reply.rxUs, let tx = reply.txUs else { return nil }
        return ClockSample(m1: m1, b2: rx, b3: tx, m4: m4)
    }

    // MARK: - Re-anchoring

    /// R6a: ticks every 1 s so a reconnected member is rejoined promptly
    /// (`rejoinReconnected`) instead of waiting for the full 30 s re-anchor
    /// pass — every 30th tick still runs the full `reanchor` (clock
    /// resampling of every survivor plus a rejoin pass), same cadence as
    /// before.
    private static let reanchorTickNanos: UInt64 = 1_000_000_000
    private static let fullReanchorEveryNTicks = 30

    private func startReanchorLoop(groupID: UUID, revision: Int, epoch: Int) {
        reanchorTask?.cancel()
        reanchorTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.reanchorTickNanos)
                guard let self, !Task.isCancelled else { return }
                guard self.isPlaying || self.isPaused, self.activeGroupID == groupID,
                      self.playEpoch == epoch else { return }
                guard self.isAppActive else { continue } // M1: skip this pass, keep the loop running
                if self.isPaused {
                    // Held text has no clock to re-anchor; a member that came
                    // back is put on the held frame.
                    await self.rejoinHeldReconnected(groupID: groupID, revision: revision, epoch: epoch)
                    continue
                }
                tick += 1
                if tick % Self.fullReanchorEveryNTicks == 0 {
                    await self.reanchor(groupID: groupID, revision: revision, epoch: epoch)
                } else {
                    await self.rejoinReconnected(groupID: groupID, revision: revision, epoch: epoch)
                }
            }
        }
    }

    /// R6a: the cheap tick between full `reanchor` passes — rejoins members
    /// that reconnected but aren't participants yet, without resampling
    /// every existing survivor's clock. Never runs concurrently with itself
    /// or `reanchor`'s own rejoin loop for the same member (`rejoinInFlight`).
    private func rejoinReconnected(groupID: UUID, revision: Int, epoch: Int) async {
        guard playEpoch == epoch, !isPaused else { return } // N3/B1
        guard let group = store.groups.first(where: { $0.id == groupID }), group.layoutRevision == revision,
              playState != nil else { return }
        pruneParticipants()
        for member in reconnectedNonParticipants(group) {
            let id = member.physicalBoardID
            guard !rejoinInFlight.contains(id) else { continue }
            if let lastFailure = lastRejoinFailureAt[id], ContinuousClock.now - lastFailure < .seconds(5) { continue }
            guard playEpoch == epoch, !isPaused else { return } // N3/B1: recheck before each rejoin in the loop
            rejoinInFlight.insert(id)
            await rejoin(member: member, groupID: groupID, revision: revision, epoch: epoch)
            // A newer play() already reset this bookkeeping for its own run.
            guard playEpoch == epoch else { return }
            rejoinInFlight.remove(id)
            if participants[id] == nil {
                lastRejoinFailureAt[id] = ContinuousClock.now
            } else {
                lastRejoinFailureAt.removeValue(forKey: id)
            }
        }
    }

    /// C1: only ever touches a board that is still a live `Participant`
    /// (same connection generation, output source still `.group`, and its
    /// stored lease token is still current) — never claims a lease itself.
    /// C2: a member whose generation/bootId changed (or was never a
    /// participant while the layout stayed the same) gets a per-board
    /// rejoin instead, unless something else now owns its output. N1: a
    /// member dropped because its output ownership itself moved away from
    /// `.group` is never auto-rejoined — that would steal it back from
    /// whatever single-board action now owns it.
    private func reanchor(groupID: UUID, revision: Int, epoch: Int) async {
        guard playEpoch == epoch else { return } // N3
        let gen = controlGeneration // B1: captured before any await below
        guard let group = store.groups.first(where: { $0.id == groupID }), group.layoutRevision == revision,
              let anchor = currentAnchor, let playState, !isPaused else { return } // B1
        let frameCount = playState.playback.frameCount

        var survivors: [String: Participant] = [:]
        for (id, participant) in participants {
            let connection = participant.session.connection
            // A reconnect (new connection generation) naturally invalidates
            // the output lease too, same as a deliberate takeover — so
            // "still the exact same connection generation" is what actually
            // distinguishes the two (N1), not the output source alone.
            let sameConnection = connection.connectionState == .connected
                && connection.connectionGeneration == participant.generation
            guard sameConnection, connection.output.source == .group,
                  connection.output.isCurrent(participant.token) else {
                memberStatus.removeValue(forKey: id) // M3: falls back to live status
                // N1: only a same-generation member whose output moved to a
                // different source was actually taken over — never rejoin
                // it. A member dropped by a generation/bootId change (or a
                // disconnect) stays eligible.
                if sameConnection, connection.output.source != .group || isOwnedElsewhere(connection) {
                    evictedByOwnership.insert(id)
                }
                continue
            }
            survivors[id] = participant
        }
        participants = survivors
        updateAllMembersOffline()

        var bootIds: [String: String] = [:]
        for (id, participant) in participants {
            bootIds[id] = participant.bootId
            var estimator = estimators[id] ?? ClockOffsetEstimator()
            // Start this re-anchor's window fresh: a stale low-RTT sample
            // from a much earlier burst must not keep winning "minimum RTT
            // of the last N" over this pass's fresher samples.
            estimator.removeAllSamples()
            for _ in 0..<4 {
                guard let sample = try? await takeClockSample(connection: participant.session.connection) else { continue }
                estimator.addSample(sample, bootId: participant.bootId)
            }
            estimators[id] = estimator
        }
        // N3/B1: re-check after the sampling awaits — a pause() that landed
        // mid-sampling must stop this pass before it ever reaches a
        // `group_start` send. R15: also re-check the anchor itself is still
        // the one this pass captured — `updatePlaybackCore`'s PLAYING path
        // bumps `controlGeneration` before committing its new anchor, but a
        // pass that started its clock-sampling loop before that bump lands
        // and only checks again here must not resend the OLD anchor's
        // `intervalMs`/`loop` after the live one has already moved on.
        guard playEpoch == epoch, controlGeneration == gen, !isPaused,
              let liveAnchor = currentAnchor,
              liveAnchor.phoneUs == anchor.phoneUs, liveAnchor.intervalMs == anchor.intervalMs,
              liveAnchor.loop == anchor.loop
        else { return }
        // F11: a board's estimator was just refreshed above from scratch, so
        // mapping it through the ORIGINAL anchor risks a negative `atUs` for
        // any board whose clock started (rebooted) after that anchor's phone
        // time — firmware rejects a negative `atUs` outright. Rolling the
        // anchor forward to "now" keeps every board's mapped time inside its
        // own uptime while sending the exact same timeline. It rounds down,
        // so the sent anchor is never in the future (firmware would show the
        // next frame early and hold it). `currentAnchor` itself is never
        // updated to this rolled value — only the value SENT.
        let sendAnchor = GroupSchedule.rolledForward(anchor, toUs: nowUs(), frameCount: frameCount)
        let commands = GroupSchedule.reanchorCommands(
            phoneAnchorUs: sendAnchor.phoneUs, startFrame: sendAnchor.startFrame, intervalMs: sendAnchor.intervalMs,
            loop: sendAnchor.loop, estimators: estimators.filter { participants[$0.key] != nil }, bootIds: bootIds,
            viewportXs: currentViewportXs(), timelineId: playState.timelineId
        )
        var failedParticipantIDs: [String] = []
        for (id, participant) in participants {
            guard let cmd = commands[id] else { continue }
            // B1: recheck immediately before every group_start send.
            guard playEpoch == epoch, controlGeneration == gen, !isPaused else { return }
            do {
                try await participant.session.connection.withOutput(participant.token) {
                    _ = try await participant.session.connection.requestReliable(cmd)
                }
                guard playEpoch == epoch, controlGeneration == gen else { return } // N3/B1: before writing memberStatus
                memberStatus[id] = .playing
            } catch let linkError as RinaLinkError where linkError.code == 409 && linkError.error == "timeline_mismatch" {
                guard playEpoch == epoch, controlGeneration == gen else { return }
                memberStatus[id] = .error("时间线不一致")
            } catch {
                guard playEpoch == epoch, controlGeneration == gen else { return } // N3/B1: before writing memberStatus
                // Member-scoped re-anchor failure: recorded rather than
                // silently swallowed, so the play panel can surface which
                // board drifted out of sync (BOARD_GROUP_SPEC §3).
                memberStatus[id] = .error(RinaErrorText.message(for: error))
                // A rejected start commonly means firmware discarded this
                // board's timeline. Demote it without marking an ownership
                // eviction so the rejoin pass below uploads it again.
                failedParticipantIDs.append(id)
            }
        }
        for id in failedParticipantIDs { participants.removeValue(forKey: id) }

        for member in group.members
        where participants[member.physicalBoardID] == nil && !evictedByOwnership.contains(member.physicalBoardID) {
            let id = member.physicalBoardID
            guard !rejoinInFlight.contains(id) else { continue } // R6a: already being rejoined by the cheap pass
            guard playEpoch == epoch, controlGeneration == gen, !isPaused else { return } // B1
            rejoinInFlight.insert(id)
            await rejoin(member: member, groupID: groupID, revision: revision, epoch: epoch)
            // A newer play() already reset this bookkeeping for its own run.
            guard playEpoch == epoch else { return }
            rejoinInFlight.remove(id)
            if participants[id] == nil {
                lastRejoinFailureAt[id] = ContinuousClock.now
            } else {
                lastRejoinFailureAt.removeValue(forKey: id)
            }
        }
    }

    /// C2's per-board rejoin: re-upload the same group bitmap (from the
    /// stored `playState`) and send `group_start` mapped to the same phone
    /// anchor, only if this board isn't already owned by something else
    /// (never steal — H4/C2).
    ///
    /// `takingOver` is the person's own "加入拼接" on a board that left: it
    /// may take the board from another output (the button names what it
    /// does), where a background pass never steals.
    private func rejoin(member: BoardGroup.Member, groupID: UUID, revision: Int, epoch: Int,
                        takingOver: Bool = false) async {
        guard playEpoch == epoch, !isPaused else { return } // N3/B1
        let gen = controlGeneration // B1: captured before any await below
        let id = member.physicalBoardID
        guard let session = session(for: member), session.connection.connectionState == .connected else { return }
        guard hasAllCaps(session.connection) else { return }
        let source = session.connection.output.source
        // never steal from another feature, nor from another set's playback
        guard takingOver || ((source == nil || source == .group) && !isOwnedElsewhere(session.connection)) else { return }
        guard let playState, let anchor = currentAnchor,
              let slot = playState.memberOrder.firstIndex(where: { $0.physicalBoardID == id }) else { return }

        // A legacy board (no `group_60fps`) rejoining a group already
        // running at a 60fps-only anchor (< 20ms) can't be sent that
        // `group_start` at all — firmware would reject it. Simpler-and-
        // correct choice over re-anchoring every other, already-synced
        // participant down to 20ms just to fit one latecomer: leave this
        // board out until it either reconnects with capable firmware or the
        // whole group is restarted at a rate everyone can join.
        if anchor.intervalMs < RinaLinkConstants.groupStartIntervalMsMinLegacy, !session.connection.supports(.group60Fps) {
            let status = MemberStatus.error(String(localized: "固件不支持 60 fps"))
            if memberStatus[id] != status { memberStatus[id] = status }
            return
        }

        let viewportX = viewportX(for: slot, mode: playState.mode, layout: playState.layout)
        let frameCount = playState.playback.frameCount
        let uploadIntervalMs = anchor.intervalMs
        let uploadFps = groupFps(forIntervalMs: uploadIntervalMs)
        // 4.2: the output lease is claimed the same way regardless of which
        // path below runs — `source` is already known to be `nil` or
        // `.group` above, so this can never steal a board another feature
        // owns.
        let token = claimLease(on: session.connection, by: takingOver ? .user : playbackInitiator)

        // R6b: a board that still holds this exact group content (same
        // bootId/timeline, confirmed live via `GET_SCROLL_META`)
        // needs no re-upload — uploading makes firmware leave group-timed
        // mode and zero the frame index, so a board that stayed in sync
        // would visibly glitch for no reason. Only a rejoin after a
        // reconnect/takeover reaches this at all; a board that never lost
        // its lease is handled by `reanchor`'s survivor path, not here.
        var skipUpload = false
        if let bootId = session.connection.bootId,
           let recorded = uploadedContent[id], recorded.bootId == bootId,
           recorded.timelineId == playState.timelineId {
            if let meta = try? await session.connection.getScrollMeta(),
               meta.groupTimed == true, meta.firmwareScrollActive == true, meta.uploadComplete != false,
               meta.scrollTimelineId == playState.timelineId, meta.frameCount == frameCount {
                skipUpload = true
            }
            // Same live-state guards the post-upload path uses, re-run here
            // since this branch also awaits (the meta request).
            guard playEpoch == epoch, controlGeneration == gen, !isPaused, // N3/B1
                  store.groups.first(where: { $0.id == groupID })?.layoutRevision == revision,
                  isPlaying, activeGroupID == groupID, currentAnchor?.phoneUs == anchor.phoneUs else { return }
        }
        if !skipUpload {
            memberStatus[id] = .uploading(progress: 0)
        }
        do {
            if !skipUpload {
                let bitmap = playState.bitmap
                let bitmapBytes = bitmap.packedBytes()
                try await session.connection.withOutput(token) {
                    _ = try await session.connection.uploadScrollBitmap(
                        bitmap: bitmap, packedBytes: bitmapBytes,
                        playback: playState.playback, viewportX: viewportX,
                        fps: uploadFps, intervalMs: uploadIntervalMs,
                        timelineId: playState.timelineId, sourceText: playState.sourceText, start: false,
                        onProgress: { progress in
                            guard self.playEpoch == epoch, self.controlGeneration == gen, !self.isPaused,
                                  self.store.groups.first(where: { $0.id == groupID })?.layoutRevision == revision,
                                  self.isPlaying, self.activeGroupID == groupID,
                                  self.currentAnchor?.phoneUs == anchor.phoneUs else { return }
                            self.memberStatus[id] = .uploading(progress: progress)
                        }
                    )
                }
                // Same live-state guards `play()` uses: bail without touching
                // anything durable if the group moved on underneath us. B1:
                // also bails if a pause landed mid-upload.
                guard playEpoch == epoch, controlGeneration == gen, !isPaused, // N3/B1
                      store.groups.first(where: { $0.id == groupID })?.layoutRevision == revision,
                      isPlaying, activeGroupID == groupID, currentAnchor?.phoneUs == anchor.phoneUs else {
                    if case .uploading = memberStatus[id] {
                        memberStatus[id] = activeGroupID == groupID && isPaused ? .ready : .connected
                    }
                    return
                }
                if let bootId = session.connection.bootId {
                    uploadedContent[id] = (bootId: bootId, timelineId: playState.timelineId)
                }
            }

            var estimator = estimators[id] ?? ClockOffsetEstimator()
            estimator.removeAllSamples()
            // A board that skipped the upload already has a warm connection
            // (it just answered a `GET_SCROLL_META`) — 4 samples, same as a
            // routine `reanchor` pass, instead of the 8 a fresh
            // upload/rejoin uses.
            for _ in 0..<(skipUpload ? 4 : 8) {
                guard let sample = try? await takeClockSample(connection: session.connection) else { continue }
                if let bootId = session.connection.bootId { estimator.addSample(sample, bootId: bootId) }
            }
            estimators[id] = estimator
            guard playEpoch == epoch, controlGeneration == gen, !isPaused else { return } // N3/B1: after the sampling awaits
            // F11: a rebooted board's clock started seconds ago, so mapping
            // the ORIGINAL anchor onto its just-refreshed estimator risks a
            // negative `atUs`, which firmware rejects. Roll forward to "now"
            // — `currentAnchor` itself stays untouched, only the value sent.
            // Reads the LIVE anchor: a speed/loop change that committed while
            // this board was uploading or sampling must reach it too, or it
            // would run the old rate until the next full re-anchor.
            guard let liveAnchor = currentAnchor else { return }
            let sendAnchor = GroupSchedule.rolledForward(liveAnchor, toUs: nowUs(), frameCount: frameCount)
            guard let bootId = session.connection.bootId,
                  let cmd = GroupSchedule.reanchorCommands(
                    phoneAnchorUs: sendAnchor.phoneUs, startFrame: sendAnchor.startFrame, intervalMs: sendAnchor.intervalMs,
                    loop: sendAnchor.loop, estimators: [id: estimator], bootIds: [id: bootId],
                    viewportXs: currentViewportXs(), timelineId: playState.timelineId
                  )[id]
            else {
                guard playEpoch == epoch, controlGeneration == gen else { return } // N3/B1
                memberStatus[id] = .error(String(localized: "时钟同步失败：\(member.displayName)"))
                return
            }
            // B1: recheck immediately before sending group_start.
            guard playEpoch == epoch, controlGeneration == gen, !isPaused else { return }
            try await session.connection.withOutput(token) {
                _ = try await session.connection.requestReliable(cmd)
            }
            guard playEpoch == epoch, controlGeneration == gen else { return } // N3/B1
            memberStatus[id] = .playing
            participants[id] = Participant(
                member: member, session: session, generation: session.connection.connectionGeneration,
                bootId: bootId, token: token
            )
        } catch let linkError as RinaLinkError where linkError.code == 409 && linkError.error == "timeline_mismatch" {
            guard playEpoch == epoch, controlGeneration == gen else { return }
            memberStatus[id] = .error("时间线不一致")
        } catch {
            guard playEpoch == epoch, controlGeneration == gen else { return } // N3/B1
            memberStatus[id] = .error(RinaErrorText.message(for: error))
        }
    }

    /// The held counterpart of `rejoinReconnected`: members that are
    /// connected again while the group holds its text are put on the held
    /// frame, one by one, without touching the boards that stayed.
    private func rejoinHeldReconnected(groupID: UUID, revision: Int, epoch: Int) async {
        guard playEpoch == epoch, isPaused, activeGroupID == groupID else { return }
        guard let group = store.groups.first(where: { $0.id == groupID }), group.layoutRevision == revision,
              playState != nil else { return }
        pruneParticipants()
        for member in reconnectedNonParticipants(group) {
            let id = member.physicalBoardID
            guard !rejoinInFlight.contains(id) else { continue }
            if let lastFailure = lastRejoinFailureAt[id], ContinuousClock.now - lastFailure < .seconds(5) { continue }
            guard playEpoch == epoch, isPaused else { return }
            rejoinInFlight.insert(id)
            await rejoinHeld(member: member, groupID: groupID, revision: revision, epoch: epoch)
            guard playEpoch == epoch else { return }
            rejoinInFlight.remove(id)
            if participants[id] == nil {
                lastRejoinFailureAt[id] = ContinuousClock.now
            } else {
                lastRejoinFailureAt.removeValue(forKey: id)
            }
        }
    }

    /// Brings one board back into a group that holds its text: uploads the
    /// text if the board lost it, then holds it on `pausedFrame` with its
    /// left edge. No clock and no `group_start` are involved, and the other
    /// boards are not touched. A step or a gap change that lands while this
    /// runs is followed before the board counts as a participant, so it can
    /// never be left one move behind. Ownership rules are `rejoin`'s.
    private func rejoinHeld(member: BoardGroup.Member, groupID: UUID, revision: Int, epoch: Int,
                            takingOver: Bool = false) async {
        func stillHeld() -> Bool {
            playEpoch == epoch && isPaused && !isResuming && activeGroupID == groupID
                && store.groups.first(where: { $0.id == groupID })?.layoutRevision == revision
        }
        guard stillHeld() else { return }
        let id = member.physicalBoardID
        guard let session = session(for: member), session.connection.connectionState == .connected,
              hasAllCaps(session.connection) else { return }
        let source = session.connection.output.source
        guard takingOver || ((source == nil || source == .group) && !isOwnedElsewhere(session.connection)) else { return }
        guard let playState, playState.memberOrder.contains(where: { $0.physicalBoardID == id }),
              let anchor = currentAnchor else { return }
        let token = claimLease(on: session.connection, by: takingOver ? .user : playbackInitiator)

        var skipUpload = false
        if let bootId = session.connection.bootId,
           let recorded = uploadedContent[id], recorded.bootId == bootId,
           recorded.timelineId == playState.timelineId {
            if let meta = try? await session.connection.getScrollMeta(),
               meta.firmwareScrollActive == true, meta.uploadComplete != false,
               meta.scrollTimelineId == playState.timelineId, meta.frameCount == playState.playback.frameCount {
                skipUpload = true
            }
            guard stillHeld() else { return }
        }
        do {
            if !skipUpload {
                memberStatus[id] = .uploading(progress: 0)
                let bitmap = playState.bitmap
                let edge = currentViewportXs()[id] ?? 0
                let uploadFps = groupFps(forIntervalMs: anchor.intervalMs)
                try await session.connection.withOutput(token) {
                    _ = try await session.connection.uploadScrollBitmap(
                        bitmap: bitmap, packedBytes: bitmap.packedBytes(),
                        playback: playState.playback, viewportX: edge,
                        fps: uploadFps, intervalMs: anchor.intervalMs,
                        timelineId: playState.timelineId, sourceText: playState.sourceText, start: false,
                        onProgress: { progress in
                            guard stillHeld() else { return }
                            self.memberStatus[id] = .uploading(progress: progress)
                        }
                    )
                }
                guard stillHeld() else {
                    if case .uploading = memberStatus[id] { memberStatus.removeValue(forKey: id) }
                    return
                }
                if let bootId = session.connection.bootId {
                    uploadedContent[id] = (bootId: bootId, timelineId: playState.timelineId)
                }
            }
            // Repeated until what was sent is still what the group holds.
            var sent: (frame: Int, edge: Int?)?
            while stillHeld() {
                let target = (frame: pausedFrame, edge: currentViewportXs()[id])
                if let sent, sent == target { break }
                try await session.connection.withOutput(token) {
                    _ = try await session.connection.requestReliable(
                        .scrollSeek(frameIndex: target.frame, viewportX: target.edge, hold: true))
                }
                sent = target
            }
            // Resumed meanwhile: the running rejoin pass starts this board.
            guard stillHeld(), let bootId = session.connection.bootId else {
                if case .uploading = memberStatus[id] { memberStatus.removeValue(forKey: id) }
                return
            }
            memberStatus[id] = .ready
            participants[id] = Participant(
                member: member, session: session, generation: session.connection.connectionGeneration,
                bootId: bootId, token: token
            )
            updateAllMembersOffline()
        } catch is CancellationError {
            // The pass was ended (resume, stop): no failure of this board.
            if case .uploading = memberStatus[id] { memberStatus.removeValue(forKey: id) }
        } catch {
            guard playEpoch == epoch else { return }
            memberStatus[id] = .error(RinaErrorText.message(for: error))
        }
    }

    // MARK: - Joining a running stitch (B2)

    /// Whether `member` can join the stitch that is playing or holding its
    /// text now: it is a member of that group, not part of the playback,
    /// connected and able to run it.
    public func canJoin(member: BoardGroup.Member, group: BoardGroup) -> Bool {
        let id = member.physicalBoardID
        guard activeGroupID == group.id, isPlaying || isPaused, !isStarting, !isResuming, currentAnchor != nil,
              !isLiveParticipant(member), !rejoinInFlight.contains(id),
              let playState, playState.memberOrder.contains(where: { $0.physicalBoardID == id }),
              let session = session(for: member), session.connection.connectionState == .connected,
              !isOwnedElsewhere(session.connection)
        else { return false }
        return hasAllCaps(session.connection)
    }

    /// Whether the board runs, or holds paused, a scroll another device
    /// started: joining takes it from that run, so the row asks first (B4,
    /// D-j). A pause drops the firmware's group timing, so the timeline id
    /// and the scroll's state decide, not the timing. The timeline this app
    /// plays is its own, whoever's lease the board is under now.
    public func joinTakesOverAnotherDevice(boardID: String) -> Bool {
        guard let playState,
              let renderer = sessions.session(matchingGroupMember: boardID)?.connection.status?.renderer,
              let timeline = renderer.scrollTimelineId, !timeline.isEmpty,
              timeline != playState.timelineId, !TextViewModel.isOwnTimeline(timeline) else { return false }
        return renderer.firmwareScrollActive == true || renderer.firmwareScrollPaused == true
    }

    /// "加入拼接": `member` joins the stitch at the position the others show
    /// now. Only this board is uploaded to and started (with the live
    /// anchor) or held (on the held frame), so the rest are untouched. It
    /// takes the board from whatever else it shows; a board that left by a
    /// face send comes back by this and by nothing else.
    public func join(member: BoardGroup.Member, group: BoardGroup) async {
        guard canJoin(member: member, group: group),
              let revision = activeRevision, let epoch = activeEpoch, playEpoch == epoch else { return }
        let id = member.physicalBoardID
        evictedByOwnership.remove(id)
        lastRejoinFailureAt.removeValue(forKey: id)
        rejoinInFlight.insert(id)
        if isPaused {
            await rejoinHeld(member: member, groupID: group.id, revision: revision, epoch: epoch, takingOver: true)
        } else {
            await rejoin(member: member, groupID: group.id, revision: revision, epoch: epoch, takingOver: true)
        }
        // A newer play() already reset this bookkeeping for its own run.
        guard playEpoch == epoch else { return }
        rejoinInFlight.remove(id)
        if participants[id] == nil { lastRejoinFailureAt[id] = ContinuousClock.now }
    }

    /// What a board's row offers about the running stitch.
    public enum JoinOffer: Equatable, Sendable {
        /// "加入拼接": never part of this playback.
        case join
        /// "重新加入": it left (a face of its own, say) and can come back.
        case rejoin
        /// A join is under way.
        case joining(progress: Double)
    }

    /// The offer for board `boardID` while a stitch plays or holds its text;
    /// nil when there is nothing to offer (not a member, already in it, offline).
    public func joinOffer(boardID: String) -> JoinOffer? {
        // A3: while the whole stitch starts, a member's own upload is shown on
        // its line too, not only a rejoin's.
        if isStarting, let startingID = startingGroupID,
           let group = store.groups.first(where: { $0.id == startingID }), group.mode == .stitched,
           group.members.contains(where: { $0.physicalBoardID == boardID }),
           case .uploading(let progress)? = memberStatus[boardID] {
            return .joining(progress: progress)
        }
        guard let groupID = activeGroupID, isPlaying || isPaused,
              let group = store.groups.first(where: { $0.id == groupID }), group.mode == .stitched,
              let member = group.members.first(where: { $0.physicalBoardID == boardID }) else { return nil }
        if rejoinInFlight.contains(boardID) {
            if case .uploading(let progress)? = memberStatus[boardID] { return .joining(progress: progress) }
            return .joining(progress: 0)
        }
        guard canJoin(member: member, group: group) else { return nil }
        return evictedByOwnership.contains(boardID) ? .rejoin : .join
    }

    /// The button's action: `join(member:group:)` for the playing group.
    public func join(boardID: String) async {
        guard let groupID = activeGroupID, let group = store.groups.first(where: { $0.id == groupID }),
              let member = group.members.first(where: { $0.physicalBoardID == boardID }) else { return }
        await join(member: member, group: group)
    }

    // MARK: - Live playback updates

    /// 4.7: `updatePlayback` is serialized latest-wins — a call made while
    /// one is already running is remembered (overwriting any earlier pending
    /// one) and replayed once the in-flight pass finishes, rather than ever
    /// running two passes concurrently against the same participant set.
    private var updatePlaybackBusy = false
    private var pendingUpdatePlayback: (group: BoardGroup, fps: Int?, loop: Bool?, epoch: Int)?

    /// BOARD_GROUP_SPEC.md §3 addendum (live fps/loop update): re-anchors
    /// every live participant to a new `(intervalMs, loop)` without a phase
    /// jump (F4, `GroupSchedule.speedChange`). Firmware applies a
    /// `group_start` on receipt and holds `startFrame` until `atUs`, so a
    /// future `atUs` would make a playing board jump ahead and freeze until
    /// then. The switch uses the old timeline's current frame and rescales
    /// its elapsed fraction to the new interval. The resulting anchor is at
    /// or before the current phone time, so boards keep advancing on receipt.
    /// Same live-participant/epoch/revision guards as `reanchor`. Does
    /// nothing unless this exact group is currently playing. `fps`/`loop`
    /// left `nil` keep that part of the anchor unchanged; if both are `nil`
    /// this is a no-op.
    public func updatePlayback(group: BoardGroup, fps: Int?, loop: Bool?) async {
        guard fps != nil || loop != nil else { return }
        guard !updatePlaybackBusy else {
            let previous = pendingUpdatePlayback
            let canMerge = previous?.group.id == group.id && previous?.epoch == playEpoch
            pendingUpdatePlayback = (group, fps ?? (canMerge ? previous?.fps : nil),
                                     loop ?? (canMerge ? previous?.loop : nil), playEpoch)
            return
        }
        updatePlaybackBusy = true
        await updatePlaybackCore(group: group, fps: fps, loop: loop)
        while let next = pendingUpdatePlayback {
            pendingUpdatePlayback = nil
            guard next.epoch == playEpoch else { continue }
            await updatePlaybackCore(group: next.group, fps: next.fps, loop: next.loop)
        }
        updatePlaybackBusy = false
    }

    private func updatePlaybackCore(group: BoardGroup, fps: Int?, loop: Bool?) async {
        guard isPlaying || isPaused, activeGroupID == group.id,
              let epoch = activeEpoch, playEpoch == epoch,
              let revision = activeRevision,
              let anchor = currentAnchor, let playState else { return }
        guard let liveGroup = store.groups.first(where: { $0.id == group.id }),
              liveGroup.layoutRevision == revision else { return }

        // C1: same live-participant pruning `reanchor` uses — never touches
        // a board that isn't still exactly the one this group started with.
        // Run up front (even on the paused path below, which sends nothing
        // yet) so the 60fps-capability check just below reflects the boards
        // this update actually targets, not a stale/offline membership list.
        pruneParticipants()
        let capable = participants.values.allSatisfy { $0.session.connection.supports(.group60Fps) }
        let newIntervalMs = fps.map { groupIntervalMs(forFps: $0, capable: capable) } ?? anchor.intervalMs
        let newLoop = loop ?? anchor.loop

        // Paused: no live re-anchor to send — just remember the new
        // interval/loop on the anchor, applied by `resume()` next (B2).
        if isPaused {
            if let fps {
                requestedPausedFps = fps
                self.playState?.fps = fps
            }
            pausedPlaybackRevision += 1
            currentAnchor = GroupSchedule.Anchor(phoneUs: anchor.phoneUs, startFrame: anchor.startFrame, intervalMs: newIntervalMs, loop: newLoop)
            return
        }
        guard !participants.isEmpty else { return }

        // R15: bump before capturing `gen` (never while paused — that would
        // abort an in-flight pauseCore/step fan-out) so an in-flight
        // reanchor()/rejoin() pass that started before this speed/loop
        // change aborts at its next check instead of resending the OLD
        // anchor once this call commits the new one below. This call's own
        // `updatePlaybackCore` pass captures the bumped value immediately
        // after, so it can never abort itself.
        controlGeneration += 1
        let gen = controlGeneration // B1: captured before any await below

        // 4.7: sample every live participant's clock in parallel (boards
        // never wait on each other's round trips), and only *after* every
        // sample is back pick the switch time `T` and the frame to resume
        // from — picking `T` up front (the old order) meant sampling could
        // eat well past `T`'s own margin, so boards ended up jumping instead
        // of landing smoothly on the intended frame.
        var bootIds: [String: String] = [:]
        for (id, participant) in participants { bootIds[id] = participant.bootId }
        var freshEstimators: [String: ClockOffsetEstimator] = [:]
        await withTaskGroup(of: (String, ClockOffsetEstimator).self) { taskGroup in
            for (id, participant) in participants {
                taskGroup.addTask { @MainActor in
                    var estimator = self.estimators[id] ?? ClockOffsetEstimator()
                    estimator.removeAllSamples()
                    for _ in 0..<4 {
                        guard let sample = try? await self.takeClockSample(connection: participant.session.connection) else { continue }
                        estimator.addSample(sample, bootId: participant.bootId)
                    }
                    return (id, estimator)
                }
            }
            for await (id, estimator) in taskGroup {
                freshEstimators[id] = estimator
            }
        }
        for (id, estimator) in freshEstimators { estimators[id] = estimator }

        // N3/B1: re-check after the sampling awaits — a pause() that landed
        // mid-sampling must stop this pass before it ever picks a switch
        // time or sends a `group_start`.
        guard playEpoch == epoch, controlGeneration == gen, isPlaying, !isPaused, activeGroupID == group.id,
              store.groups.first(where: { $0.id == group.id })?.layoutRevision == revision else { return }

        let frameCount = playState.playback.frameCount

        // F4: firmware applies a `group_start` the moment it receives it and
        // holds `startFrame` until `atUs`, so the old future-`atUs` re-anchor
        // made a playing board jump ahead and freeze. Use the current phone
        // time: a slow board's RTT margin would make a fast board hold a
        // future anchor. The new timeline continues from the old one's frame AND
        // the part of it already shown, so a board applying it on time shows
        // no jump and one applying it a little early/late is off by about
        // that delay over the frame interval.
        let switchUs = nowUs()
        let next = GroupSchedule.speedChange(
            from: anchor, intervalMs: newIntervalMs, loop: newLoop, frameCount: frameCount,
            switchUs: switchUs
        )

        let commands = GroupSchedule.reanchorCommands(
            phoneAnchorUs: next.phoneUs, startFrame: next.startFrame, intervalMs: next.intervalMs,
            loop: next.loop, estimators: estimators.filter { participants[$0.key] != nil }, bootIds: bootIds,
            viewportXs: currentViewportXs(), timelineId: playState.timelineId
        )

        // Send `group_start` to every participant in parallel.
        var anyAccepted = false
        await withTaskGroup(of: Bool.self) { taskGroup in
            for (id, participant) in participants {
                guard let cmd = commands[id] else { continue }
                taskGroup.addTask { @MainActor in
                    // B1: recheck immediately before this board's send.
                    guard self.playEpoch == epoch, self.controlGeneration == gen, !self.isPaused else { return false }
                    do {
                        try await participant.session.connection.withOutput(participant.token) {
                            _ = try await participant.session.connection.requestReliable(cmd)
                        }
                        guard self.playEpoch == epoch, self.controlGeneration == gen else { return false } // N3/B1
                        self.memberStatus[id] = .playing
                        return true
                    } catch let linkError as RinaLinkError where linkError.code == 409 && linkError.error == "timeline_mismatch" {
                        guard self.playEpoch == epoch, self.controlGeneration == gen else { return false }
                        self.memberStatus[id] = .error("时间线不一致")
                        return false
                    } catch {
                        guard self.playEpoch == epoch, self.controlGeneration == gen else { return false } // N3/B1
                        self.memberStatus[id] = .error(RinaErrorText.message(for: error))
                        return false
                    }
                }
            }
            for await accepted in taskGroup where accepted { anyAccepted = true }
        }

        // 4.1 hardening: only commit the new anchor if at least one
        // participant actually accepted the `group_start` -- otherwise every
        // board is still running under the old anchor, and moving
        // `currentAnchor` forward would desync the next re-anchor/rejoin
        // pass from what the boards are actually showing.
        guard anyAccepted, playEpoch == epoch, controlGeneration == gen, !isPaused else { return } // N3/B1
        currentAnchor = next
        if let fps { self.playState?.fps = fps }

        // A member that finished a rejoin while this pass was sampling or
        // sending joined with the OLD anchor and was never sent the new one;
        // bring it onto the new timeline now instead of leaving it on the old
        // rate until the next full re-anchor.
        for (id, participant) in participants where commands[id] == nil {
            guard let estimator = estimators[id],
                  let cmd = GroupSchedule.reanchorCommands(
                    phoneAnchorUs: next.phoneUs, startFrame: next.startFrame, intervalMs: next.intervalMs,
                    loop: next.loop, estimators: [id: estimator], bootIds: [id: participant.bootId],
                    viewportXs: currentViewportXs(), timelineId: playState.timelineId
                  )[id] else { continue }
            guard playEpoch == epoch, controlGeneration == gen, !isPaused else { return } // B1
            do {
                try await participant.session.connection.withOutput(participant.token) {
                    _ = try await participant.session.connection.requestReliable(cmd)
                }
            } catch let linkError as RinaLinkError where linkError.code == 409 && linkError.error == "timeline_mismatch" {
                guard playEpoch == epoch, controlGeneration == gen else { return }
                memberStatus[id] = .error("时间线不一致")
            } catch {
                guard playEpoch == epoch, controlGeneration == gen else { return } // N3/B1
                memberStatus[id] = .error(RinaErrorText.message(for: error))
            }
        }
    }

    // MARK: - Pause / resume / step (app-level; no firmware timed-pause)

    /// C1: same live-participant pruning `reanchor`/`updatePlayback` use —
    /// never touches a board that isn't still exactly the one this group
    /// started with. Shared by `pause`/`resume`/`step`.
    private func pruneParticipants() {
        var survivors: [String: Participant] = [:]
        for (id, participant) in participants {
            let connection = participant.session.connection
            let sameConnection = connection.connectionState == .connected
                && connection.connectionGeneration == participant.generation
            guard sameConnection, connection.output.source == .group,
                  connection.output.isCurrent(participant.token) else {
                memberStatus.removeValue(forKey: id) // M3: falls back to live status
                if sameConnection, connection.output.source != .group || isOwnedElsewhere(connection) {
                    evictedByOwnership.insert(id) // N1: never auto-rejoined
                }
                continue
            }
            survivors[id] = participant
        }
        participants = survivors
        updateAllMembersOffline()
    }

    private func updateAllMembersOffline() {
        if let activeGroupID, let group = store.groups.first(where: { $0.id == activeGroupID }) {
            allMembersOffline = participants.isEmpty && group.members.allSatisfy { member in
                guard let session = session(for: member) else { return true }
                return session.connection.connectionState != .connected
            }
        } else {
            allMembersOffline = false
        }
    }

    /// Members that are connected again but no longer participants (they
    /// dropped and reconnected, e.g. while the group was paused and the
    /// re-anchor loop that would rejoin them wasn't running). Boards taken
    /// over by another feature (`evictedByOwnership`) don't count.
    private func reconnectedNonParticipants(_ group: BoardGroup) -> [BoardGroup.Member] {
        group.members.filter { member in
            let id = member.physicalBoardID
            guard participants[id] == nil, !evictedByOwnership.contains(id),
                  let session = session(for: member), session.connection.connectionState == .connected else { return false }
            let source = session.connection.output.source
            return source == nil || source == .group
        }
    }

    /// Paused group with reconnected members: pause/resume/step only reach
    /// participants, so bring everyone back by re-uploading and starting
    /// from `frame`, or (if `paused`) holding everyone on it.
    private func restartIncludingReconnected(group: BoardGroup, frame: Int, paused: Bool) async -> Bool {
        guard let playState, let anchor = currentAnchor else { return false }
        let fallbackParticipantIDs = Array(participants.keys)
        let fps = requestedPausedFps ?? playState.fps
        do {
            try await startGroup(group: group, text: playState.sourceText, fps: fps, loop: anchor.loop,
                                 start: paused ? .held(frame: frame) : .playing(frame: frame),
                                 display: display, adoption: nil)
        } catch {
            for id in fallbackParticipantIDs {
                memberStatus[id] = .error(RinaErrorText.message(for: error))
            }
            return false
        }
        return paused ? isPaused : isPlaying
    }

    // MARK: - Preview snapshot

    /// What the group preview draws while a group is playing or paused: the
    /// exact bitmap and per-slot viewports the boards were given, so the
    /// preview shows what the hardware shows rather than a re-render.
    public struct PlaybackSnapshot {
        public let groupID: UUID
        public let bitmap: ScrollBitmap
        /// Member order at `play()` time, left to right.
        public let memberOrder: [BoardGroup.Member]
        /// `viewportX` per slot of `memberOrder`.
        public let viewportXs: [Int]
        public let frameCount: Int
        /// Where the text sits at each frame; with a board's `viewportX` it
        /// gives exactly the frame that board shows.
        public let playback: ScrollPlayback
        /// The columns the boards show from the display's left edge: the
        /// static range depends on it.
        public let visibleWidth: Int
        public let sourceText: String
        /// Current frame interval, so the preview redraws at the playback
        /// rate rather than every display refresh.
        public let intervalMs: Int
    }

    /// The requested rate of the active group, capped by its current schedule.
    /// Retains 60 for a capable 17 ms schedule and 50 for a legacy 20 ms cap.
    public var activeFps: Int? {
        guard isPlaying || isPaused, let playState, let anchor = currentAnchor else { return nil }
        let cap = anchor.intervalMs < RinaLinkConstants.groupStartIntervalMsMinLegacy
            ? RinaLinkConstants.scrollFpsMax : RinaLinkConstants.groupScrollFpsMaxLegacy
        return min(cap, max(1, playState.fps))
    }

    /// `nil` unless a group is playing or paused.
    public var playbackSnapshot: PlaybackSnapshot? {
        guard let groupID = activeGroupID, isPlaying || isPaused, let playState else { return nil }
        return PlaybackSnapshot(
            groupID: groupID,
            bitmap: playState.bitmap,
            memberOrder: playState.memberOrder,
            viewportXs: playState.memberOrder.indices.map {
                viewportX(for: $0, mode: playState.mode, layout: playState.layout)
            },
            frameCount: playState.playback.frameCount,
            playback: playState.playback,
            visibleWidth: visibleWidth(playState),
            sourceText: playState.sourceText,
            intervalMs: currentAnchor?.intervalMs ?? ScrollRasterizer.intervalMs(forFps: playState.fps)
        )
    }

    /// The global frame the boards are showing now: `pausedFrame` while
    /// paused, else computed from the live anchor. `nil` when idle.
    public func currentFrame() -> Int? {
        guard let playState, isPlaying || isPaused else { return nil }
        if isPaused { return pausedFrame }
        guard let anchor = currentAnchor else { return nil }
        let frameCount = playState.playback.frameCount
        return GroupSchedule.frame(of: anchor, atPhoneUs: nowUs(), frameCount: frameCount)
    }

    /// One status read right after a stop: the board's cached status still
    /// says "scrolling" until its next push, which the Text page would show
    /// as a scroll to take over. The read changes nothing on the board. All
    /// boards are read together, after every stop has been sent, so no board
    /// waits for another's reply before it stops.
    private func refreshStatusesAfterStop(_ connections: [BoardConnection]) async {
        let reads = connections.map { connection in
            Task { @MainActor in _ = try? await connection.getStatus() }
        }
        for read in reads { await read.value }
    }

    /// The stitch playing or paused now that `boardID` is a member of, for a
    /// page that looks at that one board and must show the stitched playback.
    /// Only while the board still plays in it: a member that left by its own
    /// output, and a member of a mirror group, are not part of a stitched
    /// playback.
    public func engagedGroup(containing boardID: String) -> BoardGroup? {
        guard let id = activeGroupID, isPlaying || isPaused,
              let group = store.groups.first(where: { $0.id == id }), group.mode == .stitched,
              let member = group.members.first(where: { $0.physicalBoardID == boardID }),
              isLiveParticipant(member) else { return nil }
        return group
    }

    /// Whether the layout (member order, gaps) of `group` is locked: its text
    /// is scrolling (playing, paused or starting), or a scroll this app does
    /// not drive is still running on its boards. The order can be changed
    /// again after Stop.
    public func isLayoutLocked(group: BoardGroup) -> Bool {
        if activeGroupID == group.id && (isPlaying || isPaused) { return true }
        if isStarting && startingGroupID == group.id { return true }
        return hasOrphanedScroll(group: group)
    }

    /// Drag-to-swap from the group preview, by board identity. Refused with
    /// `layoutLocked` while the text scrolls; nothing is sent.
    public func swapMembers(group: BoardGroup, _ boardA: String, _ boardB: String) throws {
        try reorderMembers(group: group, boardA, boardB, swap: true)
    }

    /// Inserts a dragged member at the target slot and shifts its
    /// neighbours, with the same refusal while the text scrolls.
    public func moveMember(group: BoardGroup, from sourceID: String, to targetID: String) throws {
        try reorderMembers(group: group, sourceID, targetID, swap: false)
    }

    private func reorderMembers(group: BoardGroup, _ boardA: String, _ boardB: String, swap: Bool) throws {
        guard boardA != boardB,
              let before = store.groups.first(where: { $0.id == group.id }),
              let a = before.members.firstIndex(where: { $0.physicalBoardID == boardA }),
              let b = before.members.firstIndex(where: { $0.physicalBoardID == boardB }) else { return }
        if isLayoutLocked(group: before) { throw GroupPlayError.layoutLocked }
        if swap { store.swapMembers(groupID: group.id, a, b) }
        else { store.moveMember(groupID: group.id, from: a, to: b) }
    }

    /// N4: median of `values`, or `nil` if empty — used for the pause-frame
    /// margin so one outlier board's RTT doesn't set the schedule for
    /// everyone.
    private func median(_ values: [Int64]) -> Int64? {
        guard !values.isEmpty else { return nil }
        let sorted = values.sorted()
        let mid = sorted.count / 2
        if sorted.count % 2 == 0 {
            return (sorted[mid - 1] + sorted[mid]) / 2
        }
        return sorted[mid]
    }

    /// Pauses a playing group in place (BOARD_GROUP_SPEC.md §1.5: a holding
    /// `scroll_seek` exits group-timed mode): picks one common phone instant
    /// `T`, computes the global frame `n` every member is showing at `T` under
    /// the current anchor, stops re-anchoring, then sends every live
    /// participant `scroll_seek{frameIndex:n, viewportX, hold:true}` in
    /// parallel — so every board ends up paused on the identical frame. A
    /// member whose request fails is recorded `.error`; the others still end
    /// paused. Same live-participant/epoch/revision guards as `reanchor` (C1/N3).
    public func pause(group: BoardGroup) async {
        await pause(group: group, atFrame: nil)
    }

    /// `pause(group:)` holding `heldFrame` instead of the clock-derived frame.
    private func pause(group: BoardGroup, atFrame heldFrame: Int?) async {
        guard !isControlBusy else { return } // N5: ignore an overlapping pause tap
        isControlBusy = true
        await pauseCore(group: group, atFrame: heldFrame)
        isControlBusy = false
        drainPendingStep(group: group)
    }

    /// The actual pause body, with no busy-flag guard of its own — used by
    /// `pause()` (guarded/serialized, N5) and directly by `performStep(...)`
    /// (already running inside `step()`'s own busy section, so re-taking the
    /// guard there would deadlock/no-op).
    private func pauseCore(group: BoardGroup, atFrame heldFrame: Int? = nil) async {
        guard isPlaying, activeGroupID == group.id,
              let epoch = activeEpoch, playEpoch == epoch,
              let revision = activeRevision,
              let anchor = currentAnchor, let playState else { return }
        guard let liveGroup = store.groups.first(where: { $0.id == group.id }),
              liveGroup.layoutRevision == revision else { return }

        pruneParticipants()
        guard !participants.isEmpty else { return }

        reanchorTask?.cancel()
        reanchorTask = nil

        // N4: the pause frame is computed at "now" plus half the median
        // best RTT across participants — not a fixed margin — so boards
        // land on the frame they were actually showing instead of jumping
        // forward by a margin much larger than the real one-way delay.
        let halfRtts = participants.keys.compactMap { estimators[$0]?.bestRttUs.map { $0 / 2 } }
        let margin = median(halfRtts) ?? 0
        let phoneNow = nowUs() + margin
        let frameCount = playState.playback.frameCount
        let n = heldFrame ?? GroupSchedule.frame(of: anchor, atPhoneUs: phoneNow, frameCount: frameCount)

        // B1: flip state and bump `controlGeneration` synchronously, before
        // any await — including the send fan-out below. An in-flight
        // reanchor()/rejoin()/updatePlayback() pass captured this
        // generation at its own start and rechecks it (plus `!isPaused`)
        // after every await, so it aborts as soon as it next checks instead
        // of racing a `group_start` out after this pause.
        controlGeneration += 1
        let gen = controlGeneration
        isPlaying = false
        isPaused = true
        pausedFrame = n

        let snapshot = participants
        let edges = currentViewportXs()
        var anyAccepted = false
        await withTaskGroup(of: Bool.self) { taskGroup in
            for (id, participant) in snapshot {
                taskGroup.addTask { @MainActor in
                    guard self.playEpoch == epoch, self.controlGeneration == gen else { return false } // N3/B1
                    do {
                        try await participant.session.connection.withOutput(participant.token) {
                            _ = try await participant.session.connection.requestReliable(
                                .scrollSeek(frameIndex: n, viewportX: edges[id], hold: true))
                        }
                        guard self.playEpoch == epoch, self.controlGeneration == gen else { return false } // N3/B1
                        self.memberStatus[id] = .ready
                        return true
                    } catch {
                        guard self.playEpoch == epoch, self.controlGeneration == gen else { return false } // N3/B1
                        self.memberStatus[id] = .error(RinaErrorText.message(for: error))
                        return false
                    }
                }
            }
            for await accepted in taskGroup where accepted { anyAccepted = true }
        }

        // R14 residue: the up-front flip to `isPaused` above is
        // load-bearing (it's what lets an overlapping reanchor/rejoin/
        // updatePlayback pass see the pause immediately) — but if EVERY
        // board's pause send failed, none of them actually paused, and
        // leaving `isPaused` set would strand the UI showing paused controls
        // over boards that kept scrolling with nothing left running to fix
        // it. Heal back to playing and restart the re-anchor loop, same as
        // the play path started it with. Only this call's own epoch/
        // generation may still be current here — a pause/resume/stop/play
        // that landed meanwhile already owns this state instead.
        guard playEpoch == epoch, controlGeneration == gen else { return }
        if !anyAccepted, !snapshot.isEmpty {
            isPaused = false
            isPlaying = true
        }
        // Playing: re-anchors again. Held: watches for members coming back.
        startReanchorLoop(groupID: group.id, revision: revision, epoch: epoch)
    }

    /// N5: after `pause()`/`resume()`/`step()` releases the busy flag, kicks
    /// off any `step()` direction that got coalesced into
    /// `pendingStepDirection` while this call was in flight (e.g. a step tap
    /// that landed mid-pause) — fire-and-forget, since the caller has
    /// already returned.
    private func drainPendingStep(group: BoardGroup) {
        if pendingResume {
            pendingResume = false
            pendingStepDirection = 0
            Task { [weak self] in await self?.resume(group: group) }
            return
        }
        if let pending = pendingStaticMove {
            pendingStaticMove = nil
            Task { [weak self] in
                await self?.showStatic(group: group, ignoringGaps: pending.ignoringGaps, move: pending.move)
            }
            return
        }
        guard pendingStepDirection != 0 else { return }
        let direction = pendingStepDirection
        pendingStepDirection = 0
        Task { [weak self] in await self?.step(group: group, direction: direction) }
    }

    /// Resumes a paused group from `pausedFrame`: fresh clock samples (like
    /// `reanchor`), a fresh common phone start instant, then one `group_start`
    /// per live participant anchored at `pausedFrame` — restarting the
    /// re-anchor loop once every reachable board is back in group-timed
    /// playback. `intervalMs`/`loop` are whatever `updatePlayback` last stored
    /// while paused (or the play-time values if it was never called).
    public func resume(group: BoardGroup) async {
        guard !isControlBusy else { // N5: ignore an overlapping resume tap
            if isStaticMoveInFlight {
                pendingResume = true
                pendingStaticMove = nil
            }
            return
        }
        isControlBusy = true
        await resumeCore(group: group)
        isControlBusy = false
        drainPendingStep(group: group)
    }

    private func resumeCore(group: BoardGroup) async {
        guard isPaused, activeGroupID == group.id,
              let epoch = activeEpoch, playEpoch == epoch,
              let revision = activeRevision,
              let anchor = currentAnchor, let playState else { return }
        guard let liveGroup = store.groups.first(where: { $0.id == group.id }),
              liveGroup.layoutRevision == revision else { return }

        // The held loop stops here: a board it brought back during the clock
        // sampling below would miss this start. Scrolling runs across the
        // layout as configured, so every `group_start` below carries the
        // boards' own left edges again. A resume that does not start anything
        // leaves the group as it was held, loop and display included.
        reanchorTask?.cancel()
        reanchorTask = nil
        let heldDisplay = display
        display = .scrolling
        pendingStaticMove = nil
        isResuming = true
        defer {
            isResuming = false
            if isPaused, activeGroupID == group.id, playEpoch == epoch {
                display = heldDisplay
                startReanchorLoop(groupID: group.id, revision: revision, epoch: epoch)
            }
        }
        pruneParticipants()
        if !reconnectedNonParticipants(liveGroup).isEmpty {
            if await restartIncludingReconnected(group: liveGroup, frame: pausedFrame, paused: false) { return }
        }
        guard !participants.isEmpty else {
            lastPlayError = String(localized: "没有可用的面板，无法恢复多板组播放")
            lastPlayErrorGroupID = group.id
            return
        }

        let gen = controlGeneration // B1: captured before any await below

        // An edit can arrive during clock sampling OR group_start delivery.
        // Keep the group paused until one complete pass used the latest intent.
        while true {
            guard playEpoch == epoch, controlGeneration == gen, isPaused,
                  store.groups.first(where: { $0.id == group.id })?.layoutRevision == revision else { return }
            pruneParticipants()
            guard !participants.isEmpty else {
                lastPlayError = String(localized: "没有可用的面板，无法恢复多板组播放")
                lastPlayErrorGroupID = group.id
                return
            }
            let snapshot = participants
            var bootIds: [String: String] = [:]
            for (id, participant) in snapshot {
                bootIds[id] = participant.bootId
                var estimator = estimators[id] ?? ClockOffsetEstimator()
                estimator.removeAllSamples()
                for _ in 0..<4 {
                    guard playEpoch == epoch, controlGeneration == gen else { return }
                    guard let sample = try? await takeClockSample(connection: participant.session.connection) else { continue }
                    estimator.addSample(sample, bootId: participant.bootId)
                }
                estimators[id] = estimator
            }
            guard playEpoch == epoch, controlGeneration == gen else { return }
            pruneParticipants()
            guard !participants.isEmpty else {
                lastPlayError = String(localized: "没有可用的面板，无法恢复多板组播放")
                lastPlayErrorGroupID = group.id
                return
            }

            let intentRevision = pausedPlaybackRevision
            let liveAnchor = currentAnchor ?? anchor
            let capable = participants.values.allSatisfy { $0.session.connection.supports(.group60Fps) }
            let intervalMs = requestedPausedFps.map { groupIntervalMs(forFps: $0, capable: capable) } ?? liveAnchor.intervalMs
            let loop = liveAnchor.loop
            let worstRtt = participants.keys.compactMap { estimators[$0]?.bestRttUs }.max() ?? 0
            let phoneStart = nowUs() + max(400_000, 3 * worstRtt)
            let commands = GroupSchedule.reanchorCommands(
                phoneAnchorUs: phoneStart, startFrame: pausedFrame, intervalMs: intervalMs,
                loop: loop, estimators: estimators.filter { participants[$0.key] != nil }, bootIds: bootIds,
                viewportXs: currentViewportXs(), timelineId: playState.timelineId
            )

            var anyAccepted = false
            for (id, participant) in snapshot {
                guard playEpoch == epoch, controlGeneration == gen,
                      store.groups.first(where: { $0.id == group.id })?.layoutRevision == revision else { return }
                // Stop the stale fan-out at the first edit, then schedule the
                // latest values for ALL surviving participants on the next pass.
                guard pausedPlaybackRevision == intentRevision else { break }
                let connection = participant.session.connection
                guard participants[id]?.generation == participant.generation,
                      connection.connectionState == .connected,
                      connection.connectionGeneration == participant.generation,
                      connection.bootId == participant.bootId,
                      connection.output.source == .group,
                      connection.output.isCurrent(participant.token),
                      let cmd = commands[id] else { continue }
                do {
                    try await connection.withOutput(participant.token) {
                        _ = try await connection.requestReliable(cmd)
                    }
                    guard playEpoch == epoch, controlGeneration == gen else { return }
                    guard connection.connectionGeneration == participant.generation,
                          connection.output.isCurrent(participant.token) else { continue }
                    memberStatus[id] = .playing
                    anyAccepted = true
                } catch let linkError as RinaLinkError where linkError.code == 409 && linkError.error == "timeline_mismatch" {
                    guard playEpoch == epoch, controlGeneration == gen else { return }
                    memberStatus[id] = .error("时间线不一致")
                } catch {
                    guard playEpoch == epoch, controlGeneration == gen else { return }
                    memberStatus[id] = .error(RinaErrorText.message(for: error))
                }
            }
            guard playEpoch == epoch, controlGeneration == gen else { return }
            if pausedPlaybackRevision != intentRevision { continue }
            // Rejected commands leave the group paused with its latest intent.
            guard anyAccepted else {
                lastPlayError = String(localized: "没有可用的面板，无法恢复多板组播放")
                lastPlayErrorGroupID = group.id
                return
            }
            currentAnchor = GroupSchedule.Anchor(phoneUs: phoneStart, startFrame: pausedFrame, intervalMs: intervalMs, loop: loop)
            requestedPausedFps = nil
            isPaused = false
            isPlaying = true
            lastPlayError = nil
            lastPlayErrorGroupID = nil
            startReanchorLoop(groupID: group.id, revision: revision, epoch: epoch)
            return
        }
    }

    /// Steps the scroll while paused (or pauses first if the group was
    /// playing): `pausedFrame` moves by `direction`, wrapped if the current
    /// loop setting is on, else clamped, then every live participant is sent
    /// `scroll_seek{frameIndex:pausedFrame}` — never `scroll_step`, so every
    /// board lands on the exact same frame the app just computed rather than
    /// each stepping its own board-side state independently. The group shows
    /// its text as a scroll afterwards: a static display ends here.
    ///
    /// N5: overlapping step taps while one is already in flight are
    /// coalesced — their directions are summed into `pendingStepDirection`
    /// and applied as one further step once the in-flight one finishes,
    /// rather than firing a separate `scroll_seek` per tap.
    public func step(group: BoardGroup, direction: Int) async {
        guard !isControlBusy else {
            pendingStepDirection += direction
            return
        }
        isControlBusy = true
        var pendingDirection = direction
        while pendingDirection != 0 {
            let thisDirection = pendingDirection
            pendingDirection = 0
            await performSeek(group: group, plan: .scrollStep(thisDirection))
            pendingDirection += pendingStepDirection
            pendingStepDirection = 0
        }
        isControlBusy = false
        drainPendingStep(group: group)
    }

    /// Shows the group's text static: every member held on one frame, moved
    /// only by further calls. `move` says where: the home frame (the text
    /// from its first column, right after the selector changed), the same
    /// position (the gap setting changed), or a number of columns from where
    /// it is held. The frame always stays inside the static range, so a move
    /// past an end stops on it. A scrolling group is held directly on the
    /// target frame. Nothing is uploaded.
    ///
    /// Calls that overlap one in flight are folded into one further move,
    /// like `step`.
    public func showStatic(group: BoardGroup, ignoringGaps: Bool, move: StaticTextMove) async {
        guard !isControlBusy else {
            pendingStaticMove = (pendingStaticMove?.move.then(move) ?? move, ignoringGaps)
            pendingResume = false
            return
        }
        isControlBusy = true
        isStaticMoveInFlight = true
        var next: (move: StaticTextMove, ignoringGaps: Bool)? = (move, ignoringGaps)
        while let this = next {
            await performSeek(group: group, plan: .staticMove(this.move, ignoringGaps: this.ignoringGaps))
            next = pendingStaticMove
            pendingStaticMove = nil
        }
        isStaticMoveInFlight = false
        isControlBusy = false
        drainPendingStep(group: group)
    }

    /// The frames static text of the engaged group may be held on, with the
    /// gap setting given; nil when `group` is not engaged.
    public func staticRange(group: BoardGroup, ignoringGaps: Bool) -> ClosedRange<Int>? {
        guard activeGroupID == group.id, isPlaying || isPaused, let playState else { return nil }
        return playState.playback.staticRange(visibleWidth: staticVisibleWidth(playState, ignoringGaps: ignoringGaps))
    }

    private func staticVisibleWidth(_ playState: PlayState, ignoringGaps: Bool) -> Int {
        if playState.mode == .mirror { return MatrixGeometry.cols }
        return ignoringGaps ? playState.layout.gaplessWidth : playState.layout.virtualWidth
    }

    /// What one seek of the held group does.
    private enum SeekPlan {
        /// A step of the scroll, by a signed number of frames.
        case scrollStep(Int)
        /// A move of static text.
        case staticMove(StaticTextMove, ignoringGaps: Bool)
    }

    /// The body of one (possibly coalesced) `step()` or `showStatic()` call —
    /// see those for the busy-flag/coalescing wrappers (N5). Calls
    /// `pauseCore` directly rather than the public `pause()`: this runs
    /// inside the caller's own busy section already, so taking the busy
    /// guard again here would just no-op.
    private func performSeek(group: BoardGroup, plan: SeekPlan) async {
        guard activeGroupID == group.id, isPlaying || isPaused, let engaged = playState else { return }
        let playback = engaged.playback
        // The display this seek leaves the group in. It decides every
        // board's left edge, so it is set right before commands go out and
        // put back when none do.
        let previousDisplay = display
        let newDisplay: GroupTextDisplay
        switch plan {
        case .scrollStep: newDisplay = .scrolling
        case .staticMove(_, let ignoringGaps): newDisplay = .staticText(ignoringGaps: ignoringGaps)
        }
        func target(from frame: Int, loop: Bool) -> Int {
            switch plan {
            case .scrollStep(let direction):
                let count = playback.frameCount
                if loop { return ((frame + direction) % count + count) % count }
                return min(max(frame + direction, 0), count - 1)
            case .staticMove(let move, let ignoringGaps):
                return playback.staticFrame(
                    from: move.fromHome ? playback.homeFrame : frame, movedBy: move.columns,
                    visibleWidth: staticVisibleWidth(engaged, ignoringGaps: ignoringGaps))
            }
        }

        if isPlaying {
            switch plan {
            case .scrollStep:
                await pauseCore(group: group)
            case .staticMove:
                // Held on the target at once, without stopping somewhere else first.
                let from = currentFrame() ?? playback.homeFrame
                display = newDisplay
                await pauseCore(group: group, atFrame: target(from: from, loop: false))
                if !isPaused { display = previousDisplay }
                return
            }
        }
        guard isPaused, activeGroupID == group.id,
              let epoch = activeEpoch, playEpoch == epoch,
              let revision = activeRevision,
              let anchor = currentAnchor else { return }
        guard let liveGroup = store.groups.first(where: { $0.id == group.id }),
              liveGroup.layoutRevision == revision else { return }

        pruneParticipants()
        // A scroll step restarts everyone when a member is back but not in
        // the playback. Held text needs no restart: the boards that stayed
        // are moved, and the returning one is put on the new frame after.
        let returning = !reconnectedNonParticipants(liveGroup).isEmpty
        let isStaticMove = { if case .staticMove = plan { return true } else { return false } }()
        let needsRestart = returning && !isStaticMove
        guard returning || !participants.isEmpty else {
            lastPlayError = String(localized: "没有可用的面板，无法逐帧控制多板组")
            lastPlayErrorGroupID = group.id
            return
        }

        let newFrame = target(from: pausedFrame, loop: anchor.loop)
        if needsRestart {
            display = newDisplay
            if await restartIncludingReconnected(group: liveGroup, frame: newFrame, paused: true) { return }
            display = previousDisplay
            guard isPaused else {
                lastPlayError = String(localized: "没有可用的面板，无法逐帧控制多板组")
                lastPlayErrorGroupID = group.id
                return
            }
        }
        guard (isStaticMove && returning) || !participants.isEmpty else {
            lastPlayError = String(localized: "没有可用的面板，无法逐帧控制多板组")
            lastPlayErrorGroupID = group.id
            return
        }

        // B1: bump before the only await below (the send fan-out) — the
        // frame is fixed here regardless of per-board send outcome, same as
        // the original behaviour.
        controlGeneration += 1
        let gen = controlGeneration
        pausedFrame = newFrame
        display = newDisplay

        let snapshot = participants
        let edges = currentViewportXs()
        await withTaskGroup(of: Void.self) { taskGroup in
            for (id, participant) in snapshot {
                taskGroup.addTask { @MainActor in
                    guard self.playEpoch == epoch, self.controlGeneration == gen else { return } // N3/B1
                    do {
                        try await participant.session.connection.withOutput(participant.token) {
                            _ = try await participant.session.connection.requestReliable(
                                .scrollSeek(frameIndex: newFrame, viewportX: edges[id], hold: true))
                        }
                        guard self.playEpoch == epoch, self.controlGeneration == gen else { return } // N3/B1
                        self.memberStatus[id] = .ready
                    } catch {
                        guard self.playEpoch == epoch, self.controlGeneration == gen else { return } // N3/B1
                        self.memberStatus[id] = .error(RinaErrorText.message(for: error))
                    }
                }
            }
        }
        if isStaticMove, returning, playEpoch == epoch {
            // On its own task: an upload to the returning board must not
            // keep the next move waiting.
            let groupID = group.id
            Task { [weak self] in
                await self?.rejoinHeldReconnected(groupID: groupID, revision: revision, epoch: epoch)
            }
        }
    }

    #if DEBUG
    /// Test-only seam: runs one re-anchor pass synchronously instead of
    /// waiting for the 30s interval loop. Never called from production code.
    /// B4: uses the revision/epoch frozen at the last successful `play()`
    /// (`activeRevision`/`activeEpoch`) rather than the group's *current*
    /// live revision — reading the live revision here would always agree
    /// with itself and silently defeat `reanchor`'s own staleness guard.
    func debugReanchorNow() async {
        guard let groupID = activeGroupID, let revision = activeRevision, let epoch = activeEpoch else { return }
        await reanchor(groupID: groupID, revision: revision, epoch: epoch)
    }

    /// Test-only seam: runs one cheap `rejoinReconnected` pass synchronously
    /// instead of waiting for the 1 s tick (R6a). Never called from
    /// production code.
    func debugRejoinReconnectedNow() async {
        guard let groupID = activeGroupID, let revision = activeRevision, let epoch = activeEpoch else { return }
        await rejoinReconnected(groupID: groupID, revision: revision, epoch: epoch)
    }

    /// Test-only accessor: the epoch counter right now, so a test can
    /// snapshot it after one `play()` completes and later prove a re-anchor
    /// pass computed with that stale epoch is rejected once a second
    /// `play()` has bumped it (B4/N3).
    var debugPlayEpoch: Int { playEpoch }

    /// Test-only seam: like `debugReanchorNow()`, but takes an explicit
    /// `(groupID, revision, epoch)` instead of reading the coordinator's
    /// current `active*` state — lets a test simulate a re-anchor pass that
    /// was captured before a later `play()` superseded it.
    func debugReanchor(groupID: UUID, revision: Int, epoch: Int) async {
        await reanchor(groupID: groupID, revision: revision, epoch: epoch)
    }

    /// Test-only accessor: the current anchor's `intervalMs`, or `nil` if
    /// nothing is playing/paused -- lets a test prove a `group_start` every
    /// participant rejected left the anchor untouched (4.1 hardening).
    var debugAnchorIntervalMs: Int? { currentAnchor?.intervalMs }

    /// Test-only accessor: the active play's `timelineId`, so a test can
    /// script a rejoin's `GET_SCROLL_META` reply to agree with it (R6b).
    var debugTimelineId: String? { playState?.timelineId }

    /// Test-only proof that an unrelated stop did not cancel re-anchoring.
    var debugHasReanchorTask: Bool { reanchorTask != nil }
    #endif

    /// Other output (a face, a button, a stream sent to the group's boards)
    /// has taken every board this coordinator held as a Text-tab
    /// participant, which supersedes its scroll. Unlike `stop()`, sends
    /// nothing on the wire — what took the boards is what actually stops
    /// them; this only stops the coordinator from fighting that with a
    /// re-anchor or treating the boards as still playing.
    public func markSupersededByControl() {
        preparationID = UUID()
        adoptTask?.task.cancel()
        adoptTask = nil
        lastPlayError = nil
        lastPlayErrorGroupID = nil
        isStarting = false
        startingGroupID = nil
        pendingUpdatePlayback = nil
        pendingStepDirection = 0
        pendingStaticMove = nil
        pendingResume = false
        display = .scrolling
        playEpoch += 1
        controlGeneration += 1 // B1
        reanchorTask?.cancel()
        reanchorTask = nil
        isPlaying = false
        allMembersOffline = false
        isPaused = false
        pausedFrame = 0
        activeGroupID = nil
        activeRevision = nil
        activeEpoch = nil
        currentAnchor = nil
        requestedPausedFps = nil
        playState = nil
        // `claimedBoardIDs` covers a `play()` still mid `isStarting` (its
        // tokens are claimed before `participants` is ever populated) as
        // well as a fully joined play, so this clears memberStatus for
        // either case — not just the boards that had already become
        // `participants`.
        for id in claimedBoardIDs { memberStatus.removeValue(forKey: id) }
        for id in participants.keys { memberStatus.removeValue(forKey: id) }
        participants.removeAll()
        evictedByOwnership.removeAll()
        claimedBoardIDs.removeAll()
        // This bump just invalidated any in-flight `play()`'s own epoch, so
        // its `catch` block will no longer clear these itself (it only ever
        // clears them under its own matching epoch) — this call must take
        // over that responsibility instead of leaving the Text tab's upload
        // spinner stuck on.
        isStarting = false
        startingGroupID = nil
    }

    // MARK: - Stop

    /// H6/M3: only ever acts on a board this coordinator currently owns
    /// (`output.source == .group`) — a board a single-board action already
    /// took over is left alone. Ends ownership via `output.invalidate()`
    /// after `stop_scroll`, clears per-member status, and cancels re-anchor.
    public func stop(group: BoardGroup) async {
        stoppingGroups[group.id, default: 0] += 1
        defer {
            if let left = stoppingGroups[group.id], left > 1 { stoppingGroups[group.id] = left - 1 }
            else { stoppingGroups.removeValue(forKey: group.id) }
        }
        let targetsSharedState = activeGroupID == group.id || startingGroupID == group.id || adoptTask?.groupID == group.id
        var stopped: [BoardConnection] = []
        if !targetsSharedState {
            for member in group.members {
                let id = member.physicalBoardID
                guard participants[id] == nil, !claimedBoardIDs.contains(id),
                      let session = session(for: member),
                      session.connection.connectionState == .connected,
                      session.connection.output.source == .group
                          || (session.connection.output.source == nil && Self.isScrolling(session.connection)),
                      !isOwnedElsewhere(session.connection)
                else { continue }
                let token = session.connection.arbiter.request(
                    .group, on: session.connection, by: .user, continuing: true).token
                var stopError: Error?
                do {
                    try await session.connection.withOutput(token) {
                        _ = try await session.connection.requestReliable(Self.stopScroll(on: session.connection))
                    }
                } catch { stopError = error }
                // An active/start attempt may have claimed this board while
                // the stop reply was in flight. Its lease and status win.
                guard participants[id] == nil, !claimedBoardIDs.contains(id),
                      session.connection.output.isCurrent(token) else { continue }
                session.connection.arbiter.release(token, on: session.connection)
                if let stopError {
                    memberStatus[id] = .error(RinaErrorText.message(for: stopError))
                } else {
                    memberStatus.removeValue(forKey: id)
                    stopped.append(session.connection)
                }
            }
            await refreshStatusesAfterStop(stopped)
            return
        }
        lastPlayError = nil
        lastPlayErrorGroupID = nil
        preparationID = UUID()
        adoptTask?.task.cancel()
        adoptTask = nil
        isStarting = false
        startingGroupID = nil
        pendingUpdatePlayback = nil
        pendingStepDirection = 0
        pendingStaticMove = nil
        pendingResume = false
        display = .scrolling
        playEpoch += 1
        controlGeneration += 1 // B1
        let epoch = playEpoch // 4.3: captured right after this stop's own bump
        reanchorTask?.cancel()
        reanchorTask = nil
        isPlaying = false
        allMembersOffline = false
        isPaused = false
        pausedFrame = 0
        activeGroupID = nil
        activeRevision = nil
        activeEpoch = nil
        currentAnchor = nil
        requestedPausedFps = nil
        playState = nil
        // N2: clear before the awaited loop below, with the members to stop
        // captured up front (`group.members`, the parameter) — a concurrent
        // reader must not see this coordinator still claiming an anchor or
        // participant set mid-stop.
        let toStop = group.members
        participants.removeAll()
        for member in toStop {
            let id = member.physicalBoardID
            // 4.3/cross-group: a `play()` started while this `stop()`'s own
            // loop is still awaiting an earlier board's `stop_scroll` reply
            // bumps `playEpoch` again — from that point this stale `stop()`
            // must never touch a board that newer play claimed
            // (`claimedBoardIDs`), but a sibling board the newer play didn't
            // touch still belongs to this group and must still be stopped
            // (e.g. G1={A,B,C} stopping while G2={A,D} starts mid-stop must
            // still deliver `stop_scroll` to B and C).
            if playEpoch != epoch, claimedBoardIDs.contains(id) { continue }
            // A board whose lease a reconnect cleared (`source == nil`) but
            // that is still scrolling is as much this group's as one we own:
            // skipping it would leave it scrolling with Stop gone. A board
            // owned by anything else is still left alone (H6).
            guard let session = session(for: member),
                  session.connection.connectionState == .connected,
                  session.connection.output.source == .group
                      || (session.connection.output.source == nil && Self.isScrolling(session.connection)),
                  !isOwnedElsewhere(session.connection)
            else { continue }
            let token = session.connection.arbiter.request(
                .group, on: session.connection, by: .user, continuing: true).token
            var stopError: Error?
            do {
                try await session.connection.withOutput(token) {
                    _ = try await session.connection.requestReliable(Self.stopScroll(on: session.connection))
                }
            } catch { stopError = error }
            if playEpoch != epoch, claimedBoardIDs.contains(id) { continue }
            guard session.connection.output.isCurrent(token) else { continue }
            session.connection.arbiter.release(token, on: session.connection)
            if let stopError {
                memberStatus[id] = .error(RinaErrorText.message(for: stopError))
            } else {
                memberStatus.removeValue(forKey: id)
                stopped.append(session.connection)
            }
        }
        // Only this stop's own (still-current) epoch may declare "nothing is
        // claimed anymore" — a newer play's `claimedBoardIDs` must survive a
        // stale stop() finishing after it.
        if playEpoch == epoch { claimedBoardIDs.removeAll() }
        await refreshStatusesAfterStop(stopped)
    }
}

/// Loads the default font once, on a background thread. A failed load is
/// forgotten so the next play tries again.
actor DefaultFontCache {
    static let shared = DefaultFontCache()

    private let load: @Sendable () throws -> ArkPixelFont
    private var loading: Task<ArkPixelFont, Error>?

    init(load: @escaping @Sendable () throws -> ArkPixelFont = { try BoardGroupCoordinator.loadDefaultFont() }) {
        self.load = load
    }

    func font() async throws -> ArkPixelFont {
        if let loading { return try await loading.value }
        let task = Task.detached(priority: .userInitiated, operation: load)
        loading = task
        do {
            return try await task.value
        } catch {
            if loading == task { loading = nil }
            throw error
        }
    }
}
