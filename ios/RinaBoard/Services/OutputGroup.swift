import Foundation
import RinaCore

/// Sends one activity's content to its boards as peers: every member has
/// its own queue and its own link, so a member that is slow, fails or goes
/// away neither delays the others nor decides what they get. No member is
/// the source of what another shows.
///
/// The members are the boards in scope when the activity started. Changing
/// the selection later does not move it.
@MainActor
final class OutputGroup {
    /// One board the activity was started on.
    struct Member {
        /// The board's `physicalBoardID`; empty for a board that has not
        /// said who it is.
        let id: String
        /// The link the board is reached by now: nil while it has none.
        let connection: @MainActor () -> BoardConnection?

        init(id: String, connection: @escaping @MainActor () -> BoardConnection?) {
            self.id = id
            self.connection = connection
        }

        /// A board known only by the link it is on.
        @MainActor init(_ connection: BoardConnection) {
            // A link that dropped has cleared its identity; the board is
            // still the one it last said it was.
            id = connection.boardIdentity ?? connection.lastKnownBoardIdentity ?? ""
            self.connection = { [weak connection] in connection }
        }
    }

    /// Why no board is playing the activity any more.
    enum End: Equatable, Sendable {
        /// Other output took every board. The group is finished.
        case taken
        /// The last board playing it lost its link. A stream goes on by
        /// itself on each member that comes back, unless its owner ends it
        /// from this callback.
        case linkLost
    }

    let activityID = UUID()
    let source: BoardOutputSource

    private enum Payload {
        case frame(PackedFrame, Playback, reason: String)
        case command(RinaCommand)
    }

    /// One `send`, shared by the members it was queued for. The sender is
    /// answered by the first member that takes it, or once every member has
    /// failed, so the pace is set by the fastest board.
    private final class Delivery {
        private var continuation: CheckedContinuation<Void, Error>?
        private var waiting: Int
        private var failure: Error?

        init(members: Int, continuation: CheckedContinuation<Void, Error>?) {
            waiting = members
            self.continuation = continuation
        }

        func succeeded() {
            continuation?.resume()
            continuation = nil
        }

        func failed(_ error: Error) {
            // A board's own refusal says more than "superseded" or "gone".
            if failure == nil || Self.isRoutine(failure!) && !Self.isRoutine(error) { failure = error }
            waiting -= 1
            guard waiting == 0, let failure else { return }
            continuation?.resume(throwing: failure)
            continuation = nil
        }

        static func isRoutine(_ error: Error) -> Bool {
            if error is CancellationError { return true }
            if case RatePumpError.dropped = error { return true }
            return false
        }
    }

    private struct Item {
        let payload: Payload
        let delivery: Delivery
    }

    /// One member's queue while it holds the activity's lease.
    @MainActor private final class Channel {
        let memberID: String
        /// Weak: a session can be removed from the store while its board is
        /// still a member.
        weak var connection: BoardConnection?
        let token: UUID
        var items: [Item] = []
        var worker: Task<Void, Never>?
        var wake: CheckedContinuation<Void, Never>?
        var isOpen = true
        /// Set once the owner detached: what is queued is still sent, then
        /// the channel closes.
        var closesWhenIdle = false

        init(memberID: String, connection: BoardConnection, token: UUID) {
            self.memberID = memberID
            self.connection = connection
            self.token = token
        }

        var isCurrent: Bool { isOpen && connection?.output.isCurrent(token) == true }
    }

    private let onEnded: (End) -> Void
    /// The boards it was started on.
    private let started: [Member]
    /// The boards that may still play the activity: a member another output
    /// took is removed and never comes back by itself.
    private var members: [Member]
    private var channels: [Channel] = []
    /// What a member that comes back is shown first. One-shot output (a
    /// face sent by hand) is not replayed, so it keeps none.
    private var lastFrame: Payload?
    private var isFinished = false
    /// `onEnded` is running: the owner's `end()` from it is a reaction to a
    /// link that dropped, not a decision to stop.
    private var isReportingEnd = false
    private var watchEpoch = 0

    /// A stream on several boards keeps a place for a member whose link
    /// dropped and gives it the stream again when it returns. One board's
    /// output ends with its link, and a face sent by hand is not replayed.
    private let rejoins: Bool

    init(source: BoardOutputSource, initiator: OutputArbitration.Initiator, continuing: Bool,
         members: [Member], onEnded: @escaping (End) -> Void) {
        self.source = source
        self.onEnded = onEnded
        started = members
        self.members = members
        rejoins = source != .manual && members.count > 1
        for member in members {
            guard let connection = member.connection(), connection.connectionState == .connected else { continue }
            open(member, on: connection, by: initiator, continuing: continuing)
        }
        if channels.isEmpty {
            isFinished = true
        } else if rejoins {
            watch()
        }
    }

    /// At least one board is playing the activity, and its owner has not
    /// ended or detached it.
    var isCurrent: Bool { !isFinished && channels.contains(where: \.isCurrent) }

    /// Every board it was started on that is connected is playing it: none
    /// was taken by other output, or came back from a dropped link without
    /// being given it again.
    var isWhole: Bool {
        isCurrent && started.allSatisfy { member in
            guard let connection = member.connection(), connection.connectionState == .connected else { return true }
            return contains(connection)
        }
    }

    /// The ids of the boards the activity plays on, which is where a restart
    /// of it goes: not to whatever the scope has become. A member whose link
    /// dropped and waits to rejoin is still one. Nil once the activity is
    /// over.
    var playingMemberIDs: Set<String>? {
        guard !isFinished else { return nil }
        return Set(members.map(\.id))
    }

    /// The boards the activity was started on, whether they play it now or
    /// not: what an owner that keeps going without boards belongs to.
    var startedMemberIDs: Set<String> { Set(started.map(\.id)) }

    /// The activity was started on a board that is among the boards `connection`
    /// stands for in the scope, whether that board plays it now or not.
    func startedInScope(of connection: BoardConnection) -> Bool {
        let scope = Set(connection.arbiter.members(around: connection, limited: false).map(\.id))
        return !startedMemberIDs.isDisjoint(with: scope)
    }

    /// Whether `connection` is one of the boards playing the activity.
    func contains(_ connection: BoardConnection) -> Bool {
        isCurrent && channels.contains { $0.isCurrent && $0.connection === connection }
    }

    /// Whether a board other than `connection` is playing the activity.
    func playsBeyond(_ connection: BoardConnection) -> Bool {
        isCurrent && channels.contains { $0.isCurrent && $0.connection !== connection }
    }

    // MARK: Sending

    /// Shows `frame` on every member. Returns once one member has it; throws
    /// when none could take it: the one error of a single board, a board's
    /// own refusal in preference to a superseded or cancelled send.
    func send(_ frame: PackedFrame, playback: Playback, reason: String) async throws {
        let payload = Payload.frame(frame, playback, reason: reason)
        if rejoins { lastFrame = payload }
        try await deliver(payload)
    }

    /// Runs a content command on every member, under each one's lease.
    func command(_ command: RinaCommand) async throws {
        assert(command.syncClass == .content, "only content is sent under an output grant")
        try await deliver(.command(command))
    }

    private func deliver(_ payload: Payload) async throws {
        let open = isFinished ? [] : channels.filter(\.isCurrent)
        guard !open.isEmpty else { throw CancellationError() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let delivery = Delivery(members: open.count, continuation: continuation)
            for channel in open { enqueue(Item(payload: payload, delivery: delivery), to: channel) }
        }
    }

    // MARK: Ending

    /// The owner is done: gives the boards up at once, dropping what was
    /// still queued for them. `onEnded` is not called.
    func end() {
        isFinished = true
        watchEpoch += 1
        let held = channels.compactMap { channel in channel.connection.map { ($0, channel.token) } }
        // Ended by its owner, not while answering the end report: boards
        // that dropped from it have nothing to come back to.
        if !isReportingEnd { forgetInterruptions(via: held.first?.0) }
        for channel in channels { shut(channel) }
        channels.removeAll()
        for (connection, token) in held { connection.arbiter.release(token, on: connection) }
    }

    /// The owner sends nothing more but leaves each board holding what it
    /// shows, lease included. What is already queued still reaches a board
    /// that had no time for it yet. `onEnded` is not called.
    func detach() {
        // Stopped or paused by its owner: the same as `end()` for the boards
        // that dropped from it, unless this answers the end report.
        if !isReportingEnd { forgetInterruptions(via: channels.lazy.compactMap(\.connection).first) }
        isFinished = true
        watchEpoch += 1
        for channel in channels {
            channel.closesWhenIdle = true
            channel.wake?.resume()
            channel.wake = nil
        }
    }

    private func forgetInterruptions(via connection: BoardConnection?) {
        let arbiter = connection?.arbiter ?? started.lazy.compactMap { $0.connection() }.first?.arbiter
        arbiter?.forgetInterruptions(of: activityID)
    }

    // MARK: Members

    private func open(_ member: Member, on connection: BoardConnection,
                      by initiator: OutputArbitration.Initiator, continuing: Bool) {
        var channel: Channel?
        let grant = connection.arbiter.request(source, on: connection, by: initiator, continuing: continuing,
                                               activity: activityID) { [weak self] connection in
            guard let self, let channel else { return }
            self.left(channel, on: connection)
        }
        let opened = Channel(memberID: member.id, connection: connection, token: grant.token)
        channel = opened
        channels.append(opened)
        opened.worker = Task { [weak self] in await self?.run(opened) }
    }

    /// The board's lease ended under this channel.
    private func left(_ channel: Channel, on connection: BoardConnection) {
        guard channel.isOpen else { return }
        shut(channel)
        channels.removeAll { $0 === channel }
        let lostLink = connection.connectionState != .connected
        if !(lostLink && rejoins) {
            members.removeAll { $0.id == channel.memberID && $0.connection() === connection }
        }
        guard !isFinished, !channels.contains(where: \.isCurrent) else { return }
        if !(rejoins && lostLink) { isFinished = true }
        // Other output took the last board: boards that dropped from the
        // activity have nothing to come back to. A lost link keeps them.
        if !lostLink { forgetInterruptions(via: connection) }
        isReportingEnd = true
        defer { isReportingEnd = false }
        onEnded(lostLink ? .linkLost : .taken)
    }

    private func shut(_ channel: Channel) {
        channel.isOpen = false
        channel.worker?.cancel()
        channel.wake?.resume()
        channel.wake = nil
        let dropped = channel.items
        channel.items.removeAll()
        for item in dropped { item.delivery.failed(CancellationError()) }
    }

    /// Re-arms on every member's link state, so a member that returns is
    /// given the stream again without any other board being touched.
    private func watch() {
        watchEpoch += 1
        let epoch = watchEpoch
        withObservationTracking {
            rejoinReturned()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, epoch == self.watchEpoch, !self.isFinished else { return }
                self.watch()
            }
        }
    }

    private func rejoinReturned() {
        var taken: [String] = []
        for member in members {
            let connection = member.connection()
            // Read for the observation even when nothing is done with them.
            let connected = connection?.connectionState == .connected
            _ = connection?.connectionGeneration
            _ = connection?.status
            _ = connection?.preview
            guard let connection, connected,
                  !channels.contains(where: { $0.isOpen && $0.memberID == member.id }) else { continue }
            // A board that came back into other output stays there.
            guard connection.output.source == nil else {
                taken.append(member.id)
                continue
            }
            // What it shows now decides: another device may have started a
            // scroll or a stream on it while its link was down.
            switch returnedBoardState(connection) {
            case .waiting: continue
            case .elsewhere:
                taken.append(member.id)
                continue
            case .free: break
            }
            open(member, on: connection, by: .automatic, continuing: false)
            if let lastFrame, let channel = channels.last {
                enqueue(Item(payload: lastFrame, delivery: Delivery(members: 1, continuation: nil)), to: channel)
            }
        }
        members.removeAll { taken.contains($0.id) }
    }

    private enum ReturnedBoard {
        /// It has not said what it is doing yet.
        case waiting
        /// It shows something this activity did not put there.
        case elsewhere
        /// It is idle, or still in this activity's own stream.
        case free
    }

    private func returnedBoardState(_ connection: BoardConnection) -> ReturnedBoard {
        guard let status = connection.status,
              let mode = BoardResumeMode.resolve(status: status, preview: connection.preview) else { return .waiting }
        if mode == .control { return .free }
        let own: BoardResumeMode? = switch source {
        case .lipSync: .lipSync
        case .performance: .performance
        case .video: .video
        default: nil
        }
        return mode == own ? .free : .elsewhere
    }

    // MARK: Per-member queue

    private func enqueue(_ item: Item, to channel: Channel) {
        if case .frame = item.payload {
            // The latest frame wins: it replaces every frame still queued
            // behind the last command, whose order it must keep.
            let firstFrame = (channel.items.lastIndex { if case .command = $0.payload { true } else { false } } ?? -1) + 1
            let superseded = channel.items[firstFrame...]
            channel.items.removeSubrange(firstFrame...)
            for old in superseded { old.delivery.failed(RatePumpError.dropped) }
        }
        channel.items.append(item)
        if let wake = channel.wake {
            channel.wake = nil
            wake.resume()
        }
    }

    private func run(_ channel: Channel) async {
        while channel.isOpen, !Task.isCancelled {
            if channel.items.isEmpty {
                if channel.closesWhenIdle {
                    channel.isOpen = false
                    channels.removeAll { $0 === channel }
                    return
                }
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    guard channel.isOpen, channel.items.isEmpty else { return continuation.resume() }
                    channel.wake = continuation
                }
                continue
            }
            let item = channel.items.removeFirst()
            guard let connection = channel.connection else {
                item.delivery.failed(CancellationError())
                continue
            }
            do {
                switch item.payload {
                case .frame(let frame, let playback, let reason):
                    _ = try await connection.setFrame(frame, playback: playback, reason: reason,
                                                      outputSession: channel.token)
                case .command(let command):
                    _ = try await connection.withOutput(channel.token) { try await connection.command(command) }
                }
                connection.arbiter.recordSend(nil, on: connection)
                item.delivery.succeeded()
            } catch {
                if !Delivery.isRoutine(error), channel.isCurrent {
                    connection.arbiter.recordSend(RinaErrorText.message(for: error), on: connection)
                }
                item.delivery.failed(error)
            }
        }
    }
}
