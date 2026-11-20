import XCTest
@testable import RinaCore

/// The one rule that places uploaded text on the display, for scrolling and
/// for static text, on one board and on a stitched group.
final class ScrollPlaybackTests: XCTestCase {
    private static let fontURL: URL = {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent()
        for _ in 0..<4 { url.deleteLastPathComponent() }
        return url.appendingPathComponent("RinaBoard/Resources/ark12.json")
    }()

    private func loadFont() throws -> ArkPixelFont {
        try ArkPixelFont.loadBundled(url: Self.fontURL)
    }

    /// A bitmap whose column `c` is lit on row `c % rows` only, so every
    /// column can be told apart.
    private func stripes(width: Int) -> ScrollBitmap {
        var rows = [[Bool]](repeating: [Bool](repeating: false, count: width), count: MatrixGeometry.rows)
        for c in 0..<width { rows[c % MatrixGeometry.rows][c] = true }
        return ScrollBitmap(rows: rows, width: width)
    }

    // MARK: Position rule

    func testFrameCountIsTextPlusDisplayPlusOne() {
        XCTAssertEqual(ScrollPlayback(textWidth: 60, virtualWidth: 22).frameCount, 83)
        XCTAssertEqual(ScrollPlayback(textWidth: 1, virtualWidth: 22).frameCount, 24)
        XCTAssertEqual(ScrollPlayback(textWidth: 60, virtualWidth: 198).frameCount, 259)
    }

    func testFirstAndLastFrameAreBlankAndTheirNeighboursAreNot() {
        let playback = ScrollPlayback(textWidth: 40, virtualWidth: 54)
        let bitmap = stripes(width: 40)
        // The whole display, which no gap hides.
        func lit(_ frame: Int) -> Bool {
            playback.canvas(of: bitmap, at: frame).rows.contains { $0.contains(true) }
        }
        XCTAssertFalse(lit(0))
        XCTAssertTrue(lit(1))
        XCTAssertTrue(lit(playback.frameCount - 2))
        XCTAssertFalse(lit(playback.frameCount - 1))
    }

    func testTextEntersAtTheRightEdgeAndLeavesAtTheLeft() {
        let playback = ScrollPlayback(textWidth: 40, virtualWidth: 54)
        XCTAssertEqual(playback.textColumn(frame: 1, viewportX: 32, boardX: 21), 0)
        XCTAssertNil(playback.textColumn(frame: 1, viewportX: 32, boardX: 20))
        XCTAssertEqual(playback.textColumn(frame: playback.frameCount - 2, viewportX: 0, boardX: 0), 39)
        XCTAssertNil(playback.textColumn(frame: playback.frameCount - 2, viewportX: 0, boardX: 1))
    }

    func testHomeFrameShowsTheFirstColumnAtTheLeftEdge() {
        for virtualWidth in [22, 54, 198] {
            let playback = ScrollPlayback(textWidth: 300, virtualWidth: virtualWidth)
            XCTAssertEqual(playback.homeFrame, virtualWidth)
            XCTAssertEqual(playback.textColumn(frame: playback.homeFrame, viewportX: 0, boardX: 0), 0)
            XCTAssertEqual(playback.textColumn(frame: playback.homeFrame, viewportX: 22, boardX: 3), 25)
        }
    }

    /// Each board's frame is the crop of the whole display at its viewport.
    func testBoardFrameIsTheCropOfTheCanvasAtItsViewport() throws {
        let layout = try StitchedScreenLayout(slotCount: 3, gapsAfter: [10, 4])
        let playback = ScrollPlayback(textWidth: 120, virtualWidth: layout.virtualWidth)
        let bitmap = stripes(width: 120)
        for frame in [0, 1, 37, playback.homeFrame, 150, playback.frameCount - 1] {
            let canvas = playback.canvas(of: bitmap, at: frame)
            for slot in 0..<3 {
                let viewportX = layout.viewportX(slot: slot)
                let board = playback.frame(of: bitmap, at: frame, viewportX: viewportX)
                var expected = PackedFrame()
                var index = 0
                for y in 0..<MatrixGeometry.rows {
                    guard let range = MatrixGeometry.validXRange(row: y) else { continue }
                    for x in range {
                        expected[index] = canvas.rows[y][viewportX + x]
                        index += 1
                    }
                }
                XCTAssertEqual(board, expected, "frame \(frame) slot \(slot)")
            }
        }
    }

    /// With the gaps ignored the boards show consecutive columns: at home the
    /// second board starts at text column 22 whatever the configured gap.
    func testIgnoringGapsGivesConsecutiveColumnsWithTheSameFrameCount() throws {
        let layout = try StitchedScreenLayout(slotCount: 2, gapsAfter: [10])
        let playback = ScrollPlayback(textWidth: 100, virtualWidth: layout.virtualWidth)
        XCTAssertEqual(layout.gaplessWidth, 44)
        XCTAssertEqual(layout.gaplessViewportX(slot: 1), 22)
        XCTAssertEqual(layout.viewportX(slot: 1), 32)
        XCTAssertEqual(playback.textColumn(frame: playback.homeFrame,
                                           viewportX: layout.gaplessViewportX(slot: 1), boardX: 0), 22)
        XCTAssertEqual(playback.textColumn(frame: playback.homeFrame,
                                           viewportX: layout.viewportX(slot: 1), boardX: 0), 32)
        // The override changes a viewport, never the frame space.
        XCTAssertEqual(playback.frameCount, 100 + 54 + 1)
    }

    // MARK: Static range and steps

    func testStaticRangeOfLongTextRunsFromLeftAlignedStartToRightAlignedEnd() {
        let playback = ScrollPlayback(textWidth: 100, virtualWidth: 22)
        let range = playback.staticRange(visibleWidth: 22)
        XCTAssertEqual(range, 22...100)
        // Upper end: the last text column sits in the last display column.
        XCTAssertEqual(playback.textColumn(frame: range.upperBound, viewportX: 0, boardX: 21), 99)
    }

    func testStaticRangeOfShortTextRunsFromRightAlignedToLeftAligned() {
        let playback = ScrollPlayback(textWidth: 12, virtualWidth: 54)
        let range = playback.staticRange(visibleWidth: 44)
        XCTAssertEqual(range, (54 - 32)...54)
        // Lower end: the last text column sits in the last visible column (43).
        XCTAssertEqual(playback.textColumn(frame: range.lowerBound, viewportX: 22, boardX: 21), 11)
        XCTAssertTrue(range.contains(playback.homeFrame))
    }

    func testStaticRangeOfTextExactlyAsWideAsTheDisplayIsHomeOnly() {
        let playback = ScrollPlayback(textWidth: 44, virtualWidth: 54)
        XCTAssertEqual(playback.staticRange(visibleWidth: 44), 54...54)
    }

    func testStaticStepsAreCutShortAtTheEndsAndNeverWrap() {
        let playback = ScrollPlayback(textWidth: 50, virtualWidth: 22) // range 22...50
        XCTAssertEqual(playback.staticFrame(from: 22, movedBy: 12, visibleWidth: 22), 34)
        XCTAssertEqual(playback.staticFrame(from: 34, movedBy: 12, visibleWidth: 22), 46)
        XCTAssertEqual(playback.staticFrame(from: 46, movedBy: 12, visibleWidth: 22), 50)
        XCTAssertEqual(playback.staticFrame(from: 50, movedBy: 12, visibleWidth: 22), 50)
        XCTAssertEqual(playback.staticFrame(from: 50, movedBy: 1, visibleWidth: 22), 50)
        XCTAssertEqual(playback.staticFrame(from: 30, movedBy: -12, visibleWidth: 22), 22)
        XCTAssertEqual(playback.staticFrame(from: 22, movedBy: -1, visibleWidth: 22), 22)
    }

    /// A position left by scrolling (anywhere in the run-in or run-out) is
    /// brought into the static range before it is moved.
    func testStaticStepStartsFromTheNearestFrameOfTheRange() {
        let playback = ScrollPlayback(textWidth: 50, virtualWidth: 22) // range 22...50
        XCTAssertEqual(playback.staticFrame(from: 3, movedBy: 1, visibleWidth: 22), 23)
        XCTAssertEqual(playback.staticFrame(from: 70, movedBy: -1, visibleWidth: 22), 49)
        XCTAssertEqual(playback.staticFrame(clamping: 0, visibleWidth: 22), 22)
        XCTAssertEqual(playback.staticFrame(clamping: 72, visibleWidth: 22), 50)
    }

    func testCharacterStepIsTheHanAdvanceOfTheFont() throws {
        let font = try loadFont()
        XCTAssertEqual(ScrollRasterizer.characterStepColumns(font: font), 12)
        // Pure Han text is as wide as its characters, so a character step
        // from home lands on a glyph boundary.
        let bitmap = ScrollRasterizer.buildTextBitmap(text: "中文显示", font: font)
        XCTAssertEqual(bitmap.width, 4 * 12)
    }

    // MARK: Content holds the text alone

    func testTextBitmapHasNoBlankColumnsAroundTheText() throws {
        let font = try loadFont()
        let bitmap = ScrollRasterizer.buildTextBitmap(text: "中", font: font)
        XCTAssertEqual(bitmap.width, 12)
        let timeline = try ScrollRasterizer.makeTimeline(text: "中", font: font, fps: 10)
        XCTAssertEqual(timeline.bitmap.width, 12)
        XCTAssertEqual(timeline.frameCount, 12 + 22 + 1)
        XCTAssertTrue(timeline.frame(at: 0).isEmpty)
        XCTAssertFalse(timeline.frame(at: timeline.playback.homeFrame).isEmpty)
        XCTAssertTrue(timeline.frame(at: timeline.frameCount - 1).isEmpty)
    }

    func testGroupBuildIsTheSameBitmapWhateverTheDisplayWidth() throws {
        let font = try loadFont()
        let narrow = try GroupScrollBitmap.build(text: "Rina 中文", font: font, virtualWidth: 44)
        let wide = try GroupScrollBitmap.build(text: "Rina 中文", font: font, virtualWidth: 198)
        XCTAssertEqual(narrow.packedBytes(), wide.packedBytes())
        XCTAssertEqual(narrow.width, ScrollRasterizer.buildTextBitmap(text: "Rina 中文", font: font).width)
    }

    func testGroupBuildRefusesMoreFramesThanTheLimit() throws {
        let font = try loadFont()
        let text = String(repeating: "国", count: 250) // 3000 columns
        XCTAssertNoThrow(try GroupScrollBitmap.build(text: text, font: font, virtualWidth: 44))
        XCTAssertThrowsError(try GroupScrollBitmap.build(text: text, font: font, virtualWidth: 198)) { error in
            XCTAssertEqual(error as? GroupScrollBitmap.BuildError,
                           .tooManyFrames(frameCount: 3000 + 198 + 1, limit: 3072))
        }
    }

    func testCommandsCarryTheViewport() {
        XCTAssertEqual(RinaCommand.scrollSeek(frameIndex: 54, viewportX: 22).jsonObject["viewportX"] as? Int, 22)
        XCTAssertNil(RinaCommand.scrollSeek(frameIndex: 54).jsonObject["viewportX"])
        let start = RinaCommand.groupStart(atUs: 1, bootId: "b", intervalMs: 50, startFrame: 3, loop: true,
                                           viewportX: 32)
        XCTAssertEqual(start.jsonObject["viewportX"] as? Int, 32)
    }
}
