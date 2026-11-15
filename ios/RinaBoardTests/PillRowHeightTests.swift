import XCTest
import SwiftUI
import UIKit
@testable import RinaBoard

/// M1/J8: the first page's three pill rows (top commands, Parts, Draw) are all
/// exactly `PillMetrics.height` tall, whatever the width.
@MainActor
final class PillRowHeightTests: XCTestCase {
    private func height(of row: some View, width: CGFloat) -> CGFloat {
        // A regular width on every platform (a phone's compact class would wrap
        // the four-chip row), and no list-row minimum: the row's own height.
        UIHostingController(rootView: row.fixedSize(horizontal: false, vertical: true)
            .environment(\.dynamicTypeSize, .large).environment(\.horizontalSizeClass, .regular))
            .sizeThatFits(in: CGSize(width: width, height: 2000)).height
    }

    func testTopPartsAndDrawRowsHaveTheSamePillHeight() {
        for width: CGFloat in [320, 480, 650, 1000] {
            let top = height(of: ChipRow(count: 4) {
                Button {} label: { CommandChip("发送", systemImage: "paperplane.fill") }
                Button {} label: { CommandChip("同步", systemImage: "arrow.triangle.2.circlepath") }
                Button {} label: { CommandChip("板上表情", systemImage: "list.bullet.rectangle") }
                Button {} label: { CommandChip("保存", systemImage: "square.and.arrow.down.fill") }
            }.buttonStyle(.pill), width: width)
            let parts = height(of: ChipRow(count: 3, singleLine: true) {
                Toggle(isOn: .constant(true)) { CommandChip("实时预览", systemImage: "livephoto") }.toggleStyle(.pill)
                Button {} label: { CommandChip("随机", systemImage: "dice.fill") }
                Toggle(isOn: .constant(false)) { CommandChip("镜像", systemImage: "circle") }.toggleStyle(.pill)
            }.buttonStyle(.pill), width: width)
            let draw = height(of: ChipRow(count: 5) {
                ForEach(0..<5, id: \.self) { _ in Button {} label: { CommandChip("清空", systemImage: "eraser.fill") } }
            }.buttonStyle(.pill), width: width)
            XCTAssertEqual(top, parts, accuracy: 0.5, "top vs parts at \(width)")
            XCTAssertEqual(parts, draw, accuracy: 0.5, "parts vs draw at \(width)")
            XCTAssertEqual(parts, PillMetrics.height, accuracy: 0.5, "parts at \(width)")
        }
    }

    /// The rows as the control page builds them: each is a `List` cell, which
    /// is taller than a pill on Mac (about 51 pt). Measured on the row itself
    /// inside the cell, so dropping `ChipRow` or the row's `fixedSize` makes
    /// the Parts row (or any row) taller than the pill and fails here.
    func testRowsInsideAListKeepThePillHeight() {
        final class Box { var heights: [String: CGFloat] = [:] }
        func probe(_ name: String, _ box: Box) -> some View {
            GeometryReader { proxy in
                Color.clear.onAppear { box.heights[name] = proxy.size.height }
                    .onChange(of: proxy.size.height) { box.heights[name] = $1 }
            }
        }
        for width: CGFloat in [320, 480, 1000] {
            let box = Box()
            let list = List {
                Section {
                    ChipRow(count: 4) {
                        Button {} label: { CommandChip("发送", systemImage: "paperplane.fill") }
                        Button {} label: { CommandChip("同步", systemImage: "arrow.triangle.2.circlepath") }
                        Button {} label: { CommandChip("板上表情", systemImage: "list.bullet.rectangle") }
                        Button {} label: { CommandChip("保存", systemImage: "square.and.arrow.down.fill") }
                    }
                    .buttonStyle(.pill).background(probe("top", box)).pillButtonRow()
                }
                Section {
                    ChipRow(count: 3, singleLine: true) {
                        Toggle(isOn: .constant(true)) { CommandChip("实时预览", systemImage: "livephoto") }.toggleStyle(.pill)
                        Button {} label: { CommandChip("随机", systemImage: "dice.fill") }
                        Toggle(isOn: .constant(false)) { CommandChip("镜像", systemImage: "circle") }.toggleStyle(.pill)
                    }
                    .buttonStyle(.pill).background(probe("parts", box)).pillButtonRow()
                }
                Section {
                    ChipRow(count: 5) {
                        ForEach(0..<5, id: \.self) { _ in Button {} label: { CommandChip("清空", systemImage: "eraser.fill") } }
                    }
                    .buttonStyle(.pill).background(probe("draw", box)).pillButtonRow()
                }
            }
            .environment(\.dynamicTypeSize, .large).environment(\.horizontalSizeClass, .regular)
            let host = UIHostingController(rootView: list)
            let window = UIWindow(frame: CGRect(x: 0, y: 0, width: width, height: 900))
            window.rootViewController = host
            window.makeKeyAndVisible()
            host.view.layoutIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.3))
            host.view.layoutIfNeeded()
            for name in ["top", "parts", "draw"] {
                XCTAssertEqual(box.heights[name] ?? -1, PillMetrics.height, accuracy: 0.5, "\(name) in a list at \(width)")
            }
        }
    }
}
