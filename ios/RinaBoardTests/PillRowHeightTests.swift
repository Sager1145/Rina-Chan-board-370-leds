import XCTest
import SwiftUI
import UIKit
@testable import RinaBoard

/// M1/J8: the first page's three pill rows (top commands, Parts, Draw) are all
/// exactly `PillMetrics.height` tall, whatever the width.
@MainActor
final class PillRowHeightTests: XCTestCase {
    private func height(of row: some View, width: CGFloat) -> CGFloat {
        UIHostingController(rootView: row.environment(\.dynamicTypeSize, .large))
            .sizeThatFits(in: CGSize(width: width, height: 2000)).height
    }

    func testTopPartsAndDrawRowsHaveTheSamePillHeight() {
        for width: CGFloat in [320, 480, 650, 1000] {
            let top = height(of: ChipRow(count: 4) {
                Button {} label: { CommandChip("发送", systemImage: "paperplane.fill") }
                Button {} label: { CommandChip("同步", systemImage: "arrow.triangle.2.circlepath") }
                Button {} label: { CommandChip("板上表情", systemImage: "list.bullet.rectangle") }
                Button {} label: { CommandChip("保存", systemImage: "square.and.arrow.down.fill") }
            }.buttonStyle(.pill).pillButtonRow(), width: width)
            let parts = height(of: ChipRow(count: 3, singleLine: true) {
                Toggle(isOn: .constant(true)) { CommandChip("实时预览", systemImage: "livephoto") }.toggleStyle(.pill)
                Button {} label: { CommandChip("随机", systemImage: "dice.fill") }
                Toggle(isOn: .constant(false)) { CommandChip("镜像", systemImage: "circle") }.toggleStyle(.pill)
            }.buttonStyle(.pill).pillButtonRow(), width: width)
            let draw = height(of: ChipRow(count: 5) {
                ForEach(0..<5, id: \.self) { _ in Button {} label: { CommandChip("清空", systemImage: "eraser.fill") } }
            }.buttonStyle(.pill).pillButtonRow(), width: width)
            XCTAssertEqual(top, parts, accuracy: 0.5, "top vs parts at \(width)")
            XCTAssertEqual(parts, draw, accuracy: 0.5, "parts vs draw at \(width)")
            XCTAssertEqual(parts, PillMetrics.height, accuracy: 0.5, "parts at \(width)")
        }
    }
}
