import XCTest
import SwiftUI
import UIKit
@testable import RinaBoard

/// The Scrolling / Static selector is a segmented switch over the transport
/// row: the same left and right edges, nothing clipped.
@MainActor
final class TextSelectorLayoutTests: XCTestCase {
    func testSelectorLinesUpWithTheTransportRowAtEveryWidth() {
        final class Box { var frames: [String: CGRect] = [:] }
        func probe(_ name: String, _ box: Box) -> some View {
            GeometryReader { proxy in
                Color.clear.onAppear { box.frames[name] = proxy.frame(in: .global) }
                    .onChange(of: proxy.frame(in: .global)) { box.frames[name] = $1 }
            }
        }
        for width: CGFloat in [320, 390, 480, 700, 1000] {
            for mode in [TextDisplayMode.scrolling, .staticText] {
                let box = Box()
                let list = List {
                    Section {
                        TextDisplayModeSelector(mode: .constant(mode)).background(probe("selector", box))
                    }
                    Section {
                        StaticTextControls(
                            isConnected: true, isUploading: false, uploadProgress: nil, isGeneratingFont: false,
                            canSend: true, hasText: true, canMoveBack: true, canMoveForward: true,
                            onSend: {}, onCharacterBack: {}, onCharacterForward: {}, onFrameBack: {}, onFrameForward: {}
                        ).background(probe("row", box))
                    }
                }
                .listSectionSpacing(.compact)
                .background(probe("list", box))
                .environment(\.dynamicTypeSize, .large)
                let host = UIHostingController(rootView: list)
                let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 900))
                window.rootViewController = host
                window.makeKeyAndVisible()
                host.view.layoutIfNeeded()
                RunLoop.current.run(until: Date().addingTimeInterval(0.3))
                host.view.layoutIfNeeded()
                guard let selector = box.frames["selector"], let row = box.frames["row"],
                      let container = box.frames["list"] else {
                    XCTFail("no frames at \(width)")
                    continue
                }
                XCTAssertEqual(selector.minX, row.minX, accuracy: 0.5, "left edge at \(width) \(mode)")
                XCTAssertEqual(selector.maxX, row.maxX, accuracy: 0.5, "right edge at \(width) \(mode)")
                XCTAssertGreaterThan(selector.height, 20, "selector has a height at \(width)")
                XCTAssertTrue(container.contains(selector), "selector inside its container at \(width)")
                XCTAssertLessThanOrEqual(selector.maxY, row.minY, "selector above the row, not under it, at \(width)")
                window.isHidden = true
            }
        }
    }
}
