import XCTest
@testable import RinaBoard

@MainActor
final class BoardPlaybackCoordinatorTests: XCTestCase {
    func testBeginInvalidatesOldTokenBeforeReportingItEnded() throws {
        let coordinator = BoardPlaybackCoordinator()
        var events: [String] = []
        var ended: [UUID] = []
        coordinator.onLeaseEnded = { token in
            ended.append(token)
            events.append("stop:\(coordinator.source?.rawValue ?? "none")")
        }

        let oldToken = coordinator.begin(.manual)
        let newToken = coordinator.begin(.text)
        events.append("returned")

        XCTAssertEqual(events, ["stop:text", "returned"])
        XCTAssertEqual(ended, [oldToken])
        XCTAssertFalse(coordinator.isCurrent(oldToken))
        XCTAssertTrue(coordinator.isCurrent(newToken))
        XCTAssertThrowsError(try coordinator.check(oldToken)) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testClaimReusesCurrentSessionAndOnlyEndsItWhenSourceChanges() {
        let coordinator = BoardPlaybackCoordinator()
        var stopCount = 0
        coordinator.onLeaseEnded = { _ in stopCount += 1 }

        let first = coordinator.claim(.text)
        let reused = coordinator.claim(.text)
        let replacement = coordinator.claim(.debug)

        XCTAssertEqual(first, reused)
        XCTAssertNotEqual(first, replacement)
        XCTAssertEqual(stopCount, 1)
        XCTAssertEqual(coordinator.source, .debug)
    }

    func testInvalidateClearsSessionBeforeReportingItEnded() throws {
        let coordinator = BoardPlaybackCoordinator()
        var sourceObservedByHandler: BoardOutputSource? = .performance
        var ended: [UUID] = []
        coordinator.onLeaseEnded = { token in
            ended.append(token)
            sourceObservedByHandler = coordinator.source
        }
        let token = coordinator.begin(.performance)

        coordinator.invalidate()

        XCTAssertEqual(ended, [token])
        XCTAssertNil(sourceObservedByHandler)
        XCTAssertNil(coordinator.source)
        XCTAssertNil(coordinator.session)
        XCTAssertThrowsError(try coordinator.check(token)) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }
}
