import XCTest
@testable import RinaCore

final class GroupScrollBitmapTests: XCTestCase {
    private static let fontURL: URL = {
        var url = URL(fileURLWithPath: #filePath)
        url.deleteLastPathComponent() // GroupScrollBitmapTests.swift -> RinaCoreTests
        for _ in 0..<4 { url.deleteLastPathComponent() } // -> Tests -> RinaCore -> Packages -> ios
        return url.appendingPathComponent("RinaBoard/Resources/ark12.json")
    }()

    private func loadFont() throws -> ArkPixelFont {
        guard FileManager.default.fileExists(atPath: Self.fontURL.path) else {
            XCTFail("Required tracked font fixture missing at \(Self.fontURL.path)")
            throw CocoaError(.fileNoSuchFile)
        }
        return try ArkPixelFont.loadBundled(url: Self.fontURL)
    }

    // MARK: - Build

    /// Five boards at the maximum gap stay inside the wire limits
    /// (V <= 200, frames <= 3072).
    func testFiveBoardsAtMaximumGapBuildWithinWireLimits() throws {
        let font = try loadFont()
        let gap = StitchedScreenLayout.maxGap
        let layout = try StitchedScreenLayout(slotCount: 5, gapsAfter: [gap, gap, gap, gap])
        XCTAssertLessThanOrEqual(layout.virtualWidth, 200)
        let bitmap = try GroupScrollBitmap.build(text: "Rina", font: font, virtualWidth: layout.virtualWidth)
        let playback = ScrollPlayback(textWidth: bitmap.width, virtualWidth: layout.virtualWidth)
        XCTAssertLessThanOrEqual(playback.frameCount, ScrollPlayback.maxFrameCount)
    }

    func testEmptyTextThrows() throws {
        let font = try loadFont()
        XCTAssertThrowsError(try GroupScrollBitmap.build(text: "   ", font: font, virtualWidth: 30)) { error in
            XCTAssertEqual(error as? GroupScrollBitmap.BuildError, .emptyText)
        }
    }

    // MARK: - Golden case: hand-computed frame at V=46, X=24, f=49

    /// A fixed W=60 bitmap with exactly one lit pixel per row, placed at
    /// `27 + xStart(row)` (`xStart` = the row's centred valid-range start,
    /// `MatrixGeometry.validXRange`). At V=46, viewportX=24, frame 49 the
    /// rule `srcX = frame - V + viewportX + x = 27 + x` puts that pixel on
    /// `x == xStart(row)`, the first valid column of every row, i.e. logical
    /// LED index `rowStartIndex[row]` (prefix sums of
    /// `MatrixGeometry.rowLengths`
    /// `[18,20,20,20,22,22,22,22,22,22,22,22,22,20,20,20,18,16]`).
    func testGoldenFrameAtKnownViewportAndFrameIndex() {
        let width = 60
        var rows = [[Bool]](repeating: [Bool](repeating: false, count: width), count: MatrixGeometry.rows)
        for y in 0..<MatrixGeometry.rows {
            rows[y][27 + MatrixGeometry.validXRange(row: y)!.lowerBound] = true
        }
        let bitmap = ScrollBitmap(rows: rows, width: width)

        let expectedLitIndices = [
            0, 18, 38, 58, 78, 100, 122, 144, 166, 188, 210, 232, 254, 276, 296, 316, 336, 354,
        ]
        var expected = PackedFrame()
        for index in expectedLitIndices {
            expected.set(index)
        }

        let actual = ScrollPlayback(textWidth: width, virtualWidth: 46).frame(of: bitmap, at: 49, viewportX: 24)
        XCTAssertEqual(actual.bytes, expected.bytes)
        XCTAssertEqual(actual.litCount, expectedLitIndices.count)
    }

    /// Frame 0 and the last frame are dark on every board, and every slot
    /// plays the same frame count.
    func testFirstAndLastFrameAreDarkOnEveryBoard() throws {
        let font = try loadFont()
        for slotCount in [2, 3, 4, 5] {
            let layout = try StitchedScreenLayout(
                slotCount: slotCount, gapsAfter: [Int](repeating: 2, count: slotCount - 1)
            )
            let bitmap = try GroupScrollBitmap.build(text: "你好 Rina!", font: font, virtualWidth: layout.virtualWidth)
            let playback = ScrollPlayback(textWidth: bitmap.width, virtualWidth: layout.virtualWidth)
            for frameIndex in [0, playback.frameCount - 1] {
                for slot in 0..<slotCount {
                    let frame = playback.frame(of: bitmap, at: frameIndex, viewportX: layout.viewportX(slot: slot))
                    XCTAssertTrue(frame.isEmpty, "slotCount=\(slotCount) frame=\(frameIndex) slot=\(slot)")
                }
            }
        }
    }
}
