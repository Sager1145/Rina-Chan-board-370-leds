import Foundation
import XCTest
import RinaCore
@testable import RinaBoard

/// Static text on one board: the text is uploaded without starting, held on
/// its home frame, moved by absolute `scroll_seek` commands inside the static
/// range, and the selector moves a text already on the board with commands
/// only. Group counterparts live next to the group fixtures in
/// `BoardGroupTests.swift`.
@MainActor
final class StaticTextModeTests: XCTestCase {
    private static let defaultsKeys = [TextViewModel.displayModeKey, TextViewModel.ignoreGroupGapKey]
    /// Wider than a board, so the static range has room to move.
    private static let text = "你好世界这是静态文字测试"

    override func setUp() {
        super.setUp()
        Self.defaultsKeys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
    }

    override func tearDown() {
        Self.defaultsKeys.forEach { UserDefaults.standard.removeObject(forKey: $0) }
        super.tearDown()
    }

    private func connectedBoard() async -> (BoardConnection, FakeRinaTransport) {
        let transport = FakeRinaTransport()
        let connection = BoardConnection()
        let connected = await connection.connect(using: transport)
        XCTAssertTrue(connected)
        return (connection, transport)
    }

    private func sentSeeks(_ transport: FakeRinaTransport) -> [(frame: Int, hold: Bool)] {
        transport.sentCommands.filter { $0.name == "scroll_seek" }.map {
            ($0.fields["frameIndex"] as? Int ?? -1, $0.fields["hold"] as? Bool ?? false)
        }
    }

    /// A board holding `text` static, ready for steps.
    private func staticBoard() async throws -> (BoardConnection, FakeRinaTransport, TextViewModel, ScrollTimeline) {
        let (connection, transport) = await connectedBoard()
        let model = TextViewModel()
        model.displayMode = .staticText
        model.text = Self.text
        await model.send(connection: connection)
        model.suspendPreviewLoop()
        let timeline = try XCTUnwrap(model.timeline)
        XCTAssertNil(model.errorMessage)
        return (connection, transport, model, timeline)
    }

    // MARK: Send

    func testStaticSendUploadsTextOnlyWithoutStartingThenHoldsOnHome() async throws {
        let (connection, transport, model, timeline) = try await staticBoard()
        defer { connection.disconnect() }

        let begin = try XCTUnwrap(transport.sentBlobBegins.last)
        XCTAssertEqual(begin["kind"] as? String, "scroll_bitmap")
        XCTAssertEqual(begin["width"] as? Int, timeline.bitmap.width)
        XCTAssertEqual(timeline.frameCount, timeline.bitmap.width + 22 + 1, "no blank columns around the text")
        XCTAssertEqual(begin["virtualWidth"] as? Int, 22)
        XCTAssertEqual(begin["viewportX"] as? Int, 0)
        let end = try XCTUnwrap(transport.sentFrames(type: .blobEnd).last)
        let endFields = try XCTUnwrap(JSONSerialization.jsonObject(with: end.payload) as? [String: Any])
        XCTAssertEqual(endFields["start"] as? Bool, false)

        let seeks = transport.sentCommands.filter { $0.name == "scroll_seek" }
        XCTAssertEqual(seeks.count, 1, "exactly one seek holds the stored text")
        XCTAssertEqual(seeks[0].fields["frameIndex"] as? Int, timeline.playback.homeFrame)
        XCTAssertEqual(seeks[0].fields["hold"] as? Bool, true)
        XCTAssertNil(transport.sentCommands.first { $0.name == "start_scroll" })
        XCTAssertTrue(model.boardPaused)
        XCTAssertEqual(model.displayIndex, timeline.playback.homeFrame)
    }

    func testScrollingSendStartsTheUploadAndSendsNoSeek() async throws {
        let (connection, transport) = await connectedBoard()
        defer { connection.disconnect() }
        let model = TextViewModel()
        model.text = Self.text

        await model.send(connection: connection)
        model.suspendPreviewLoop()

        let end = try XCTUnwrap(transport.sentFrames(type: .blobEnd).last)
        let endFields = try XCTUnwrap(JSONSerialization.jsonObject(with: end.payload) as? [String: Any])
        XCTAssertEqual(endFields["start"] as? Bool, true)
        XCTAssertTrue(sentSeeks(transport).isEmpty)
        XCTAssertFalse(model.boardPaused)
    }

    func testSendRefusesABoardWithoutTheScrollViewCapability() async throws {
        let transport = FakeRinaTransport()
        transport.infoCaps = ["identify", "clock_sample", "group_start"]
        let connection = BoardConnection()
        let connected = await connection.connect(using: transport)
        XCTAssertTrue(connected)
        defer { connection.disconnect() }
        let model = TextViewModel()
        model.text = Self.text

        await model.send(connection: connection)

        XCTAssertEqual(model.errorMessage, TextViewModel.TextError.firmwareTooOld.errorDescription)
        XCTAssertEqual(transport.sentCount(type: .blobBegin), 0)
    }

    // MARK: Steps

    func testStaticStepsAreAbsoluteSeeksHeldAndClampedAtBothEnds() async throws {
        let (connection, transport, model, timeline) = try await staticBoard()
        defer { connection.disconnect() }
        let home = timeline.playback.homeFrame
        let range = try XCTUnwrap(model.staticRange)
        XCTAssertEqual(range, timeline.playback.staticRange(visibleWidth: MatrixGeometry.cols))
        XCTAssertEqual(range.lowerBound, home)
        XCTAssertGreaterThan(range.upperBound - range.lowerBound, 36)
        XCTAssertEqual(model.characterStepColumns, 12)
        transport.resetRecordedFrames()

        await model.moveStatic(columns: model.characterStepColumns, connection: connection)
        await model.moveStatic(columns: 1, connection: connection)
        await model.moveStatic(columns: -model.characterStepColumns, connection: connection)
        XCTAssertEqual(sentSeeks(transport).map(\.frame), [home + 12, home + 13, home + 1])
        XCTAssertTrue(sentSeeks(transport).allSatisfy(\.hold))
        XCTAssertEqual(model.displayIndex, home + 1)
        XCTAssertTrue(model.boardPaused)

        // Past the start: stops on it and the back step is off.
        await model.moveStatic(columns: -1_000, connection: connection)
        XCTAssertEqual(sentSeeks(transport).last?.frame, range.lowerBound)
        XCTAssertFalse(model.canMoveStatic(columns: -1))
        XCTAssertTrue(model.canMoveStatic(columns: 1))
        await model.moveStatic(columns: -12, connection: connection)
        XCTAssertEqual(sentSeeks(transport).last?.frame, range.lowerBound, "no move past the start")

        // Past the end: stops on it and the forward step is off.
        await model.moveStatic(columns: 100_000, connection: connection)
        XCTAssertEqual(sentSeeks(transport).last?.frame, range.upperBound)
        XCTAssertFalse(model.canMoveStatic(columns: 1))
        XCTAssertTrue(model.canMoveStatic(columns: -1))
        await model.moveStatic(columns: 12, connection: connection)
        XCTAssertEqual(sentSeeks(transport).last?.frame, range.upperBound, "no move past the end")
        XCTAssertEqual(model.displayIndex, range.upperBound)
    }

    func testRapidStaticTapsAccumulateFromTheLatestTarget() async throws {
        let (connection, transport, model, timeline) = try await staticBoard()
        defer { connection.disconnect() }
        let home = timeline.playback.homeFrame
        transport.resetRecordedFrames()

        async let first: Void = model.moveStatic(columns: 12, connection: connection)
        async let second: Void = model.moveStatic(columns: 12, connection: connection)
        async let third: Void = model.moveStatic(columns: 12, connection: connection)
        _ = await (first, second, third)

        XCTAssertEqual(sentSeeks(transport).map(\.frame), [home + 12, home + 24, home + 36])
        XCTAssertEqual(model.displayIndex, home + 36)
    }

    func testStaticSeekStaysInsideTheRangeAndHolds() async throws {
        let (connection, transport, model, timeline) = try await staticBoard()
        defer { connection.disconnect() }
        let range = timeline.playback.staticRange(visibleWidth: MatrixGeometry.cols)
        transport.resetRecordedFrames()

        await model.seek(toFrame: 9_999, connection: connection)
        await model.seek(toFrame: 0, connection: connection)

        XCTAssertEqual(sentSeeks(transport).map(\.frame), [range.upperBound, range.lowerBound])
        XCTAssertTrue(sentSeeks(transport).allSatisfy(\.hold))
    }

    // MARK: Selector after the send

    func testSwitchingToStaticAfterAScrollSendHoldsOnHomeWithoutUploading() async throws {
        let (connection, transport) = await connectedBoard()
        defer { connection.disconnect() }
        let model = TextViewModel()
        model.text = Self.text
        await model.send(connection: connection)
        model.suspendPreviewLoop()
        let timeline = try XCTUnwrap(model.timeline)
        transport.resetRecordedFrames()

        model.displayMode = .staticText
        XCTAssertEqual(transport.sentCount(type: .cmd), 0, "the selector alone sends nothing")
        await model.applyDisplayMode(on: connection)

        XCTAssertEqual(transport.sentCommands.map(\.name), ["scroll_seek"])
        XCTAssertEqual(transport.sentCommands.first?.fields["frameIndex"] as? Int, timeline.playback.homeFrame)
        XCTAssertEqual(transport.sentCommands.first?.fields["hold"] as? Bool, true)
        XCTAssertEqual(transport.sentCount(type: .blobBegin), 0)
        XCTAssertTrue(model.boardPaused)
    }

    func testSwitchingBackToScrollingResumesWithoutUploading() async throws {
        let (connection, transport, model, _) = try await staticBoard()
        defer { connection.disconnect() }
        await model.moveStatic(columns: 24, connection: connection)
        transport.resetRecordedFrames()

        model.displayMode = .scrolling
        await model.applyDisplayMode(on: connection)

        XCTAssertEqual(transport.sentCommands.map(\.name), ["resume_scroll"])
        XCTAssertEqual(transport.sentCount(type: .blobBegin), 0)
        XCTAssertFalse(model.boardPaused)
    }

    func testChangingTheSelectorWithoutAControlledScrollSendsNothing() async throws {
        let (connection, transport) = await connectedBoard()
        defer { connection.disconnect() }
        let model = TextViewModel()
        transport.resetRecordedFrames()

        model.displayMode = .staticText
        await model.applyDisplayMode(on: connection)
        model.displayMode = .scrolling
        await model.applyDisplayMode(on: connection)

        XCTAssertEqual(transport.sentCount(type: .cmd), 0)
        XCTAssertEqual(transport.sentCount(type: .blobBegin), 0)
    }

    // MARK: Persistence

    func testSelectorAndGapSettingAreRemembered() {
        XCTAssertEqual(TextViewModel().displayMode, .scrolling)
        XCTAssertTrue(TextViewModel().ignoreGroupGap, "ignoring the gap is the default")

        let model = TextViewModel()
        model.displayMode = .staticText
        model.ignoreGroupGap = false

        let reloaded = TextViewModel()
        XCTAssertEqual(reloaded.displayMode, .staticText)
        XCTAssertFalse(reloaded.ignoreGroupGap)
        XCTAssertEqual(reloaded.groupDisplay, .staticText(ignoringGaps: false))
        reloaded.displayMode = .scrolling
        XCTAssertEqual(reloaded.groupDisplay, .scrolling)
    }
}
