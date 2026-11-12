import Foundation

/// The pure decision table behind output arbitration: what a request may do
/// given what each board is doing now. It holds no state and sends nothing;
/// the app's arbiter feeds it a snapshot and acts on the answer.
///
/// The one protected thing is a stitch that is preparing, playing or paused,
/// plus a board another device is driving on a group timeline. Everything
/// else is "latest explicit request wins", decided per board, so a request
/// never disturbs a board it did not name.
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

        /// `nil` while unknown.
        public var tier: Tier? {
            switch self {
            case .idle, .manualFace: return .t0
            case .auto: return .t1
            case .liveStream, .textScroll, .syncedText, .performance, .video, .lipSync, .debug: return .t2
            case .stitched(_, let phase): return phase.locksOutput ? .t3 : .t0
            case .observedTimeline: return .t3
            case .unknown: return nil
            }
        }

        var isProtected: Bool { tier == .t3 }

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

        public init(modes: [String: BoardMode], stitches: [EngagedStitch] = []) {
            self.modes = modes
            self.stitches = stitches
        }

        func mode(of board: String) -> BoardMode { modes[board] ?? .unknown }

        func stitch(containing board: String) -> EngagedStitch? {
            stitches.first { $0.memberIDs.contains(board) }
        }

        func isLocked(_ stitch: EngagedStitch) -> Bool {
            stitch.memberIDs.contains { mode(of: $0).isProtected }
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

        public init(boards: [String], interrupted: [String] = [], stopsPlayback: [UUID] = [],
                    leaving: [String] = [], dissolves: [UUID] = []) {
            self.boards = boards
            self.interrupted = interrupted
            self.stopsPlayback = stopsPlayback
            self.leaving = leaving
            self.dissolves = dissolves
        }
    }

    /// A button of a confirmation, besides Cancel (always offered).
    public enum Option: Sendable {
        /// The destructive default: do what was asked.
        case proceed
        /// Send only to the boards that are not protected.
        case onlyOtherBoards
        /// Only the named members leave the playback; the rest go on.
        case onlyTheseBoardsLeave
    }

    public struct Conflict: Equatable, Sendable {
        public enum Reason: Sendable {
            case stitchPlaying, observedTimeline
            case unstitch, memberLeaves, removal, memberDisconnects, memberMaintenance
        }

        public var reason: Reason
        public var stitches: [UUID]
        /// The boards the confirmation is about.
        public var protectedBoards: [String]
        /// The requested boards that are free.
        public var otherBoards: [String]
        public var options: [Option]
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
        case refuse(Refusal)
        /// Decide again once these boards have reported a status.
        case awaitStatus([String])
    }

    // MARK: - Decisions

    public static func decide(_ request: Request, by initiator: Initiator, in context: Context) -> Decision {
        if let gate = statusGate(request, by: initiator, in: context) { return gate }
        if initiator == .automatic, case .content(let content, let boards) = request {
            let blocking = boards.filter { board in
                guard let tier = context.mode(of: board).tier else { return false }
                return tier != .t0 && content.tier <= tier
            }
            if !blocking.isEmpty {
                let protected = blocking.filter { context.mode(of: $0).isProtected }
                return .refuse(protected.isEmpty
                    ? Refusal(reason: .outranked, boards: blocking)
                    : Refusal(reason: .protected, boards: protected))
            }
        }
        switch evaluate(request, in: context) {
        case .free(let plan):
            return .proceed(plan)
        case .notApplicable(let boards):
            return .refuse(Refusal(reason: .notApplicable, boards: boards))
        case .conflict(let conflict, _):
            switch initiator {
            case .user: return .confirm(conflict)
            case .watch: return .refuse(Refusal(reason: .confirmOnPhone, boards: conflict.protectedBoards))
            case .automatic: return .refuse(Refusal(reason: .protected, boards: conflict.protectedBoards))
            }
        }
    }

    /// Decides again when the person confirms, against the state at that
    /// moment: a conflict that has gone is simply carried out, one that
    /// changed but still offers `option` is carried out on the new facts, and
    /// anything else is `nil` (stale; ask the person to retry).
    public static func resolve(_ request: Request, choosing option: Option, in context: Context) -> Plan? {
        guard statusGate(request, by: .user, in: context) == nil else { return nil }
        switch evaluate(request, in: context) {
        case .free(let plan): return plan
        case .notApplicable: return nil
        case .conflict(_, let plans): return plans[option]
        }
    }

    // MARK: - Stitch members

    public enum MemberState: Sendable {
        case active
        /// Lost its link. Keeps its slot and rejoins by itself.
        case dropped
        /// Left on purpose (confirmed in the app, a button on the board,
        /// another device). Rejoins only when asked.
        case left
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
        case (.active, .leftTimeline): return .left
        case (.left, .rejoinRequested): return .active
        default: return state
        }
    }

    // MARK: - Table

    private enum Evaluation {
        case free(Plan)
        case conflict(Conflict, plans: [Option: Plan])
        case notApplicable([String])
    }

    /// Nothing is written to a board whose state is not known yet, so it
    /// cannot turn out to have been a stitch member. A person's setting is
    /// let through: settings never break group timing.
    private static func statusGate(_ request: Request, by initiator: Initiator, in context: Context) -> Decision? {
        let boards: [String]
        let isContent: Bool
        switch request {
        case .content(_, let targets): (boards, isContent) = (targets, true)
        case .setting(let targets): (boards, isContent) = (targets, false)
        default: return nil
        }
        let unknown = boards.filter { context.mode(of: $0) == .unknown }
        guard !unknown.isEmpty else { return nil }
        if initiator == .automatic { return .refuse(Refusal(reason: .statusUnknown, boards: unknown)) }
        return isContent ? .awaitStatus(unknown) : nil
    }

    private static func evaluate(_ request: Request, in context: Context) -> Evaluation {
        switch request {
        case .changeSelection:
            return .free(Plan(boards: []))

        case .content(let content, let boards):
            return evaluateContent(content, boards: boards, in: context)

        case .setting(let boards):
            // A setting sent to a stitch member goes to the whole stitch.
            var seen = Set<String>()
            let expanded = boards.flatMap { context.stitch(containing: $0)?.memberIDs ?? [$0] }
                .filter { seen.insert($0).inserted }
            return .free(Plan(boards: expanded))

        case .stitchTransport(let id), .editStitchLayout(let id):
            guard let stitch = context.stitches.first(where: { $0.id == id }) else { return .notApplicable([]) }
            return .free(Plan(boards: stitch.memberIDs))

        case .formStitch(let boards):
            let observed = boards.filter { context.mode(of: $0) == .observedTimeline }
            let previous = context.stitches.filter { stitch in boards.contains { stitch.memberIDs.contains($0) } }
            let plan = Plan(boards: boards, interrupted: context.busy(boards),
                            stopsPlayback: previous.filter(context.isLocked).map(\.id))
            if !previous.isEmpty {
                let taken = boards.filter { context.stitch(containing: $0) != nil }
                return confirm(.removal, stitches: previous, boards: taken, plan: plan)
            }
            if !observed.isEmpty {
                return confirm(.observedTimeline, stitches: [], boards: observed, plan: plan)
            }
            return .free(plan)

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
            return confirm(.removal, stitches: [stitch], boards: [board], plan: Plan(
                boards: [board], stopsPlayback: context.isLocked(stitch) ? [stitch.id] : []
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
            guard let stitch = context.stitch(containing: board), context.mode(of: board).isProtected else {
                return .free(Plan(boards: [board]))
            }
            return confirm(.memberMaintenance, stitches: [stitch], boards: [board], plan: Plan(boards: [board]))

        case .boardMetadata(let board):
            return .free(Plan(boards: [board]))
        }
    }

    private static func evaluateContent(_ content: Content, boards: [String], in context: Context) -> Evaluation {
        // Text sent to exactly one stitch is that stitch's own playback, so
        // resending it is never an interruption.
        if content == .text, let stitch = context.stitches.first(where: { Set($0.memberIDs) == Set(boards) }) {
            return .free(Plan(boards: stitch.memberIDs, interrupted: context.busy(stitch.memberIDs)))
        }
        let protected = boards.filter { context.mode(of: $0).isProtected }
        let others = boards.filter { !protected.contains($0) }
        let interrupted = context.busy(others)
        guard !protected.isEmpty else { return .free(Plan(boards: boards, interrupted: interrupted)) }

        let stitches = context.stitches.filter { stitch in protected.contains { stitch.memberIDs.contains($0) } }
        let members = protected.filter { context.stitch(containing: $0) != nil }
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
            stitches: stitches.map(\.id), protectedBoards: protected, otherBoards: others, options: options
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
                                plan: Plan) -> Evaluation {
        .conflict(
            Conflict(reason: reason, stitches: stitches.map(\.id), protectedBoards: boards, otherBoards: [],
                     options: [.proceed]),
            plans: [.proceed: plan]
        )
    }
}
