import Foundation

public enum BoardOutputSource: String, Sendable {
    case manual, automatic, text, lipSync, performance, video, debug
    /// A board acting as a member of a `BoardGroupCoordinator` playback
    /// (BOARD_GROUP_SPEC §3): held for the group upload + `group_start`
    /// sequence, and released the moment any single-board action claims a
    /// different source on that same board.
    case group

    public var title: String {
        switch self {
        case .manual: return NSLocalizedString("手动表情", comment: "output source")
        case .automatic: return NSLocalizedString("自动表情", comment: "output source")
        case .text: return NSLocalizedString("滚动文字", comment: "output source")
        case .lipSync: return NSLocalizedString("口型同步", comment: "output source")
        case .performance: return NSLocalizedString("演出", comment: "output source")
        case .video: return NSLocalizedString("视频", comment: "output source")
        case .debug: return NSLocalizedString("调试输出", comment: "output source")
        case .group: return NSLocalizedString("多板组", comment: "output source")
        }
    }
}

/// A frame was sent with no output lease: its caller did not ask the
/// arbiter for the board first.
struct OutputNotGrantedError: Error {}

/// A lease is invalidated synchronously before old producers are stopped.
/// Wire operations also check it after waiting in the shared output queue.
/// Only `BoardOutputArbiter` takes or gives up a lease.
@Observable @MainActor
public final class BoardPlaybackCoordinator {
    public private(set) var source: BoardOutputSource?
    public private(set) var session: UUID?
    /// Called with a lease that has just ended, once the board's new state
    /// is in place. The arbiter tells the activity that held it, so a board
    /// leaving stops only its own part of that activity.
    @ObservationIgnored var onLeaseEnded: ((UUID) -> Void)?
    @ObservationIgnored private var operations: [UUID: [UUID: () -> Void]] = [:]

    public init() {}

    @discardableResult
    public func begin(_ source: BoardOutputSource) -> UUID {
        let previous = session
        let next = UUID()
        session = next
        self.source = source
        cancelSupersededOperations(keeping: next)
        if let previous { onLeaseEnded?(previous) }
        return next
    }

    public func claim(_ source: BoardOutputSource) -> UUID {
        if self.source == source, let session { return session }
        return begin(source)
    }

    public func isCurrent(_ token: UUID) -> Bool { session == token }

    public func check(_ token: UUID) throws {
        try Task.checkCancellation()
        guard isCurrent(token) else { throw CancellationError() }
    }

    /// Registers work that is actively using an output lease. Changing or
    /// invalidating the lease cancels the work immediately, so a request that
    /// is waiting for a board reply cannot hold the shared output queue until
    /// its timeout expires.
    func registerOperation(for token: UUID, cancel: @escaping () -> Void) -> UUID? {
        guard isCurrent(token) else {
            cancel()
            return nil
        }
        let id = UUID()
        operations[token, default: [:]][id] = cancel
        return id
    }

    func unregisterOperation(_ id: UUID, for token: UUID) {
        operations[token]?.removeValue(forKey: id)
        if operations[token]?.isEmpty == true {
            operations.removeValue(forKey: token)
        }
    }

    public func invalidate() {
        let previous = session
        session = nil
        source = nil
        cancelSupersededOperations(keeping: nil)
        if let previous { onLeaseEnded?(previous) }
    }

    /// Like `invalidate()`, but only if `token` is still the current lease --
    /// a no-op otherwise. Lets a caller that captured a token before an
    /// `await` (e.g. a best-effort stop send) release *that* lease without
    /// clobbering a newer one a concurrent claim may have installed in the
    /// meantime.
    public func invalidate(ifCurrent token: UUID) {
        guard isCurrent(token) else { return }
        invalidate()
    }

    private func cancelSupersededOperations(keeping token: UUID?) {
        let superseded = operations.filter { $0.key != token }
        for oldToken in superseded.keys {
            operations.removeValue(forKey: oldToken)
        }
        for cancellation in superseded.values.flatMap(\.values) {
            cancellation()
        }
    }
}

enum BoardOutputContext {
    @TaskLocal static var session: UUID?
    /// The boards in scope an explicit action was narrowed to when the
    /// person chose not to switch the others' mode. Nil is the whole scope.
    @TaskLocal static var memberLimit: Set<String>?
}
