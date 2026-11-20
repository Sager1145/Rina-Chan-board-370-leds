import SwiftUI
import UIKit
import XCTest
import RinaCore
@testable import RinaBoard

/// N1: nothing under or around a page's preview moves the page. On the real
/// pages, mounted, the picture, the 板上 / 草稿 row, the status line and the
/// first thing under them keep their frames while the switch is flipped, the
/// status changes, a notice comes and goes, the board disconnects, and a
/// board or group with a longest name is looked at.
@MainActor
final class PreviewNoShiftLayoutTests: XCTestCase {
    private var rig: PageRig!

    /// A board name at the length limit (27 UTF-8 bytes: nine Chinese or
    /// Japanese characters), in the characters that are widest.
    private static let longName = String(repeating: "璃奈板", count: 3)

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    // MARK: The lines themselves

    func testTheStatusLineHasOneHeightWhateverItSays() {
        let long = String(repeating: "正在接管上次的多板滚动", count: 4)
        for typeSize in [DynamicTypeSize.xSmall, .large, .xxxLarge, .accessibility1, .accessibility5] {
            for width: CGFloat in [150, 320, 700] {
                let lines: [AnyView] = [
                    AnyView(BoardPreviewStatus("已同步", systemImage: "checkmark.circle", tone: .live) { Text(verbatim: "点亮 12 / 370") }),
                    AnyView(BoardPreviewStatus("未播放", systemImage: "stop.circle", tone: .neutral) { EmptyView() }),
                    AnyView(BoardPreviewStatus(Text(verbatim: long), systemImage: "arrow.triangle.2.circlepath.circle",
                                               tone: .pending) { Text(verbatim: long) }),
                    AnyView(BoardPreviewStatus(Text(verbatim: Self.longName), systemImage: "face.smiling", tone: .live) {
                        Text(verbatim: "上次读取 16:44:12")
                    }),
                    AnyView(BoardPreviewDetailOnly { Text(verbatim: "0 / 370") }),
                    AnyView(BoardPreviewDetailOnly { EmptyView() }),
                    AnyView(BoardPreviewStatusSlot { EmptyView() }),
                ]
                let heights = lines.map { height(of: $0, width: width, typeSize: typeSize) }
                XCTAssertGreaterThan(heights[0], 0)
                for (index, value) in heights.enumerated() {
                    XCTAssertEqual(value, heights[0], accuracy: 0.5, "line \(index) at \(typeSize), \(width) pt")
                }
            }
        }
    }

    private func height(of view: some View, width: CGFloat, typeSize: DynamicTypeSize) -> CGFloat {
        UIHostingController(rootView: view.environment(\.dynamicTypeSize, typeSize))
            .sizeThatFits(in: CGSize(width: width, height: 2000)).height
    }

    // MARK: The real pages

    func testExpressionsPageKeepsItsLayout() async throws {
        try await forEveryLayout(named: "expressions", page: { AnyView(ControlView()) }) { rig, check in
            XCTAssertTrue(try XCTUnwrap(self.sourcePicker()).isEnabled, "a connected board offers its picture")
            try await self.flipTheSwitch(check)

            rig.editor.toggle(led: 5, connection: rig.current)
            await check("unsent draft")
            await rig.editor.send(connection: rig.current)
            XCTAssertNotNil(rig.editor.sendConfirmationMessage)
            await check("sent, with its confirmation")
            XCTAssertEqual(BoardStatusProbe.count("controlDrawingHint"), 0, "no hint over a drawing")
            rig.editor.clear(connection: rig.current)
            await check("empty draft, with its reason and the hint in the picture")
            if rig.editor.editingFaceId == nil, BoardStatusProbe.count("previewDraft") > 0 {
                XCTAssertEqual(BoardStatusProbe.count("controlDrawingHint"), 1, "the hint is in the empty editor")
            }

            rig.text.text = "Rina"
            try await rig.scrollText(on: "AAAA")
            XCTAssertTrue(rig.scope.banner(for: .control).showsNotice)
            await check("notice: the board scrolls text")
            try await self.flipTheSwitch(check)

            try await self.changeTheBoards(rig, page: .control, check)
        }
    }

    func testSpeakPageKeepsItsLayout() async throws {
        try await forEveryLayout(named: "speak", page: { AnyView(LipSyncView()) }) { rig, check in
            try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
            rig.scope.refresh()
            XCTAssertTrue(rig.scope.banner(for: .lipSync).showsNotice)
            await check("notice: the board shows a face")
            XCTAssertTrue(try XCTUnwrap(self.sourcePicker()).isEnabled)
            try await self.flipTheSwitch(check)

            try await self.changeTheBoards(rig, page: .lipSync, check)
        }
    }

    func testLivePageKeepsItsLayout() async throws {
        try await forEveryLayout(named: "live", page: { AnyView(PerformanceTabView()) }) { rig, check in
            try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
            rig.scope.refresh()
            XCTAssertTrue(rig.scope.banner(for: .performance).showsNotice)
            await check("notice: the board shows a face")
            XCTAssertTrue(try XCTUnwrap(self.sourcePicker()).isEnabled)
            try await self.flipTheSwitch(check)

            try await self.changeTheBoards(rig, page: .performance, check)
        }
    }

    func testTextPageWithOneBoardKeepsItsLayout() async throws {
        try await forEveryLayout(named: "text", page: { AnyView(ScrollTextView()) }) { rig, check in
            rig.text.text = "Rina-chan board"
            await check("a draft text")
            try await rig.scrollText(on: "AAAA")
            await check("scrolling")

            // A single board only: the group preview is another view.
            rig.boards.drop("AAAA")
            rig.scope.refresh()
            await check("disconnected")
            await rig.boards.bringBack("AAAA")
            rig.scope.refresh()
            await check("connected again")
            try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
            rig.scope.refresh()
            await check("the board shows a face")
            try await self.flipTheSwitch(check)

            await rig.boards.connect(Self.longName)
            rig.look(at: Self.longName)
            await check("a board with a longest name")        }
    }

    // MARK: Steps

    private typealias Check = (String) async -> Void

    /// Draft, the board's picture, and back, while the switch can be used.
    private func flipTheSwitch(_ check: Check) async throws {
        let picker = try XCTUnwrap(sourcePicker(), "the 板上 / 草稿 switch is always on the page")
        guard picker.isEnabled else { return }
        for _ in 0..<2 {
            let current = try XCTUnwrap(sourcePicker())
            let showedDraft = BoardStatusProbe.count("previewDraft") > 0
            current.selectedSegmentIndex = current.selectedSegmentIndex == 0 ? 1 : 0
            current.sendActions(for: .valueChanged)
            await check(showedDraft ? "switch: on board" : "switch: draft")
            XCTAssertNotEqual(BoardStatusProbe.count("previewDraft") > 0, showedDraft, "the switch changes the picture")
            XCTAssertNotEqual(BoardStatusProbe.count("previewBoard") > 0, !showedDraft, "the switch changes the picture")
        }
    }

    /// Disconnected, connected again, then a mirrored group whose other board
    /// has a longest name, and that board alone.
    private func changeTheBoards(_ rig: PageRig, page: ContentPage, _ check: Check) async throws {
        rig.boards.drop("AAAA")
        rig.scope.refresh()
        await check("disconnected")
        XCTAssertEqual(sourcePicker()?.isEnabled, false, "no board picture without a board")
        await rig.boards.bringBack("AAAA")
        rig.scope.refresh()
        await check("connected again")

        await rig.boards.connect(Self.longName)
        try await rig.boards.connection(Self.longName).sendManualFrame(ledFrame(7), reason: "test")
        try rig.boards.target([Self.longName, "AAAA"], mode: .mirror)
        rig.scope.refresh()
        await check("a group of two, the first with a longest name")
        try await flipTheSwitch(check)

        rig.boards.selection.target = .single
        rig.look(at: Self.longName)
        await check("the board with the longest name alone")
        try await flipTheSwitch(check)
    }

    // MARK: Mounting and measuring

    /// Runs `steps` on the page at each text size and window layout the
    /// platform has. `check` compares the layout with the one the page
    /// opened with.
    private func forEveryLayout(named name: String, page: @escaping () -> AnyView,
                                steps: (PageRig, Check) async throws -> Void) async throws {
        #if targetEnvironment(macCatalyst)
        // The narrow window's one list, and the wide window's two columns.
        let windows: [(name: String, columnWidth: CGFloat?, size: CGSize?)] = [("narrow", 800, nil), ("wide", 1200, nil)]
        #else
        // The device's own screen, and on a phone the smallest one supported (SE).
        var windows: [(name: String, columnWidth: CGFloat?, size: CGSize?)] = [("device", nil, nil)]
        if UIDevice.current.userInterfaceIdiom == .phone { windows.append(("SE", nil, CGSize(width: 375, height: 667))) }
        #endif
        for typeSize in [DynamicTypeSize.large, .xxxLarge, .accessibility3] {
            for window in windows {
                let context = "\(name), \(typeSize), \(window.name) window"
                let rig = PageRig(defaults: makeIsolatedDefaults())
                self.rig = rig
                await rig.boards.connect("AAAA")
                rig.look(at: "AAAA")
                rig.editor.livePreview = false
                rig.editor.toggle(led: 9, connection: rig.current)
                BoardLayoutProbe.reset()
                BoardStatusProbe.reset()
                #if targetEnvironment(macCatalyst)
                try rig.mount(page().environment(\.dynamicTypeSize, typeSize).environment(\.macWindowWidth, window.columnWidth))
                #else
                try rig.mount(page().environment(\.dynamicTypeSize, typeSize))
                #endif
                if let size = window.size, let host = rig.hostController?.view.window {
                    host.frame = CGRect(origin: .zero, size: size)
                    host.layoutIfNeeded()
                }
                await rig.settle()
                let opened = try XCTUnwrap(layout(), "\(context): the preview is on screen")
                print("N1 \(context) | opened | \(opened)")
                XCTAssertGreaterThan(opened.picture.height, 40, context)
                XCTAssertLessThanOrEqual(opened.picture.maxY, opened.sourceRow.minY + 0.5, context)
                XCTAssertLessThanOrEqual(opened.sourceRow.maxY, opened.status.minY + 0.5, context)
                XCTAssertGreaterThanOrEqual(opened.below, opened.status.maxY - 0.5, context)
                #if !targetEnvironment(macCatalyst)
                if UIDevice.current.userInterfaceIdiom == .phone, let screen = rig.hostController?.view.window?.frame.height {
                    // The picture is as large as its width allows or as the
                    // screen's share allows, whatever is written under it and
                    // at whatever text size: never smaller than the 30% it had.
                    let widthLimited = opened.picture.width / max(LEDBoardPreview.wholeBoardAspectRatio(showBoardImage: true),
                                                                  LEDBoardPreview.wholeBoardAspectRatio(showBoardImage: false))
                    let before = min((screen * 0.30).rounded(), widthLimited)
                    print("N1 \(context) | preview height \(opened.picture.height), was at most \(before) at 30%, screen \(screen)")
                    XCTAssertGreaterThanOrEqual(opened.picture.height, before - 0.5, context)
                    XCTAssertEqual(opened.picture.height, min(PhonePreviewHeight.cap(screenHeight: screen), opened.picture.height),
                                   accuracy: 0.5, "\(context): within the screen's share")
                    // The first row under the preview starts well inside the screen.
                    XCTAssertLessThan(opened.below, screen - 160, "\(context): the first control is on screen")
                }
                #endif

                try await steps(rig) { step in
                    await rig.settle()
                    guard let now = self.layout() else { return XCTFail("\(context), \(step): no preview") }
                    print("N1 \(context) | \(step) | \(now)")
                    XCTAssertTrue(now.matches(opened), "\(context), \(step): opened \(opened), now \(now)")
                }
                rig.unmount()
                await rig.settle()
            }
        }
    }

    private struct PageLayout: CustomStringConvertible {
        var picture: CGRect
        var sourceRow: CGRect
        var status: CGRect
        /// The top of the first row or list under the preview's lines.
        var below: CGFloat

        func matches(_ other: PageLayout) -> Bool {
            func same(_ a: CGRect, _ b: CGRect) -> Bool {
                abs(a.minX - b.minX) <= 0.5 && abs(a.minY - b.minY) <= 0.5
                    && abs(a.width - b.width) <= 0.5 && abs(a.height - b.height) <= 0.5
            }
            guard same(picture, other.picture), same(sourceRow, other.sourceRow), same(status, other.status),
                  abs(below - other.below) <= 0.5 else { return false }
            return true
        }

        var description: String {
            func text(_ rect: CGRect) -> String {
                String(format: "(%.1f, %.1f, %.1f x %.1f)", rect.minX, rect.minY, rect.width, rect.height)
            }
            return "picture \(text(picture)) switch row \(text(sourceRow)) status \(text(status))"
                + String(format: " first below at y %.1f", below)
        }
    }

    private func layout() -> PageLayout? {
        guard let picture = BoardLayoutProbe.frames["previewPicture"],
              let sourceRow = BoardLayoutProbe.frames["previewSourceRow"],
              let status = BoardLayoutProbe.frames["previewStatus"],
              let window = rig.hostController?.view.window else { return nil }
        let bottom = status.maxY
        // What is under the preview's lines in the preview's own column: the
        // next row of the page's list on a phone or a narrow window, the
        // control centre's list in two columns.
        var tops: [CGFloat] = []
        for list in descendants(of: window, as: UICollectionView.self) {
            let frames = [list.convert(list.bounds, to: nil)] + list.visibleCells.map { $0.convert($0.bounds, to: nil) }
            for frame in frames where frame.minX <= picture.midX && frame.maxX >= picture.midX && frame.minY >= bottom - 0.5 {
                tops.append(frame.minY)
            }
        }
        guard let below = tops.min() else { return nil }
        return PageLayout(picture: picture, sourceRow: sourceRow, status: status, below: below)
    }

    private func sourcePicker() -> UISegmentedControl? {
        guard let window = rig.hostController?.view.window,
              let row = BoardLayoutProbe.frames["previewSourceRow"] else { return nil }
        return descendants(of: window, as: UISegmentedControl.self).first {
            row.insetBy(dx: -4, dy: -4).contains($0.convert($0.bounds, to: nil))
        }
    }

    private func descendants<T: UIView>(of view: UIView, as type: T.Type) -> [T] {
        view.subviews.flatMap { subview in
            ((subview as? T).map { [$0] } ?? []) + descendants(of: subview, as: type)
        }
    }
}
