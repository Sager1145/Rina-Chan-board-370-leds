import Foundation

/// The device-clock timeline of a synced face cycle: every member shows
/// entry `index(atUs:)` of the same playlist snapshot. It belongs to the
/// activity, not to any board, so a member dropping or returning never moves
/// it.
public struct SyncTimeline: Equatable, Sendable {
    /// `startFrame` is the playlist index shown from `phoneUs`; always loops.
    public private(set) var anchor: GroupSchedule.Anchor
    /// Entries in the playlist snapshot.
    public let count: Int

    public init(startUs: Int64, intervalMs: Int, count: Int, startIndex: Int = 0) {
        self.count = count
        anchor = GroupSchedule.Anchor(phoneUs: startUs, startFrame: 0, intervalMs: intervalMs, loop: true)
        anchor.startFrame = anchor.frame(advancedBy: Int64(startIndex), frameCount: count)
    }

    /// The playlist index due at device time `nowUs`.
    public func index(atUs nowUs: Int64) -> Int {
        GroupSchedule.frame(of: anchor, atPhoneUs: nowUs, frameCount: count)
    }

    /// The device time at which the index next changes after `nowUs`.
    public func nextChangeUs(afterUs nowUs: Int64) -> Int64 {
        let elapsed = max(nowUs - anchor.phoneUs, 0)
        return anchor.phoneUs + (elapsed / anchor.intervalUs + 1) * anchor.intervalUs
    }

    /// Previous/next: moves `delta` entries from what is showing at `nowUs`
    /// and holds the result for one full interval.
    public func stepped(by delta: Int, atUs nowUs: Int64) -> SyncTimeline {
        SyncTimeline(startUs: nowUs, intervalMs: anchor.intervalMs, count: count, startIndex: index(atUs: nowUs) + delta)
    }

    /// A new interval: keeps what is showing at `nowUs` and holds it for one
    /// full new interval.
    public func retimed(intervalMs: Int, atUs nowUs: Int64) -> SyncTimeline {
        SyncTimeline(startUs: nowUs, intervalMs: intervalMs, count: count, startIndex: index(atUs: nowUs))
    }

    /// Which boards must be sent a frame at `nowUs`, and which playlist
    /// entry.
    public struct Delivery: Equatable, Sendable {
        public var index: Int
        public var boards: [String]

        public init(index: Int, boards: [String]) {
            self.index = index
            self.boards = boards
        }
    }

    /// The per-board send plan at `nowUs`: every online member whose last
    /// delivered index is not the one due. A member that just returned has
    /// no entry in `lastDelivered` (the caller forgets it on drop), so it is
    /// sent the current entry at once instead of waiting for the next change.
    public func delivery(atUs nowUs: Int64, online: [String], lastDelivered: [String: Int]) -> Delivery {
        let due = index(atUs: nowUs)
        return Delivery(index: due, boards: online.filter { lastDelivered[$0] != due })
    }
}
