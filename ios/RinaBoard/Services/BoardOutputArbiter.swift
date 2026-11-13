import Foundation
import RinaCore

/// One output running on a set of boards: a face, a scroll, a video. Its
/// members are the boards it was granted, whatever is selected later.
struct OutputActivity: Identifiable, Equatable, Sendable {
    let id: UUID
    let source: BoardOutputSource
    /// Who started it. A board that joins later does not change this.
    let initiator: OutputArbitration.Initiator
}

/// What a granted request may send with: `token` is the board's output
/// lease, checked by `BoardConnection` on every send.
struct OutputGrant: Equatable, Sendable {
    let activityID: UUID
    let token: UUID
}

/// The one place a board's output lease is taken or given up, so that what
/// each board is doing, and for which activity, is on record.
///
/// The policy is still "the latest request wins": every request is granted
/// and takes the board from whatever held it. Only that board leaves the
/// activity it was in; the activity goes on with its other boards.
@Observable
@MainActor
final class BoardOutputArbiter {
    private struct Holding {
        weak var connection: BoardConnection?
        let grant: OutputGrant
        /// Called when this board's lease ends, one per request that asked.
        var onLeave: [(BoardConnection) -> Void]
    }

    @ObservationIgnored private var holdings: [ObjectIdentifier: Holding] = [:]
    @ObservationIgnored private var running: [UUID: OutputActivity] = [:]

    /// What this app was playing on a board when its link dropped.
    struct Interruption: Equatable, Sendable {
        let source: BoardOutputSource
        let activityID: UUID
        /// The scope ids of the boards the activity was playing on, which is
        /// where it restarts. Empty when none of them is in the scope.
        let members: Set<String>
    }

    @ObservationIgnored private var interrupted: [ObjectIdentifier: Interruption] = [:]
    @ObservationIgnored var onBoardReported: ((BoardConnection) -> Void)?

    /// The boards in scope right now. Set by the app; without it every
    /// output goes to the one board it was asked of.
    @ObservationIgnored var scope: (() -> [OutputGroup.Member])?
    /// The board the pages are bound to. What a page asks of it goes to the
    /// scope, also when it is not one of the scope's boards.
    @ObservationIgnored var pageConnection: (() -> BoardConnection?)?

    /// The last content send a board refused, by board. Cleared by that
    /// board's next success.
    private(set) var sendErrors: [ObjectIdentifier: String] = [:]

    /// - Parameters:
    ///   - continuing: Keep the lease the board already holds for `source`
    ///     (the next frame of a stream, a transport button, a member
    ///     rejoining) instead of restarting it, which would end the activity
    ///     that holds it on this board.
    ///   - activity: The activity this board becomes a member of. An id not
    ///     seen before starts that activity. Nil stays in the activity whose
    ///     lease is continued, or starts a new one.
    ///   - onLeave: Called once, with the board, when the lease granted here
    ///     ends: another request took the board, it was released, or its
    ///     link dropped. The board's new state is already in place.
    @discardableResult
    func request(_ source: BoardOutputSource, on connection: BoardConnection,
                 by initiator: OutputArbitration.Initiator,
                 continuing: Bool = false, activity: UUID? = nil,
                 onLeave: ((BoardConnection) -> Void)? = nil) -> OutputGrant {
        let token = continuing ? connection.output.claim(source) : connection.output.begin(source)
        let key = ObjectIdentifier(connection)
        // What a person asks of the board now replaces what was on it when
        // its link dropped.
        if initiator != .automatic { interrupted[key] = nil }
        // A board its group gave the stream back is no longer interrupted.
        if let activity, interrupted[key]?.activityID == activity { interrupted[key] = nil }
        // A continued lease keeps the callbacks of the requests it already
        // served: they all send under it.
        var callbacks = holdings[key].flatMap { $0.connection === connection && $0.grant.token == token ? $0.onLeave : nil } ?? []
        if let onLeave { callbacks.append(onLeave) }
        if let held = grant(on: connection), held.token == token, activity == nil || activity == held.activityID {
            holdings[key]?.onLeave = callbacks
            return held
        }
        let id = activity ?? UUID()
        if let known = running[id] {
            assert(known.source == source, "an activity has one kind of output")
        } else {
            running[id] = OutputActivity(id: id, source: source, initiator: initiator)
        }
        let grant = OutputGrant(activityID: id, token: token)
        holdings[key] = Holding(connection: connection, grant: grant, onLeave: callbacks)
        // What the board refused under its last lease says nothing about this one.
        if callbacks.count == (onLeave == nil ? 0 : 1) { recordSend(nil, on: connection) }
        prune()
        return grant
    }

    /// Gives up the lease `token`, unless the board has moved on to another.
    func release(_ token: UUID, on connection: BoardConnection) {
        guard connection.output.isCurrent(token) else { return }
        release(on: connection)
    }

    /// Ends whatever output the board holds: the user stopped it, or its
    /// link is being replaced.
    func release(on connection: BoardConnection) {
        connection.output.invalidate()
        prune()
    }

    /// The board's link dropped. What this app was playing on it is kept
    /// on record, so that only that is restored when the board returns.
    func linkDropped(on connection: BoardConnection) {
        let key = ObjectIdentifier(connection)
        if let activity = activity(on: connection) {
            let inScope = scope?() ?? []
            var ids = Set(members(of: activity.id).compactMap { member in
                inScope.first { $0.connection() === member }?.id
            })
            if ids.isEmpty, let own = inScope.first(where: { $0.connection() === connection }) { ids = [own.id] }
            interrupted[key] = Interruption(source: activity.source, activityID: activity.id, members: ids)
        } else {
            interrupted[key] = nil
        }
        release(on: connection)
    }

    /// What this app was playing on the board when its link last dropped,
    /// handed out once. Nil for a board the app was not playing on: a
    /// reconnect never takes a board into a mode it was not in for us.
    func takeInterrupted(on connection: BoardConnection) -> Interruption? {
        interrupted.removeValue(forKey: ObjectIdentifier(connection))
    }

    /// The owner ended the activity itself: the boards that dropped from it
    /// have nothing to come back to.
    func forgetInterruptions(of activityID: UUID) {
        interrupted = interrupted.filter { $0.value.activityID != activityID }
    }

    /// The board reported its state. Told to whoever follows boards on
    /// their own, whatever page is showing and whatever is in scope.
    func boardReported(_ connection: BoardConnection) {
        onBoardReported?(connection)
        releaseIfPressedOnTheBoard(connection)
    }

    /// What a board last said about its picture, to tell a new report from
    /// the one before it.
    private struct PictureReport: Equatable {
        let generation: UUID
        let reason: String?
        let mode: String?
        let faceIndex: Int?
    }

    @ObservationIgnored private var lastPictureReports: [ObjectIdentifier: PictureReport] = [:]

    /// A press on the board's own picture buttons (B1, B2, B3) changes what
    /// that board shows and nothing else (R8, table 3.4 row 33): it leaves
    /// the synced activity it was in, the others go on. The board is not
    /// given the next frame, and a returning board is not pulled back.
    private func releaseIfPressedOnTheBoard(_ connection: BoardConnection) {
        guard let renderer = connection.status?.renderer else { return }
        let key = ObjectIdentifier(connection)
        let now = PictureReport(generation: connection.connectionGeneration, reason: renderer.lastReason,
                                mode: renderer.mode, faceIndex: renderer.autoFaceIndex)
        let before = lastPictureReports.updateValue(now, forKey: key)
        guard let before, before.generation == now.generation, before != now,
              let reason = renderer.lastReason,
              ["gpio_B1_", "gpio_B2_", "gpio_B3_"].contains(where: reason.hasPrefix),
              let held = grant(on: connection), running[held.activityID]?.source != .group else { return }
        release(on: connection)
    }

    /// The board's lease `token` is over. Tells the requests that sent under
    /// it; the activity keeps its other boards. Called by the board itself.
    func leaseEnded(_ token: UUID, on connection: BoardConnection) {
        let key = ObjectIdentifier(connection)
        guard let holding = holdings[key], holding.connection === connection, holding.grant.token == token else { return }
        holdings[key] = nil
        prune()
        for callback in holding.onLeave { callback(connection) }
    }

    var activities: [OutputActivity] { Array(running.values) }

    /// The activity the board is a member of, if the app granted its output.
    func activity(on connection: BoardConnection) -> OutputActivity? {
        grant(on: connection).flatMap { running[$0.activityID] }
    }

    func members(of activityID: UUID) -> [BoardConnection] {
        holdings.values.compactMap { holding in
            guard let connection = holding.connection, holding.grant.activityID == activityID,
                  connection.output.isCurrent(holding.grant.token) else { return nil }
            return connection
        }
    }

    // MARK: Peer output

    /// The boards an output asked of `connection` goes to: every board in
    /// scope when `connection` is one of them or the board the pages are
    /// bound to, and that board alone otherwise (a board the watch picked).
    /// None of them is special: each gets the output over its own link.
    ///
    /// - Parameter limited: Whether an action narrowed to some of the boards
    ///   (`BoardOutputContext.memberLimit`) gets only those. What the pages
    ///   show reads the whole scope.
    func members(around connection: BoardConnection, limited: Bool = true) -> [OutputGroup.Member] {
        let inScope = scope?() ?? []
        let belongs = inScope.contains { $0.connection() === connection }
            || (!inScope.isEmpty && pageConnection?() === connection)
        guard belongs else {
            return [OutputGroup.Member(connection)]
        }
        guard limited, let limit = BoardOutputContext.memberLimit else { return inScope }
        return inScope.filter { limit.contains($0.id) }
    }

    /// At least one board an output asked of `connection` would go to has a
    /// link. The output controls work while one is up, not only while the
    /// board the pages are bound to is.
    func anyConnected(around connection: BoardConnection) -> Bool {
        members(around: connection, limited: false).contains { $0.connection()?.connectionState == .connected }
    }

    /// Whether the output asked of `connection` goes to that board and no
    /// other. An id into a board's own library means nothing to any other.
    func goesToThisBoardAlone(_ connection: BoardConnection) -> Bool {
        let targets = members(around: connection)
        return targets.count == 1 && targets[0].connection() === connection
    }

    /// The other connected boards a setting asked of `connection` also goes
    /// to. A setting needs no grant.
    func peers(of connection: BoardConnection) -> [BoardConnection] {
        members(around: connection).compactMap { $0.connection() }
            .filter { $0 !== connection && $0.connectionState == .connected }
    }

    /// Starts an activity on every board `members(around:)` names and
    /// returns what its content is sent through.
    ///
    /// - Parameter onEnded: Called when no board is playing the activity any
    ///   more, unless its owner ended it. See `OutputGroup.End`.
    func begin(_ source: BoardOutputSource, by initiator: OutputArbitration.Initiator,
               around connection: BoardConnection, continuing: Bool = false,
               onEnded: @escaping (OutputGroup.End) -> Void = { _ in }) -> OutputGroup {
        OutputGroup(source: source, initiator: initiator, continuing: continuing,
                    members: members(around: connection), onEnded: onEnded)
    }

    func sendError(on connection: BoardConnection) -> String? {
        sendErrors[ObjectIdentifier(connection)]
    }

    func recordSend(_ error: String?, on connection: BoardConnection) {
        let key = ObjectIdentifier(connection)
        if sendErrors[key] != error { sendErrors[key] = error }
    }

    /// A grant counts only while its lease is the board's current one.
    private func grant(on connection: BoardConnection) -> OutputGrant? {
        guard let holding = holdings[ObjectIdentifier(connection)], holding.connection === connection,
              connection.output.isCurrent(holding.grant.token) else { return nil }
        return holding.grant
    }

    /// Forgets ended leases, and activities left without a member.
    private func prune() {
        holdings = holdings.filter { _, holding in
            holding.connection?.output.isCurrent(holding.grant.token) == true
        }
        let live = Set(holdings.values.map(\.grant.activityID))
        running = running.filter { live.contains($0.key) }
    }
}
