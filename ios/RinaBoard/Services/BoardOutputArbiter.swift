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
/// and takes the board from whatever held it.
@MainActor
final class BoardOutputArbiter {
    private struct Holding {
        weak var connection: BoardConnection?
        let grant: OutputGrant
    }

    private var holdings: [ObjectIdentifier: Holding] = [:]
    private var running: [UUID: OutputActivity] = [:]

    /// - Parameters:
    ///   - continuing: Keep the lease the board already holds for `source`
    ///     (the next frame of a stream, a transport button, a member
    ///     rejoining) instead of restarting it, which would stop the producer
    ///     that holds it.
    ///   - activity: The activity this board becomes a member of. An id not
    ///     seen before starts that activity. Nil stays in the activity whose
    ///     lease is continued, or starts a new one.
    @discardableResult
    func request(_ source: BoardOutputSource, on connection: BoardConnection,
                 by initiator: OutputArbitration.Initiator,
                 continuing: Bool = false, activity: UUID? = nil) -> OutputGrant {
        let token = continuing ? connection.output.claim(source) : connection.output.begin(source)
        if let held = grant(on: connection), held.token == token, activity == nil || activity == held.activityID {
            return held
        }
        let id = activity ?? UUID()
        if let known = running[id] {
            assert(known.source == source, "an activity has one kind of output")
        } else {
            running[id] = OutputActivity(id: id, source: source, initiator: initiator)
        }
        let grant = OutputGrant(activityID: id, token: token)
        holdings[ObjectIdentifier(connection)] = Holding(connection: connection, grant: grant)
        prune()
        return grant
    }

    /// Gives up the lease `token`, unless the board has moved on to another.
    func release(_ token: UUID, on connection: BoardConnection) {
        guard connection.output.isCurrent(token) else { return }
        release(on: connection)
    }

    /// Ends whatever output the board holds: its link dropped, the user
    /// stopped it, or the app moved to another board.
    func release(on connection: BoardConnection) {
        connection.output.invalidate()
        prune()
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

    /// A grant counts only while its lease is the board's current one. A
    /// producer's stop handler runs inside the lease change that ends it,
    /// before the record here catches up, and must not read the old grant.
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
