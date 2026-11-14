import Foundation

/// The pure decision table behind output arbitration: what a request may do
/// given what each board is doing now. It holds no state and sends nothing;
/// the app's arbiter feeds it a snapshot and acts on the answer.
///
/// The one protected thing is a stitch that is preparing, playing or paused,
/// plus a board another device is driving on a group timeline. Everything
/// else is "latest explicit request wins", decided per board, so a request
/// never disturbs a board it did not name. A person's request is answered
/// as a whole (it may need one confirmation); an automatic one is answered
/// board by board.
public enum OutputArbitration {
    // MARK: - Inputs

    public enum Initiator: Sendable {
        /// A tap, click or keyboard shortcut in the app.
        case user
        /// A tap on the Watch: a person's request, but with nowhere to show
        /// a confirmation.
        case watch
        /// Anything the app does by itself: a cycle tick, a reconnect replay,
        /// launch restore, a hover preview.
        case automatic
    }

    public enum StitchPhase: Sendable {
        case standby, preparing, playing, paused
        /// A non-looping scroll that finished and holds its last frame.
        case ended

        public var locksOutput: Bool {
            switch self {
            case .preparing, .playing, .paused: return true
            case .standby, .ended: return false
            }
        }
    }

    public enum Tier: Int, Comparable, Sendable {
        case t0, t1, t2, t3

        public static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    /// What one board's output is doing.
    public enum BoardMode: Equatable, Sendable {
        case idle, manualFace, auto, liveStream, textScroll, syncedText, performance, video, lipSync, debug
        case stitched(slot: Int, phase: StitchPhase)
        /// The board reports group timing this device did not start.
        case observedTimeline
        /// Connected, but its first status has not arrived.
        case unknown
        /// No link. Nothing reaches it, so there is nothing to wait for or
        /// protect on it; a stitch member keeps its slot meanwhile.
        case offline

        /// `nil` while unknown or offline.
        public var tier: Tier? {
            switch self {
            case .idle, .manualFace: return .t0
            case .auto: return .t1
            case .liveStream, .textScroll, .syncedText, .performance, .video, .lipSync, .debug: return .t2
            case .stitched(_, let phase): return phase.locksOutput ? .t3 : .t0
            case .observedTimeline: return .t3
            case .unknown, .offline: return nil
            }
        }

        var isProtected: Bool { tier == .t3 }

        /// A member of a stitch this app is preparing, playing or holding
        /// paused. A board on another device's timeline is protected too,
        /// but nothing of ours runs on it.
        var locksStitch: Bool {
            if case .stitched(_, let phase) = self { return phase.locksOutput }
            return false
        }

        var isBusy: Bool { tier == .t1 || tier == .t2 }
    }

    public enum Content: Sendable {
        case face
        /// Previous / next face.
        case faceStep
        case auto
        /// Scrolling text. Its shape follows the boards it is sent to: one
        /// board, several boards showing the same text, or one whole stitch.
        case text
        case liveStream, lipSync, performance, video, debug

        var tier: Tier {
            switch self {
            case .face, .faceStep: return .t0
            case .auto: return .t1
            case .text, .liveStream, .lipSync, .performance, .video, .debug: return .t2
            }
        }
    }

    public enum Maintenance: Sendable {
        case reboot, firmwareUpdate, switchTransport, changeWiFi
    }

    public enum Request: Equatable, Sendable {
        /// Ticking, unticking, "only this board".
        case changeSelection
        case content(Content, boards: [String])
        /// Brightness, colour, auto interval, hint LED, identify.
        case setting(boards: [String])
        /// The stitch's own pause, resume, step, speed, loop or stop.
        case stitchTransport(UUID)
        /// Reordering members or changing a gap.
        case editStitchLayout(UUID)
        case formStitch(boards: [String])
        case unstitch(UUID)
        /// One member steps out of the running playback; the rest go on.
        case leaveStitch(board: String)
        case removeMember(board: String)
        case deleteLayout(UUID)
        case forgetBoard(String)
        case disconnect(board: String)
        case maintenance(Maintenance, board: String)
        /// Renaming a board, or editing its stored faces.
        case boardMetadata(board: String)
    }

    /// The snapshot a decision is made against.
    public struct Context: Sendable {
        /// By `physicalBoardID`. A board with no entry counts as `.unknown`.
        public var modes: [String: BoardMode]
        public var stitches: [EngagedStitch]
        /// By `physicalBoardID`: the activity this app runs on the board.
        public var activities: [String: UUID]
        /// How many boards are connected right now, saved or offline ones
        /// not counted. With exactly one there is nothing a mode switch
        /// could surprise, so its labelled button is the confirmation. Nil
        /// counts the boards in `modes` that are not offline.
        public var connectedBoardCount: Int?

        public init(modes: [String: BoardMode], stitches: [EngagedStitch] = [], activities: [String: UUID] = [:],
                    connectedBoardCount: Int? = nil) {
            self.modes = modes
            self.stitches = stitches
            self.activities = activities
            self.connectedBoardCount = connectedBoardCount
        }

        var hasOneConnectedBoard: Bool {
            (connectedBoardCount ?? modes.values.filter { $0 != .offline }.count) == 1
        }

        /// Of `boards`, those `content` would take out of another mode group.
        func switching(_ boards: [String], to content: Content) -> [String] {
            boards.filter { mode(of: $0).modeGroup.map { $0 != content.modeGroup } ?? false }
        }

        func mode(of board: String) -> BoardMode { modes[board] ?? .unknown }

        func stitch(containing board: String) -> EngagedStitch? {
            stitches.first { $0.memberIDs.contains(board) }
        }

        /// A reachable member that is no longer playing in its stitch: it
        /// left by its own output and is in another mode now.
        func hasLeft(stitch board: String) -> Bool {
            switch mode(of: board) {
            case .stitched, .offline, .unknown: return false
            default: return true
            }
        }

        func isLocked(_ stitch: EngagedStitch) -> Bool {
            stitch.memberIDs.contains { mode(of: $0).locksStitch }
        }

        func unknown(_ boards: [String]) -> [String] {
            boards.filter { mode(of: $0) == .unknown }
        }

        func busy(_ boards: [String]) -> [String] {
            boards.filter { mode(of: $0).isBusy }
        }
    }

    // MARK: - Outputs

    /// What to do once a request may go ahead.
    public struct Plan: Equatable, Sendable {
        /// The boards the request acts on.
        public var boards: [String]
        /// Of `boards`, those whose current activity ends on that board
        /// only; the activity goes on elsewhere while it has members left.
        public var interrupted: [String]
        /// Stitches whose playback stops first. They stay engaged.
        public var stopsPlayback: [UUID]
        /// Members that step out of their stitch's playback and do not
        /// rejoin by themselves.
        public var leaving: [String]
        /// Stitches taken apart.
        public var dissolves: [UUID]
        /// Requested boards an automatic request leaves alone, one entry
        /// per reason, for the status on each board's row.
        public var skipped: [Refusal]

        public init(boards: [String], interrupted: [String] = [], stopsPlayback: [UUID] = [],
                    leaving: [String] = [], dissolves: [UUID] = [], skipped: [Refusal] = []) {
            self.boards = boards
            self.interrupted = interrupted
            self.stopsPlayback = stopsPlayback
            self.leaving = leaving
            self.dissolves = dissolves
            self.skipped = skipped
        }
    }

    /// A button of a confirmation, besides Cancel (always offered).
    public enum Option: Sendable {
        /// The destructive default: do what was asked.
        case proceed
        /// Send only to the boards the confirmation is not about: those
        /// that are not protected, or are already in the requested mode.
        case onlyOtherBoards
        /// Only the named members leave the playback; the rest go on.
        case onlyTheseBoardsLeave
    }

    public struct Conflict: Equatable, Sendable {
        public enum Reason: Sendable {
            case stitchPlaying, observedTimeline
            case unstitch, memberLeaves, removal, memberDisconnects, memberMaintenance
            /// The request takes boards out of another mode group. Nothing
            /// is protected; the person is asked because the boards would
            /// stop what they are doing.
            case modeSwitch
        }

        public var reason: Reason
        public var stitches: [UUID]
        /// The boards the confirmation is about.
        public var protectedBoards: [String]
        /// Of `protectedBoards`, those another device is driving: going on
        /// takes them off that device's playback, whatever `reason` says.
        public var observedBoards: [String] = []
        /// The requested boards that leave another mode group. With
        /// `.modeSwitch` these are the boards asked about; with a stitch
        /// reason they are one more sentence of the same confirmation.
        public var switchingBoards: [String] = []
        /// The requested boards that are free.
        public var otherBoards: [String]
        public var options: [Option]

        public init(reason: Reason, stitches: [UUID], protectedBoards: [String], observedBoards: [String] = [],
                    switchingBoards: [String] = [], otherBoards: [String], options: [Option]) {
            self.reason = reason
            self.stitches = stitches
            self.protectedBoards = protectedBoards
            self.observedBoards = observedBoards
            self.switchingBoards = switchingBoards
            self.otherBoards = otherBoards
            self.options = options
        }
    }

    public struct Refusal: Equatable, Sendable {
        public enum Reason: Sendable {
            /// It would interrupt a stitch; the Watch cannot ask.
            case confirmOnPhone
            /// An automatic request never interrupts protected output.
            case protected
            /// An automatic request never takes over an activity of the same
            /// or a higher tier.
            case outranked
            /// An automatic request never writes before the first status.
            case statusUnknown
            /// An automatic request never takes a board into a mode group
            /// it is not in.
            case otherMode
            /// The request names a stitch or member that is not in the state
            /// it needs.
            case notApplicable
        }

        public var reason: Reason
        public var boards: [String]
    }

    public enum Decision: Equatable, Sendable {
        case proceed(Plan)
        case confirm(Conflict)
        /// Nothing is done. One entry per reason.
        case refuse([Refusal])
        /// Decide again once these boards have reported a status.
        case awaitStatus([String])
    }

    // MARK: - Decisions

    /// - Parameter activity: for an automatic request, the activity it
    ///   belongs to. On the boards that activity already runs on, the
    ///   request is the activity going on (a cycle tick, a re-anchor, a
    ///   replay after reconnect), not a takeover.
    public static func decide(_ request: Request, by initiator: Initiator, continuing activity: UUID? = nil,
                              in context: Context) -> Decision {
        if initiator == .automatic, let decision = decideAutomatic(request, continuing: activity, in: context) {
            return decision
        }
        let unknown = context.unknown(statusBoards(request, in: context))
        guard unknown.isEmpty else {
            return initiator == .automatic
                ? .refuse([Refusal(reason: .statusUnknown, boards: unknown)])
                : .awaitStatus(unknown)
        }
        switch evaluate(request, in: context) {
        case .free(let plan):
            return .proceed(plan)
        case .notApplicable(let boards):
            return .refuse([Refusal(reason: .notApplicable, boards: boards)])
        case .conflict(let conflict, _):
            switch initiator {
            case .user: return .confirm(conflict)
            // The Watch asks about a mode switch itself; only a stitch
            // needs the phone.
            case .watch where conflict.reason == .modeSwitch: return .confirm(conflict)
            case .watch: return .refuse([Refusal(reason: .confirmOnPhone, boards: conflict.protectedBoards)])
            case .automatic: return .refuse([Refusal(reason: .protected, boards: conflict.protectedBoards)])
            }
        }
    }

    /// Decides again when the person confirms `option` of the confirmation
    /// `asked`, against the state at that moment: a conflict that has gone
    /// is simply carried out, one that changed but still offers `option` is
    /// carried out on the new facts, and anything else is `nil` (stale; ask
    /// the person to retry).
    public static func resolve(_ request: Request, asked: Conflict, choosing option: Option,
                               in context: Context) -> Plan? {
        guard context.unknown(statusBoards(request, in: context)).isEmpty else { return nil }
        var request = request
        if option == .onlyOtherBoards {
            // The person chose not to send to the boards they were asked
            // about; that holds even if those boards have become free since.
            guard case .content(let content, let boards) = request else { return nil }
            let remaining = boards.filter { !asked.protectedBoards.contains($0) }
            guard !remaining.isEmpty else { return nil }
            request = .content(content, boards: remaining)
        }
        switch evaluate(request, in: context) {
        case .free(let plan):
            return plan
        case .notApplicable:
            return nil
        case .conflict(let now, let plans):
            // Nothing beyond what the person was told is carried out: a
            // board that would newly leave its mode, or protection that
            // was not there when they were asked.
            let toldOfSwitches = Set(now.switchingBoards).isSubset(of: asked.switchingBoards)
            let toldOfProtection = now.reason == .modeSwitch || asked.reason != .modeSwitch
            if option == .onlyOtherBoards {
                return plans[now.reason == .modeSwitch && toldOfSwitches ? .proceed : .onlyOtherBoards]
            }
            return toldOfSwitches && toldOfProtection ? plans[option] : nil
        }
    }

    /// An automatic content or setting request goes to the boards it may
    /// write and names the rest, so one busy board does not hold the others
    /// back. `nil` for any other request.
    private static func decideAutomatic(_ request: Request, continuing activity: UUID?,
                                        in context: Context) -> Decision? {
        let content: Content?
        let targets: [String]
        switch request {
        case .content(let kind, let boards): (content, targets) = (kind, boards)
        case .setting(let boards): (content, targets) = (nil, wholeStitches(boards, in: context))
        default: return nil
        }
        var allowed: [String] = [], own: [String] = []
        var unknown: [String] = [], protected: [String] = [], outranked: [String] = [], otherMode: [String] = []
        for board in targets {
            let mode = context.mode(of: board)
            if mode == .unknown {
                unknown.append(board)
            } else if let content {
                if let activity, context.activities[board] == activity {
                    allowed.append(board)
                    own.append(board)
                } else if mode.isProtected {
                    protected.append(board)
                } else if let tier = mode.tier, tier != .t0, content.tier <= tier {
                    outranked.append(board)
                } else if let group = mode.modeGroup, group != content.modeGroup {
                    otherMode.append(board)
                } else {
                    allowed.append(board)
                }
            } else {
                allowed.append(board)
            }
        }
        let skipped = [
            Refusal(reason: .statusUnknown, boards: unknown), Refusal(reason: .protected, boards: protected),
            Refusal(reason: .outranked, boards: outranked), Refusal(reason: .otherMode, boards: otherMode),
        ].filter { !$0.boards.isEmpty }
        if allowed.isEmpty, !skipped.isEmpty { return .refuse(skipped) }
        return .proceed(Plan(
            boards: allowed, interrupted: context.busy(allowed.filter { !own.contains($0) }), skipped: skipped
        ))
    }

    // MARK: - Stitch members

    public enum MemberState: Equatable, Sendable {
        case active
        /// Lost its link. Keeps its slot and rejoins by itself.
        case dropped
        /// Left on purpose (confirmed in the app, a button on the board,
        /// another device). Rejoins only when asked; `linked` follows its
        /// link meanwhile, so a rejoin asked while it is away waits for it.
        case left(linked: Bool)
    }

    public enum MemberEvent: Sendable {
        case linkLost, linkRestored
        /// The member is connected but no longer on the stitch's timeline.
        case leftTimeline
        case rejoinRequested
    }

    public static func memberState(_ state: MemberState, after event: MemberEvent) -> MemberState {
        switch (state, event) {
        case (.active, .linkLost): return .dropped
        case (.dropped, .linkRestored): return .active
        case (.active, .leftTimeline): return .left(linked: true)
        case (.left, .linkLost): return .left(linked: false)
        case (.left, .linkRestored): return .left(linked: true)
        case (.left(let linked), .rejoinRequested): return linked ? .active : .dropped
        default: return state
        }
    }

    // MARK: - Table

    private enum Evaluation {
        case free(Plan)
        case conflict(Conflict, plans: [Option: Plan])
        case notApplicable([String])
    }

    /// The boards whose state the answer to `request` depends on. Nothing
    /// is decided while one of them has not reported yet, so it cannot turn
    /// out to have been playing a stitch or on another device's timeline.
    /// A person's setting needs none: settings never break group timing.
    private static func statusBoards(_ request: Request, in context: Context) -> [String] {
        switch request {
        case .content(_, let boards):
            return boards
        case .formStitch(let boards):
            return wholeStitches(boards, in: context)
        case .unstitch(let id), .deleteLayout(let id):
            return context.stitches.first { $0.id == id }?.memberIDs ?? []
        case .removeMember(let board), .forgetBoard(let board):
            return context.stitch(containing: board)?.memberIDs ?? []
        case .leaveStitch(let board), .disconnect(let board), .maintenance(_, let board):
            // Outside a stitch these never ask, whatever the board shows.
            return context.stitch(containing: board) == nil ? [] : [board]
        case .changeSelection, .setting, .stitchTransport, .editStitchLayout, .boardMetadata:
            return []
        }
    }

    /// `boards` with every stitch member among them replaced by its whole
    /// stitch, each board once.
    private static func wholeStitches(_ boards: [String], in context: Context) -> [String] {
        var seen = Set<String>()
        return boards.flatMap { context.stitch(containing: $0)?.memberIDs ?? [$0] }
            .filter { seen.insert($0).inserted }
    }

    private static func evaluate(_ request: Request, in context: Context) -> Evaluation {
        switch request {
        case .changeSelection:
            return .free(Plan(boards: []))

        case .content(let content, let boards):
            return evaluateContent(content, boards: boards, in: context)

        case .setting(let boards):
            // A setting sent to a stitch member goes to the whole stitch.
            return .free(Plan(boards: wholeStitches(boards, in: context)))

        case .stitchTransport(let id), .editStitchLayout(let id):
            guard let stitch = context.stitches.first(where: { $0.id == id }) else { return .notApplicable([]) }
            return .free(Plan(boards: stitch.memberIDs))

        case .formStitch(let boards):
            let observed = boards.filter { context.mode(of: $0) == .observedTimeline }
            let previous = context.stitches.filter { stitch in boards.contains { stitch.memberIDs.contains($0) } }
            // The boards that move into the new stitch leave the old one; its
            // other members go on playing (row 13, 3.7).
            let leaving = boards.filter { board in
                previous.contains { context.isLocked($0) && $0.memberIDs.contains(board) }
            }
            let plan = Plan(boards: boards, interrupted: context.busy(boards), leaving: leaving)
            let asked = boards.filter { context.stitch(containing: $0) != nil || observed.contains($0) }
            guard !asked.isEmpty else { return .free(plan) }
            return confirm(previous.isEmpty ? .observedTimeline : .removal, stitches: previous, boards: asked,
                           observed: observed, plan: plan)

        case .unstitch(let id):
            guard let stitch = context.stitches.first(where: { $0.id == id }) else { return .notApplicable([]) }
            return confirm(.unstitch, stitches: [stitch], boards: stitch.memberIDs, plan: Plan(
                boards: stitch.memberIDs, stopsPlayback: context.isLocked(stitch) ? [id] : [], dissolves: [id]
            ))

        case .leaveStitch(let board):
            guard let stitch = context.stitch(containing: board), isRunning(board, in: context) else {
                return .notApplicable([board])
            }
            return confirm(.memberLeaves, stitches: [stitch], boards: [board],
                           plan: Plan(boards: [board], leaving: [board]))

        case .removeMember(let board), .forgetBoard(let board):
            guard let stitch = context.stitch(containing: board) else { return .free(Plan(boards: [board])) }
            // The member leaves; the others keep playing, not re-anchored (3.7).
            return confirm(.removal, stitches: [stitch], boards: [board], plan: Plan(
                boards: [board], leaving: context.isLocked(stitch) ? [board] : []
            ))

        case .deleteLayout(let id):
            guard let stitch = context.stitches.first(where: { $0.id == id }) else { return .free(Plan(boards: [])) }
            return confirm(.removal, stitches: [stitch], boards: stitch.memberIDs, plan: Plan(
                boards: stitch.memberIDs, stopsPlayback: context.isLocked(stitch) ? [id] : [], dissolves: [id]
            ))

        case .disconnect(let board):
            guard let stitch = context.stitch(containing: board), isRunning(board, in: context) else {
                return .free(Plan(boards: [board]))
            }
            return confirm(.memberDisconnects, stitches: [stitch], boards: [board], plan: Plan(boards: [board]))

        case .maintenance(_, let board):
            guard let stitch = context.stitch(containing: board), context.mode(of: board).locksStitch else {
                return .free(Plan(boards: [board]))
            }
            return confirm(.memberMaintenance, stitches: [stitch], boards: [board], plan: Plan(boards: [board]))

        case .boardMetadata(let board):
            return .free(Plan(boards: [board]))
        }
    }

    private static func evaluateContent(_ content: Content, boards: [String], in context: Context) -> Evaluation {
        let observed = boards.filter { context.mode(of: $0) == .observedTimeline }
        // Text sent to exactly one stitch that is scrolling is that
        // stitch's own playback, so resending it is never an interruption,
        // unless it would take a member off another device's playback.
        if content == .text, observed.isEmpty,
           let stitch = context.stitches.first(where: { Set($0.memberIDs) == Set(boards) }),
           context.isLocked(stitch),
           !stitch.memberIDs.contains(where: { context.hasLeft(stitch: $0) }) {
            return .free(Plan(boards: stitch.memberIDs, interrupted: context.busy(stitch.memberIDs)))
        }
        let protected = boards.filter { context.mode(of: $0).isProtected }
        let others = boards.filter { !protected.contains($0) }
        let interrupted = context.busy(others)
        let switching = context.switching(others, to: content)
        guard !protected.isEmpty else {
            let plan = Plan(boards: boards, interrupted: interrupted)
            guard !switching.isEmpty, !context.hasOneConnectedBoard else { return .free(plan) }
            // Offered only when a board already in the requested mode is
            // left to send to.
            let staying = others.filter { !switching.contains($0) }
            var options: [Option] = [.proceed]
            var plans: [Option: Plan] = [.proceed: plan]
            if staying.contains(where: { context.mode(of: $0).modeGroup == content.modeGroup }) {
                options.append(.onlyOtherBoards)
                plans[.onlyOtherBoards] = Plan(boards: staying, interrupted: context.busy(staying))
            }
            return .conflict(
                Conflict(reason: .modeSwitch, stitches: [], protectedBoards: switching,
                         switchingBoards: switching, otherBoards: staying, options: options),
                plans: plans
            )
        }

        // Only what this app is playing can be stopped or stepped out of.
        let members = protected.filter { context.mode(of: $0).locksStitch && context.stitch(containing: $0) != nil }
        let stitches = context.stitches.filter { stitch in members.contains { stitch.memberIDs.contains($0) } }
        var options: [Option] = [.proceed]
        var plans: [Option: Plan] = [
            .proceed: Plan(boards: boards, interrupted: interrupted, stopsPlayback: stitches.map(\.id)),
        ]
        if !others.isEmpty {
            options.append(.onlyOtherBoards)
            plans[.onlyOtherBoards] = Plan(boards: others, interrupted: interrupted)
        }
        // Hidden when the request covers a whole stitch: then nobody is left
        // to go on playing.
        let leavesSomeonePlaying = !stitches.isEmpty && stitches.allSatisfy { stitch in
            stitch.memberIDs.contains { !boards.contains($0) }
        }
        if leavesSomeonePlaying {
            options.append(.onlyTheseBoardsLeave)
            plans[.onlyTheseBoardsLeave] = Plan(boards: boards, interrupted: interrupted, leaving: members)
        }
        let conflict = Conflict(
            reason: stitches.isEmpty ? .observedTimeline : .stitchPlaying,
            stitches: stitches.map(\.id), protectedBoards: protected, observedBoards: observed,
            switchingBoards: switching, otherBoards: others, options: options
        )
        return .conflict(conflict, plans: plans)
    }

    /// Playing or paused: the phases in which the rest of a stitch can go on
    /// without this member.
    private static func isRunning(_ board: String, in context: Context) -> Bool {
        switch context.mode(of: board) {
        case .stitched(_, .playing), .stitched(_, .paused): return true
        default: return false
        }
    }

    private static func confirm(_ reason: Conflict.Reason, stitches: [EngagedStitch], boards: [String],
                                observed: [String] = [], plan: Plan) -> Evaluation {
        .conflict(
            Conflict(reason: reason, stitches: stitches.map(\.id), protectedBoards: boards,
                     observedBoards: observed, otherBoards: [], options: [.proceed]),
            plans: [.proceed: plan]
        )
    }
}
