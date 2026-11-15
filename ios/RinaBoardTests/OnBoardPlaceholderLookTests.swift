import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// R6 P2 (J5b): the on-board preview of a board with no frame to show is
/// never a dark, faded face. In dark mode it is drawn as light as the board
/// itself, not as a dimmed copy over the dark page.
@MainActor
final class OnBoardPlaceholderLookTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    func testPlaceholderIsLightInDarkMode() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        let board = PageScope.Board(id: "AAAA", name: "A", mode: .textScroll)
        let view = OnBoardPlaceholder(board: board, connection: rig.boards.connection("AAAA"), showsText: false)
            .frame(width: 320, height: 240)
            .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        renderer.isOpaque = false
        let image = try XCTUnwrap(renderer.uiImage?.cgImage, "the placeholder renders")
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            // Drawn over black, the dark page under the preview.
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.setFillColor(UIColor.black.cgColor)
            context?.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context?.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        let light = stride(from: 0, to: pixels.count, by: 4).filter { index in
            let luminance = 0.2126 * Double(pixels[index]) + 0.7152 * Double(pixels[index + 1])
                + 0.0722 * Double(pixels[index + 2])
            return luminance > 160
        }.count
        XCTAssertGreaterThan(light, width * height / 10,
                             "the empty board is drawn light, not faded into a dark grey face (\(light) light pixels)")
    }
}
