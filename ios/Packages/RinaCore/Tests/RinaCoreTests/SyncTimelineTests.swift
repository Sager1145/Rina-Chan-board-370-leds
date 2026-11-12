import XCTest
@testable import RinaCore

final class SyncTimelineTests: XCTestCase {
    private let second: Int64 = 1_000_000

    func testIndexIsElapsedIntervalsModuloCount() {
        let timeline = SyncTimeline(startUs: 10 * second, intervalMs: 12_000, count: 5)
        XCTAssertEqual(timeline.index(atUs: 10 * second), 0)
        XCTAssertEqual(timeline.index(atUs: 22 * second - 1), 0)
        XCTAssertEqual(timeline.index(atUs: 22 * second), 1)
        XCTAssertEqual(timeline.index(atUs: 10 * second + 4 * 12 * second), 4)
        XCTAssertEqual(timeline.index(atUs: 10 * second + 5 * 12 * second), 0)
        XCTAssertEqual(timeline.index(atUs: 10 * second + 1_003 * 12 * second), 3)
        // Before the start it holds the first entry.
        XCTAssertEqual(timeline.index(atUs: 0), 0)
    }

    func testStartIndexWrapsIntoThePlaylist() {
        XCTAssertEqual(SyncTimeline(startUs: 0, intervalMs: 1_000, count: 4, startIndex: 6).index(atUs: 0), 2)
        XCTAssertEqual(SyncTimeline(startUs: 0, intervalMs: 1_000, count: 4, startIndex: -1).index(atUs: 0), 3)
        XCTAssertEqual(SyncTimeline(startUs: 0, intervalMs: 1_000, count: 0).index(atUs: 5 * second), 0)
    }

    func testNextChangeIsTheNextIntervalBoundary() {
        let timeline = SyncTimeline(startUs: 10 * second, intervalMs: 3_000, count: 4)
        XCTAssertEqual(timeline.nextChangeUs(afterUs: 0), 13 * second)
        XCTAssertEqual(timeline.nextChangeUs(afterUs: 10 * second), 13 * second)
        XCTAssertEqual(timeline.nextChangeUs(afterUs: 13 * second - 1), 13 * second)
        XCTAssertEqual(timeline.nextChangeUs(afterUs: 13 * second), 16 * second)
        // The index really changes there and not before.
        let boundary = timeline.nextChangeUs(afterUs: 14 * second)
        XCTAssertEqual(timeline.index(atUs: boundary - 1), 1)
        XCTAssertEqual(timeline.index(atUs: boundary), 2)
    }

    func testSteppingMovesFromWhatIsShowingAndHoldsOneFullInterval() {
        let timeline = SyncTimeline(startUs: 0, intervalMs: 3_000, count: 4)
        let now = 7 * second // index 2, one second into it
        let next = timeline.stepped(by: 1, atUs: now)
        XCTAssertEqual(next.index(atUs: now), 3)
        XCTAssertEqual(next.nextChangeUs(afterUs: now), now + 3 * second)
        XCTAssertEqual(next.index(atUs: now + 3 * second), 0)

        XCTAssertEqual(timeline.stepped(by: -1, atUs: now).index(atUs: now), 1)
        XCTAssertEqual(timeline.stepped(by: -1, atUs: second).index(atUs: second), 3)
    }

    func testRetimingKeepsWhatIsShowingAndStartsAFullNewInterval() {
        let timeline = SyncTimeline(startUs: 0, intervalMs: 3_000, count: 4)
        let now = 7 * second
        let slower = timeline.retimed(intervalMs: 12_000, atUs: now)
        XCTAssertEqual(slower.index(atUs: now), 2)
        XCTAssertEqual(slower.nextChangeUs(afterUs: now), now + 12 * second)
        XCTAssertEqual(slower.index(atUs: now + 12 * second), 3)
    }

    func testDeliverySendsTheDueEntryOnlyToMembersThatDoNotShowIt() {
        let timeline = SyncTimeline(startUs: 0, intervalMs: 3_000, count: 4)
        // Nobody has anything yet.
        XCTAssertEqual(timeline.delivery(atUs: 0, online: ["A", "B", "C"], lastDelivered: [:]),
                       .init(index: 0, boards: ["A", "B", "C"]))
        // Mid-interval, everyone is up to date.
        XCTAssertEqual(timeline.delivery(atUs: second, online: ["A", "B", "C"], lastDelivered: ["A": 0, "B": 0, "C": 0]),
                       .init(index: 0, boards: []))
        // At the boundary everyone moves together.
        XCTAssertEqual(timeline.delivery(atUs: 3 * second, online: ["A", "B", "C"], lastDelivered: ["A": 0, "B": 0, "C": 0]),
                       .init(index: 1, boards: ["A", "B", "C"]))
    }

    func testDroppedMemberIsSkippedAndAReturningOneGetsTheCurrentEntryAtOnce() {
        let timeline = SyncTimeline(startUs: 0, intervalMs: 3_000, count: 4)
        // B is offline across a boundary: A and C still move, B is not sent.
        XCTAssertEqual(timeline.delivery(atUs: 3 * second, online: ["A", "C"], lastDelivered: ["A": 0, "C": 0]),
                       .init(index: 1, boards: ["A", "C"]))
        // B returns mid-interval (forgotten on drop): only B is sent, and it
        // is the entry the others already show.
        XCTAssertEqual(timeline.delivery(atUs: 4 * second, online: ["A", "B", "C"], lastDelivered: ["A": 1, "C": 1]),
                       .init(index: 1, boards: ["B"]))
        // A member whose send failed is retried without disturbing the rest.
        XCTAssertEqual(timeline.delivery(atUs: 5 * second, online: ["A", "B", "C"], lastDelivered: ["A": 1, "B": 0, "C": 1]),
                       .init(index: 1, boards: ["B"]))
    }
}
