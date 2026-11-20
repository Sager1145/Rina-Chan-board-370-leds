import XCTest
@testable import RinaCore

/// "Show numbers": the number each board shows, and the switch's on, off,
/// expiry and restart, one test per thing that can happen while it is on.
final class GroupNumberDisplayTests: XCTestCase {
    private let g = UUID()
    private let h = UUID()

    private func scene(_ order: [String], offline: Set<String> = [], locked: Bool = false) -> GroupNumberScene {
        GroupNumberScene(order: order, reachable: Set(order).subtracting(offline), isPlaybackLocked: locked)
    }

    private func numbers(_ director: GroupNumberDirector, of group: UUID? = nil) -> [String: Int] {
        director.shown.filter { group == nil || $0.value.group == group }.mapValues(\.number)
    }

    private func on(_ order: [String], offline: Set<String> = [], at now: Int64 = 0) -> GroupNumberDirector {
        var director = GroupNumberDirector()
        XCTAssertNil(director.turnOn(g, scene: scene(order, offline: offline), nowMs: now))
        return director
    }

    // MARK: The number of each board

    func testNumberIsThePositionCountedFromOne() {
        XCTAssertEqual(GroupNumberRules.numbers(order: ["A", "B", "C"], showing: ["A", "B", "C"]),
                       ["A": 1, "B": 2, "C": 3])
    }

    func testABoardThatCannotShowKeepsItsPosition() {
        XCTAssertEqual(GroupNumberRules.numbers(order: ["A", "B", "C"], showing: ["A", "C"]), ["A": 1, "C": 3])
        XCTAssertEqual(GroupNumberRules.numbers(order: ["A", "B"], showing: []), [:])
        XCTAssertEqual(GroupNumberRules.numbers(order: ["A"], showing: ["A", "Z"]), ["A": 1])
    }

    func testOnlyOneDigitIsShown() {
        let order = (1...11).map { "B\($0)" }
        let numbers = GroupNumberRules.numbers(order: order, showing: Set(order))
        XCTAssertEqual(numbers.count, 9)
        XCTAssertEqual(numbers.values.max(), 9)
    }

    func testTheDurationIsThreeSeconds() {
        XCTAssertEqual(GroupNumberRules.durationMs, 3000)
    }

    // MARK: On, off, expiry

    func testTurningOnShowsEveryConnectedBoardForThreeSeconds() {
        let director = on(["A", "B", "C"], offline: ["B"], at: 100)
        XCTAssertTrue(director.isOn(g))
        XCTAssertEqual(director.shown, [
            "A": .init(group: g, number: 1, untilMs: 3100),
            "C": .init(group: g, number: 3, untilMs: 3100),
        ])
        XCTAssertEqual(director.nextExpiryMs, 3100)
    }

    func testItTurnsItselfOffAfterThreeSeconds() {
        var director = on(["A", "B"])
        director.refresh(scenes: [g: scene(["A", "B"])], nowMs: 2999)
        XCTAssertTrue(director.isOn(g))
        director.refresh(scenes: [g: scene(["A", "B"])], nowMs: 3000)
        XCTAssertFalse(director.isOn(g))
        XCTAssertTrue(director.shown.isEmpty)
        XCTAssertNil(director.nextExpiryMs)
    }

    func testTurningOffByHandEndsItEarly() {
        var director = on(["A", "B"])
        director.turnOff(g)
        XCTAssertFalse(director.isOn(g))
        XCTAssertTrue(director.shown.isEmpty)
        // Off again is still off.
        director.turnOff(g)
        XCTAssertFalse(director.isOn(g))
    }

    func testPressingAgainStartsTheThreeSecondsAgain() {
        var director = on(["A", "B"])
        XCTAssertNil(director.turnOn(g, scene: scene(["A", "B"]), nowMs: 1000))
        XCTAssertEqual(director.shown["A"]?.untilMs, 4000)
        XCTAssertEqual(numbers(director), ["A": 1, "B": 2])
    }

    func testRapidPressesEndInTheLastState() {
        var director = GroupNumberDirector()
        for step in 0..<7 {
            if step % 2 == 0 {
                director.turnOn(g, scene: scene(["A", "B"]), nowMs: Int64(step))
            } else {
                director.turnOff(g)
            }
            XCTAssertEqual(director.isOn(g), step % 2 == 0)
            XCTAssertEqual(director.shown.count, step % 2 == 0 ? 2 : 0)
        }
        XCTAssertEqual(director.shown["B"], .init(group: g, number: 2, untilMs: 3006))
    }

    func testTurningOnAfterExpiryIsAFreshStart() {
        var director = on(["A"])
        XCTAssertNil(director.turnOn(g, scene: scene(["A"]), nowMs: 5000))
        XCTAssertEqual(director.shown["A"]?.untilMs, 8000)
    }

    // MARK: Refusals

    func testRefusedWhileTheStitchIsOnTheBoards() {
        var director = GroupNumberDirector()
        XCTAssertEqual(director.turnOn(g, scene: scene(["A", "B"], locked: true), nowMs: 0), .playing)
        XCTAssertFalse(director.isOn(g))
        XCTAssertTrue(director.shown.isEmpty)
    }

    func testRefusedWithNoBoardToShowOn() {
        var director = GroupNumberDirector()
        XCTAssertEqual(director.turnOn(g, scene: scene(["A", "B"], offline: ["A", "B"]), nowMs: 0), .noBoards)
        XCTAssertEqual(director.turnOn(g, scene: scene([]), nowMs: 0), .noBoards)
        XCTAssertFalse(director.isOn(g))
    }

    // MARK: Changes while the numbers are up

    func testAReorderShowsTheNewNumbersAndRestarts() {
        var director = on(["A", "B", "C"])
        director.refresh(scenes: [g: scene(["C", "A", "B"])], nowMs: 2000)
        XCTAssertEqual(numbers(director), ["C": 1, "A": 2, "B": 3])
        XCTAssertEqual(director.nextExpiryMs, 5000)
    }

    func testAReorderAmongBoardsNotShowingDoesNotRestart() {
        var director = on(["A", "B", "C"], offline: ["B", "C"])
        director.refresh(scenes: [g: scene(["A", "C", "B"], offline: ["B", "C"])], nowMs: 2000)
        XCTAssertEqual(numbers(director), ["A": 1])
        XCTAssertEqual(director.nextExpiryMs, 3000)
    }

    func testAnAddedMemberShowsItsNumberForTheTimeLeft() {
        var director = on(["A", "B"])
        director.refresh(scenes: [g: scene(["A", "B", "C"])], nowMs: 1200)
        XCTAssertEqual(director.shown["C"], .init(group: g, number: 3, untilMs: 3000))
        XCTAssertEqual(director.shown["A"]?.untilMs, 3000)
    }

    func testAReconnectedMemberShowsItsNumberForTheTimeLeft() {
        var director = on(["A", "B", "C"], offline: ["B"])
        director.refresh(scenes: [g: scene(["A", "B", "C"])], nowMs: 2500)
        XCTAssertEqual(director.shown["B"], .init(group: g, number: 2, untilMs: 3000))
    }

    func testARemovedMemberStopsAndTheOnesBehindItMoveUp() {
        var director = on(["A", "B", "C"])
        director.refresh(scenes: [g: scene(["A", "C"])], nowMs: 1000)
        XCTAssertEqual(numbers(director), ["A": 1, "C": 2])
        // C's number changed, so it is given its three seconds.
        XCTAssertEqual(director.nextExpiryMs, 4000)
    }

    func testRemovingTheLastMemberChangesNobodyElse() {
        var director = on(["A", "B", "C"])
        director.refresh(scenes: [g: scene(["A", "B"])], nowMs: 1000)
        XCTAssertEqual(numbers(director), ["A": 1, "B": 2])
        XCTAssertEqual(director.nextExpiryMs, 3000)
    }

    func testAMemberGoingOfflineStopsAndTheOthersStay() {
        var director = on(["A", "B", "C"])
        director.refresh(scenes: [g: scene(["A", "B", "C"], offline: ["A"])], nowMs: 1000)
        XCTAssertEqual(numbers(director), ["B": 2, "C": 3])
        XCTAssertEqual(director.nextExpiryMs, 3000)
    }

    func testEveryMemberOfflineTurnsTheSwitchOff() {
        var director = on(["A", "B"])
        director.refresh(scenes: [g: scene(["A", "B"], offline: ["A", "B"])], nowMs: 1000)
        XCTAssertFalse(director.isOn(g))
    }

    func testADeletedGroupEnds() {
        var director = on(["A", "B"])
        director.refresh(scenes: [:], nowMs: 1000)
        XCTAssertFalse(director.isOn(g))
        XCTAssertTrue(director.shown.isEmpty)
    }

    func testLeavingEveryPageEndsAll() {
        var director = on(["A", "B"])
        director.turnOn(h, scene: scene(["C"]), nowMs: 0)
        director.turnOffAll()
        XCTAssertTrue(director.groupsOn.isEmpty)
        XCTAssertTrue(director.shown.isEmpty)
    }

    // MARK: Another output takes a board

    func testAnotherOutputTakingABoardWins() {
        var director = on(["A", "B"])
        director.boardTaken("A")
        XCTAssertEqual(numbers(director), ["B": 2])
        XCTAssertTrue(director.isOn(g))
        // It is not shown a number again by a later change.
        director.refresh(scenes: [g: scene(["B", "A"])], nowMs: 1000)
        XCTAssertEqual(numbers(director), ["B": 1])
        XCTAssertEqual(director.nextExpiryMs, 4000)
    }

    func testTheSwitchGoesOffWhenTheLastBoardIsTaken() {
        var director = on(["A", "B"])
        director.boardTaken("A")
        director.boardTaken("B")
        XCTAssertFalse(director.isOn(g))
    }

    func testTurningOnAgainAsksATakenBoardAgain() {
        var director = on(["A", "B"])
        director.boardTaken("A")
        director.turnOn(g, scene: scene(["A", "B"]), nowMs: 500)
        XCTAssertEqual(numbers(director), ["A": 1, "B": 2])
    }

    func testATakenBoardThatReconnectsIsANewBoard() {
        var director = on(["A", "B"])
        director.boardTaken("A")
        director.refresh(scenes: [g: scene(["A", "B"], offline: ["A"])], nowMs: 500)
        director.refresh(scenes: [g: scene(["A", "B"])], nowMs: 900)
        XCTAssertEqual(director.shown["A"], .init(group: g, number: 1, untilMs: 3000))
    }

    func testTheStitchStartingEndsTheNumbers() {
        var director = on(["A", "B"])
        director.refresh(scenes: [g: scene(["A", "B"], locked: true)], nowMs: 1000)
        XCTAssertFalse(director.isOn(g))
        XCTAssertTrue(director.shown.isEmpty)
    }

    func testABoardThatRefusesTheNumberIsNotCountedAsShowing() {
        var director = on(["A", "B"])
        director.sendFailed(board: "B", group: g)
        XCTAssertEqual(numbers(director), ["A": 1])
        director.sendFailed(board: "A", group: g)
        XCTAssertFalse(director.isOn(g))
    }

    func testAFailureReportedForAnotherGroupIsIgnored() {
        var director = on(["A", "B"])
        director.sendFailed(board: "A", group: h)
        XCTAssertEqual(numbers(director), ["A": 1, "B": 2])
    }

    // MARK: Two groups

    func testTwoGroupsAreIndependent() {
        var director = on(["A", "B"])
        XCTAssertNil(director.turnOn(h, scene: scene(["C", "D"]), nowMs: 1000))
        XCTAssertEqual(numbers(director, of: g), ["A": 1, "B": 2])
        XCTAssertEqual(numbers(director, of: h), ["C": 1, "D": 2])
        XCTAssertEqual(director.nextExpiryMs, 3000)

        let scenes = [g: scene(["A", "B"]), h: scene(["C", "D"])]
        director.refresh(scenes: scenes, nowMs: 3000)
        XCTAssertFalse(director.isOn(g))
        XCTAssertTrue(director.isOn(h))
        XCTAssertEqual(director.nextExpiryMs, 4000)

        director.turnOff(h)
        XCTAssertTrue(director.groupsOn.isEmpty)
    }

    func testAReorderInOneGroupLeavesTheOtherAlone() {
        var director = on(["A", "B"])
        director.turnOn(h, scene: scene(["C", "D"]), nowMs: 0)
        director.refresh(scenes: [g: scene(["B", "A"]), h: scene(["C", "D"])], nowMs: 1000)
        XCTAssertEqual(director.shown["A"], .init(group: g, number: 2, untilMs: 4000))
        XCTAssertEqual(director.shown["C"], .init(group: h, number: 1, untilMs: 3000))
    }

    func testABoardInTwoGroupsShowsTheOneAskedLast() {
        var director = on(["A", "B"])
        director.turnOn(h, scene: scene(["X", "B"]), nowMs: 1000)
        XCTAssertEqual(director.shown["B"], .init(group: h, number: 2, untilMs: 4000))
        XCTAssertEqual(numbers(director, of: g), ["A": 1])

        // The first group does not take it back while the other is on, not by a reorder either.
        director.refresh(scenes: [g: scene(["B", "A"]), h: scene(["X", "B"])], nowMs: 1500)
        XCTAssertEqual(director.shown["B"]?.group, h)
        XCTAssertEqual(numbers(director, of: g), ["A": 2])
    }

    func testASharedBoardAnotherOutputTookGoesBackToNeitherGroup() {
        var director = on(["A", "S"])
        director.turnOn(h, scene: scene(["S"]), nowMs: 100)
        director.boardTaken("S")
        XCTAssertFalse(director.isOn(h))
        director.refresh(scenes: [g: scene(["A", "S"])], nowMs: 200)
        XCTAssertEqual(numbers(director), ["A": 1])
    }

    func testATakenBoardThatOnlyBecameBusyIsNotShownAgain() {
        var director = on(["A", "B"])
        director.boardTaken("B")
        // Another group's stitch has it: connected, but not reachable.
        let busy = GroupNumberScene(order: ["A", "B"], reachable: ["A"], connected: ["A", "B"])
        director.refresh(scenes: [g: busy], nowMs: 500)
        director.refresh(scenes: [g: scene(["A", "B"])], nowMs: 900)
        XCTAssertEqual(numbers(director), ["A": 1])
    }

    func testAGroupWhoseOnlyBoardWentToAnotherGroupIsOff() {
        var director = on(["B"])
        director.turnOn(h, scene: scene(["B"]), nowMs: 10)
        XCTAssertFalse(director.isOn(g))
        XCTAssertTrue(director.isOn(h))
    }

    func testABoardReturningToTwoGroupsShowsTheOneAskedLast() {
        var director = on(["A", "S"], offline: ["S"])
        director.turnOn(h, scene: scene(["C", "S"], offline: ["S"]), nowMs: 500)
        // A reorder gives the first group a later end; it was still asked first.
        director.refresh(scenes: [g: scene(["S", "A"], offline: ["S"]), h: scene(["C", "S"], offline: ["S"])], nowMs: 600)
        XCTAssertEqual(director.shown["A"], .init(group: g, number: 2, untilMs: 3600))
        director.refresh(scenes: [g: scene(["S", "A"]), h: scene(["C", "S"])], nowMs: 800)
        XCTAssertEqual(director.shown["S"], .init(group: h, number: 2, untilMs: 3500))
        XCTAssertEqual(numbers(director, of: g), ["A": 2])
    }

    func testAMemberAddedToTheGroupAskedLastLeavesTheOther() {
        var director = on(["A", "S"])
        director.turnOn(h, scene: scene(["C"]), nowMs: 500)
        director.refresh(scenes: [g: scene(["A", "S"]), h: scene(["C", "S"])], nowMs: 800)
        XCTAssertEqual(director.shown["S"], .init(group: h, number: 2, untilMs: 3500))
        XCTAssertEqual(numbers(director, of: g), ["A": 1])
    }

    func testASharedBoardGoesBackWhenTheGroupAskedLastIsOver() {
        var director = on(["A", "S"], at: 1000)
        director.turnOn(h, scene: scene(["S"]), nowMs: 1200)
        XCTAssertEqual(numbers(director, of: g), ["A": 1])
        director.turnOff(h)
        director.refresh(scenes: [g: scene(["A", "S"])], nowMs: 1500)
        // Same number as before, so for the time the first group has left.
        XCTAssertEqual(director.shown["S"], .init(group: g, number: 2, untilMs: 4000))
        XCTAssertEqual(director.shown["A"]?.untilMs, 4000)
    }
}
