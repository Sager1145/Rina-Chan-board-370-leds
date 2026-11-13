import XCTest
@testable import RinaCore

final class PeerSettingsTests: XCTestCase {
    private typealias Values = PeerSettings.Values

    func testValuesReadAndWriteEachField() {
        var values = Values()
        XCTAssertTrue(values.isEmpty)
        values[.brightness] = .brightness(80)
        values[.color] = .color("#112233")
        values[.autoInterval] = .autoInterval(ms: 1500)
        XCTAssertEqual(values, Values(brightness: 80, colorHex: "#112233", autoIntervalMs: 1500))
        XCTAssertEqual(values[.brightness], .brightness(80))
        values[.color] = nil
        XCTAssertNil(values.colorHex)
        XCTAssertFalse(values.isEmpty)
    }

    func testReportedValuesComeFromTheRendererStatus() throws {
        let renderer = try JSONDecoder().decode(
            RendererStatus.self, from: Data(##"{"brightness":42,"color":"#ABCDEF","autoIntervalMs":900}"##.utf8))
        XCTAssertEqual(Values(reported: renderer), Values(brightness: 42, colorHex: "#abcdef", autoIntervalMs: 900))
        XCTAssertTrue(Values(reported: nil).isEmpty)
    }

    func testColoursCompareWithoutRegardToCase() {
        XCTAssertEqual(PeerSettings.Value.color("#ABCDEF"), .color("#abcdef"))
        XCTAssertNotEqual(PeerSettings.Value.color("#abcdef"), .color("#abcdee"))
        XCTAssertNotEqual(PeerSettings.Value.brightness(1), .autoInterval(ms: 1))
    }

    func testEachValueWritesItsOwnCommand() {
        XCTAssertEqual(PeerSettings.Value.brightness(77).command.name, "set_brightness")
        XCTAssertEqual(PeerSettings.Value.color("#010203").command.name, "set_color")
        XCTAssertEqual(PeerSettings.Value.autoInterval(ms: 700).command.name, "set_auto_interval")
        XCTAssertEqual(PeerSettings.Value.autoInterval(ms: 700).field, .autoInterval)
    }

    func testEffectiveIsTheRequestOrElseTheReport() {
        let effective = PeerSettings.effective(
            desired: Values(brightness: 80),
            reported: Values(brightness: 30, colorHex: "#112233"))
        XCTAssertEqual(effective, Values(brightness: 80, colorHex: "#112233"))
    }

    func testSummaryIsUniformWhenEveryBoardAgrees() {
        let boards = [Values(brightness: 80), Values(brightness: 80), Values()]
        XCTAssertEqual(PeerSettings.summary(of: .brightness, boards: boards), .uniform(.brightness(80)))
        XCTAssertEqual(PeerSettings.summary(of: .brightness, boards: boards).uniformValue, .brightness(80))
    }

    func testSummaryListsEachBoardsValueWhenTheyDiffer() {
        let boards = [Values(brightness: 80), Values(brightness: 30), Values(brightness: 80)]
        let summary = PeerSettings.summary(of: .brightness, boards: boards)
        XCTAssertEqual(summary, .mixed([.brightness(80), .brightness(30), .brightness(80)]))
        XCTAssertNil(summary.uniformValue)
    }

    func testSummaryIsUnknownWhenNoBoardHasAValue() {
        XCTAssertEqual(PeerSettings.summary(of: .color, boards: [Values(brightness: 1), Values()]), .unknown)
        XCTAssertEqual(PeerSettings.summary(of: .color, boards: []), .unknown)
    }

    func testDifferencesNameOnlyTheFieldsThatDisagree() {
        let differences = PeerSettings.differences(
            desired: Values(brightness: 80, colorHex: "#ABCDEF", autoIntervalMs: 1000),
            reported: Values(brightness: 30, colorHex: "#abcdef"))
        XCTAssertEqual(differences, [.init(reported: .brightness(30), desired: .brightness(80))])
        XCTAssertEqual(differences.first?.field, .brightness)
        XCTAssertTrue(PeerSettings.differences(desired: Values(), reported: Values(brightness: 30)).isEmpty)
    }

    func testANewValueTheAppDidNotSendReplacesTheRequest() {
        XCTAssertTrue(PeerSettings.reportReplacesRequest(
            desired: .brightness(80), reported: .brightness(55), previous: .brightness(80), isWriting: false))
        // The first report on a link counts as new.
        XCTAssertTrue(PeerSettings.reportReplacesRequest(
            desired: .brightness(80), reported: .brightness(55), previous: nil, isWriting: false))
    }

    func testAReportThatConfirmsOrLagsKeepsTheRequest() {
        XCTAssertFalse(PeerSettings.reportReplacesRequest(
            desired: .brightness(80), reported: .brightness(80), previous: .brightness(30), isWriting: false))
        // Still the old value: the write failed, the difference stays.
        XCTAssertFalse(PeerSettings.reportReplacesRequest(
            desired: .brightness(80), reported: .brightness(30), previous: .brightness(30), isWriting: false))
        XCTAssertFalse(PeerSettings.reportReplacesRequest(
            desired: .brightness(80), reported: .brightness(55), previous: .brightness(30), isWriting: true))
        XCTAssertFalse(PeerSettings.reportReplacesRequest(
            desired: nil, reported: .brightness(55), previous: .brightness(30), isWriting: false))
        XCTAssertFalse(PeerSettings.reportReplacesRequest(
            desired: .brightness(80), reported: nil, previous: .brightness(30), isWriting: false))
    }

    func testValuesRoundTripThroughJSON() throws {
        let values = Values(brightness: 80, colorHex: "#112233", autoIntervalMs: 1500)
        let data = try JSONEncoder().encode(["AAAA": values])
        XCTAssertEqual(try JSONDecoder().decode([String: Values].self, from: data), ["AAAA": values])
    }
}
