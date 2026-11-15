import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// Settings' two columns on a wide window (Mac Catalyst and iPad): the column
/// widths are a pure function of the window width, the columns keep their
/// identity across category changes, and the Mac split does not flip on a
/// one-point resize around its threshold.
@MainActor
final class SettingsColumnStabilityTests: XCTestCase {
    // MARK: Pure width function

    func testColumnWidthsDependOnWindowWidthOnly() {
        for width: CGFloat in [1004, 1024, 1100, 1280, 1440, 1728, 2560] {
            for count in [2, 3] {
                let p = SettingsColumnPlacement(size: CGSize(width: width, height: 800), division: nil,
                                                thirdReveal: count == 3 ? 1 : 0).panes
                XCTAssertEqual(p.count, count)
                XCTAssertEqual(p.map(\.width).max()! - p.map(\.width).min()!, 0, accuracy: 0.001, "equal at \(width)")
                XCTAssertEqual(p[0].width * CGFloat(count), width, accuracy: 0.001)
                XCTAssertEqual(p[1].minX, p[0].maxX)
            }
        }
    }

    func testSplitColumnGutterIsMacOnly() {
        XCTAssertEqual(SettingsColumnMetrics.splitColumnTrailingMargin(isMac: true), SettingsColumnMetrics.scrollerGutter)
        XCTAssertNil(SettingsColumnMetrics.splitColumnTrailingMargin(isMac: false))
    }

    // Between closed and open the first two columns stay equal, so the page
    // never shifts sideways relative to the list while the third grows.
    func testThirdColumnGrowsWithoutUnbalancingTheFirstTwo() {
        for reveal: CGFloat in [0, 0.25, 0.5, 0.75, 1] {
            let p = SettingsColumnPlacement(size: CGSize(width: 1200, height: 800), division: nil,
                                            thirdReveal: reveal).panes
            XCTAssertEqual(p[0].width, p[1].width, accuracy: 0.001)
            XCTAssertEqual(p.map(\.width).reduce(0, +), 1200, accuracy: 0.001)
        }
    }

    func testEveryColumnSharesOneInsetThatClearsTheLegacyScroller() {
        let legacyScroller: CGFloat = 15
        XCTAssertGreaterThan(SettingsColumnMetrics.scrollerGutter, legacyScroller)
        XCTAssertGreaterThan(SettingsColumnMetrics.columnMargin(isMac: true), legacyScroller)
        XCTAssertEqual(SettingsColumnMetrics.columnMargin(isMac: false), 12)
    }

    func testMacSplitHasHysteresisAroundItsThreshold() {
        func resolve(_ width: CGFloat, _ previous: UserInterfaceSizeClass?) -> UserInterfaceSizeClass {
            SettingsColumnMetrics.macSizeClass(forWidth: width, previous: previous)
        }
        XCTAssertEqual(resolve(1024, nil), .regular)
        XCTAssertEqual(resolve(1023, nil), .compact)
        XCTAssertEqual(resolve(1010, .regular), .regular)
        XCTAssertEqual(resolve(1010, .compact), .compact)
        XCTAssertEqual(resolve(1000, .regular), .compact)
        // A sweep up and down flips exactly twice.
        var current: UserInterfaceSizeClass? = nil
        var flips = 0
        for width in Array(stride(from: 990, through: 1040, by: 1)) + Array(stride(from: 1040, through: 990, by: -1)) {
            let next = resolve(CGFloat(width), current)
            if let current, current != next { flips += 1 }
            current = next
        }
        XCTAssertEqual(flips, 2)
    }

    func testOpeningABoardAnimatesOnlyInTheOneColumnLayout() {
        XCTAssertTrue(SettingsColumnMetrics.animatesBoardOpen(layoutIsSplit: false))
        XCTAssertFalse(SettingsColumnMetrics.animatesBoardOpen(layoutIsSplit: true))
    }

    func testEveryCategoryHidesTheDetailBarOnMac() {
        for category in SettingsCategory.allCases {
            XCTAssertTrue(SettingsColumnMetrics.hidesDetailBar(category: category, isDuo: false, isMac: true),
                          "\(category)")
        }
        XCTAssertFalse(SettingsColumnMetrics.hidesDetailBar(category: .groups, isDuo: false, isMac: false))
        XCTAssertTrue(SettingsColumnMetrics.hidesDetailBar(category: .groups, isDuo: true, isMac: false))
        XCTAssertTrue(SettingsColumnMetrics.hidesDetailBar(category: .about, isDuo: false, isMac: false))
    }

    // The sidebar's picker row is as tall for a short name as for a long one.
    func testFixedPickerRowHasOneHeightForEveryBoardName() {
        func height(_ name: String) -> CGFloat {
            UIHostingController(rootView: SettingsBoardPickerLabel(
                title: "正在设置", boardName: name, systemImage: "rectangle.badge.checkmark", fixedHeight: true)
                .dynamicTypeSize(.large))
                .sizeThatFits(in: CGSize(width: 224, height: CGFloat.greatestFiniteMagnitude)).height
        }
        let short = height("面板 D")
        XCTAssertEqual(height("RinaChanBoard-A1B2"), short, accuracy: 0.5)
        XCTAssertEqual(height("RinaChanBoard-A1B2-Stage-Left-Spare"), short, accuracy: 0.5)
    }

    // MARK: Hosted columns

    func testColumnsKeepTheirFramesAndIdentityAcrossCategories() async throws {
        for width: CGFloat in [1024, 1280, 1728] {
            try await checkColumns(atWidth: width)
        }
    }

    private func checkColumns(atWidth width: CGFloat) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        BoardStatusProbe.reset()
        let defaults = makeIsolatedDefaults(prefix: "SettingsColumnStabilityTests")
        let sessions = BoardSessionStore(scanner: ConfigBoardScanner(), makeBLETransport: { ConfigBoardBLE() })
        let boards = BoardStore(defaults: defaults)
        boards.upsert(KnownBoard(id: "a.local", name: "A", preferredTransport: "wifi", lastHost: "a.local"))
        boards.upsert(KnownBoard(id: "b.local", name: "B", preferredTransport: "wifi", lastHost: "b.local"))
        let sessionB = sessions.session(for: "b.local", name: "B")
        defer { sessions.sessions.forEach { $0.connection.disconnect() } }
        let store = SettingsBoardStore(sessions: sessions, boardStore: boards, defaults: defaults)
        let groups = BoardGroupStore(defaults: defaults)
        let coordinator = BoardGroupPlayback(store: groups, sessions: sessions)
        let selection = BoardSelectionStore(groups: groups, sessions: sessions, boards: boards,
                                            defaults: defaults, lastBoardID: nil)
        let runtimes = BoardRuntimeStore(sessions: sessions, groups: groups, coordinator: coordinator,
                                         isInSyncedAuto: { _ in false })
        let workspace = SettingsWorkspace(initialSelection: .about)
        let window = UIWindow(windowScene: scene)
        // As wide as the layout under test, so a scene narrower than the width
        // does not centre (and so shift) the columns.
        window.frame = CGRect(x: 0, y: 0, width: width, height: 800)
        window.rootViewController = UIHostingController(rootView: SettingsView()
            .environment(\.horizontalSizeClass, .regular)
            .frame(width: width, height: 800).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .environment(selection).environment(runtimes).environment(workspace)
            .environment(store).environment(sessions).environment(sessions.active.connection)
            .environment(boards).environment(groups).environment(coordinator)
            .environment(AppRouter()).environment(BootLoaderModel()))
        window.isHidden = true
        window.isHidden = false
        addTeardownBlock { @MainActor in window.isHidden = true }

        await waitUntilTrue("Settings never laid out as two columns at \(width)", timeout: 10) { workspace.layoutMode == .split }
        await waitUntilTrue("the sidebar never appeared", timeout: 10) { Self.sidebar(in: window) != nil }
        workspace.selection = .application
        try await Task.sleep(for: .milliseconds(500))
        let sidebar = try XCTUnwrap(Self.sidebar(in: window))
        XCTAssertEqual(BoardStatusProbe.count("settingsDetailColumn"), 1)
        XCTAssertEqual(BoardStatusProbe.count("settingsSidebarColumn"), 1)
        BoardStatusProbe.reset()
        let sidebarFrame = sidebar.convert(sidebar.bounds, to: window)
        let detailFrame = try XCTUnwrap(Self.detail(in: window, rightOf: sidebarFrame.maxX))
        XCTAssertEqual(detailFrame.minX, sidebarFrame.maxX, accuracy: 1, "\(width)")

        func assertStable(_ what: String) {
            XCTAssertTrue(Self.sidebar(in: window) === sidebar, "sidebar re-created for \(what) at \(width)")
            XCTAssertEqual(sidebar.convert(sidebar.bounds, to: window), sidebarFrame, "sidebar moved for \(what) at \(width)")
            XCTAssertEqual(Self.detail(in: window, rightOf: sidebarFrame.maxX), detailFrame,
                           "detail column moved for \(what) at \(width)")
            XCTAssertEqual(BoardStatusProbe.appearanceCount("settingsDetailColumn"), 0,
                           "the detail column was re-created for \(what) at \(width)")
            XCTAssertEqual(BoardStatusProbe.appearanceCount("settingsSidebarColumn"), 0,
                           "the sidebar was re-created for \(what) at \(width)")
        }

        for category in SettingsCategory.allCases where category != .controlCenter {
            workspace.selection = category
            try await Task.sleep(for: .milliseconds(350))
            assertStable("\(category)")
        }

        // A group's own page is a sub-sub page: it opens a third column only
        // where three columns fit, and then all three are equal; the two
        // columns of a narrower window stay exactly as they were. Closing it
        // restores the original two frames.
        let group = groups.create(name: "舞台组")
        workspace.selection = .groups
        try await Task.sleep(for: .milliseconds(350))
        BoardStatusProbe.reset()
        workspace.editingGroupID = group.id
        try await Task.sleep(for: .milliseconds(1200))
        if SettingsColumnLayout.fitsThreeColumns(width: width) {
            let third = width / 3
            let columns = Self.columnFrames(in: window)
            XCTAssertEqual(columns.count, 3, "three columns at \(width): \(columns)")
            for (index, frame) in columns.prefix(3).enumerated() {
                XCTAssertEqual(frame.minX, third * CGFloat(index), accuracy: 1, "column \(index) at \(width)")
                XCTAssertEqual(frame.width, third, accuracy: 1, "column \(index) width at \(width)")
            }
            try assertColumnsShareOneInset(in: window, width: width)
        } else {
            assertStable("an open group page")
        }
        workspace.editingGroupID = nil
        try await Task.sleep(for: .milliseconds(1200))
        XCTAssertEqual(Self.columnFrames(in: window).count, 2, "back to two columns at \(width)")
        XCTAssertEqual(sidebar.convert(sidebar.bounds, to: window), sidebarFrame, "sidebar after closing at \(width)")
        XCTAssertEqual(Self.detail(in: window, rightOf: sidebarFrame.maxX), detailFrame,
                       "detail after closing at \(width)")

        // Config board and link-state changes never rebuild or move a column.
        workspace.selection = .connection
        try await Task.sleep(for: .milliseconds(350))
        BoardStatusProbe.reset()
        for id in ["a.local", "b.local", "a.local"] {
            store.choose(try XCTUnwrap(store.boards.first { $0.id == id }))
            try await Task.sleep(for: .milliseconds(300))
            assertStable("config board \(id)")
        }
        let connected = await sessionB.connection.connect(using: ConfigBoardWire(host: "b.local"))
        XCTAssertTrue(connected)
        try await Task.sleep(for: .milliseconds(300))
        assertStable("a board going online")
        sessionB.connection.disconnect()
        try await Task.sleep(for: .milliseconds(300))
        assertStable("a board going offline")
    }

    // MARK: Link section rows

    /// iPhone and iPad show a row only when it has something to say; a Mac
    /// keeps one status row so the picker below it does not move.
    func testLinkSectionDrawsNoEmptyRowsOffTheMac() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let defaults = makeIsolatedDefaults(prefix: "SettingsLinkRows")
        let sessions = BoardSessionStore(scanner: ConfigBoardScanner(), makeBLETransport: { ConfigBoardBLE() })
        let boards = BoardStore(defaults: defaults)
        boards.upsert(KnownBoard(id: "b.local", name: "B", preferredTransport: "wifi", lastHost: "b.local"))
        let sessionB = sessions.session(for: "b.local", name: "B")
        defer { sessions.sessions.forEach { $0.connection.disconnect() } }
        let store = SettingsBoardStore(sessions: sessions, boardStore: boards, defaults: defaults)
        let groups = BoardGroupStore(defaults: defaults)
        let coordinator = BoardGroupPlayback(store: groups, sessions: sessions)
        let runtimes = BoardRuntimeStore(sessions: sessions, groups: groups, coordinator: coordinator,
                                         isInSyncedAuto: { _ in false })
        let selection = BoardSelectionStore(groups: groups, sessions: sessions, boards: boards, lastBoardID: nil)
        let workspace = SettingsWorkspace(initialSelection: .network)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: List { BoardLinkSection() }
            .frame(width: 500, height: 800)
            .environment(workspace).environment(store).environment(sessions)
            .environment(boards).environment(groups).environment(coordinator).environment(runtimes)
            .environment(selection))
        window.isHidden = true
        window.isHidden = false
        addTeardownBlock { @MainActor in window.isHidden = true }

        func rows() -> Int {
            var frames = Set<CGRect>()
            func walk(_ view: UIView) {
                // Cells being recycled can overlap: a row is a distinct frame.
                if view is UICollectionViewCell || view is UITableViewCell {
                    frames.insert(view.convert(view.bounds, to: window).integral)
                }
                view.subviews.forEach(walk)
            }
            walk(window)
            return frames.count
        }
        let extra = SettingsColumnMetrics.isMac ? 1 : 0
        // Online: the heading, the board's row, the carrier picker, 断开.
        store.choose(try XCTUnwrap(store.boards.first { $0.id == "b.local" }))
        let connected = await sessionB.connection.connect(using: ConfigBoardWire(host: "b.local"))
        XCTAssertTrue(connected)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(rows(), 4 + extra, "no blank reason or retry row while connected")
        sessionB.connection.disconnect()
        try await Task.sleep(for: .milliseconds(500))
        // Offline and retryable or not, never more than the board row, the
        // optional status row(s), the picker and 连接.
        XCTAssertLessThanOrEqual(rows(), 5 + extra)
    }

    // MARK: Margin and sheets

    /// The detail column's margin is for its own pages: a sheet presented
    /// from inside it lays its list out as it does anywhere else.
    func testTheDetailMarginDoesNotReachASheet() async throws {
        #if targetEnvironment(macCatalyst)
        throw XCTSkip("a Catalyst sheet is not part of the window's view tree; measured on iOS")
        #endif
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        func sheetRowMinX(margin: CGFloat?) async throws -> CGFloat {
            struct Host: View {
                let margin: CGFloat?
                @State private var presented = true
                var body: some View {
                    NavigationStack { Text("page") }
                        .modifier(MarginModifier(margin: margin))
                        .sheet(isPresented: $presented) { List { Text("row") } }
                }
            }
            let window = UIWindow(windowScene: scene)
            window.rootViewController = UIHostingController(rootView: Host(margin: margin))
            window.isHidden = true
            window.isHidden = false
            defer { window.isHidden = true }
            try await Task.sleep(for: .milliseconds(900))
            var xs: [CGFloat] = []
            func walk(_ view: UIView) {
                if view is UICollectionViewCell || view is UITableViewCell {
                    xs.append(view.convert(view.bounds, to: window).minX)
                }
                view.subviews.forEach(walk)
            }
            walk(window)
            return try XCTUnwrap(xs.min(), "the sheet drew no row")
        }
        let plain = try await sheetRowMinX(margin: nil)
        let withMargin = try await sheetRowMinX(margin: 240)
        XCTAssertEqual(withMargin, plain, accuracy: 0.5)
    }

    /// The detail column's list: the scroll view that starts at the sidebar's
    /// trailing edge. Its frame is the column's.
    private static func detail(in window: UIWindow, rightOf edge: CGFloat) -> CGRect? {
        var frames: [CGRect] = []
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.bounds.width > 0 {
                let frame = scroll.convert(scroll.bounds, to: window)
                if frame.minX >= edge - 1 { frames.append(frame) }
            }
            view.subviews.forEach(walk)
        }
        walk(window)
        return frames.min { $0.minX < $1.minX || ($0.minX == $1.minX && $0.width > $1.width) }
    }

    /// The distinct column scroll views, left to right.
    private static func columnFrames(in window: UIWindow) -> [CGRect] {
        var frames: [CGRect] = []
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.bounds.width > 100 {
                let frame = scroll.convert(scroll.bounds, to: window)
                if frame.height > 200,
                   !frames.contains(where: { abs($0.minX - frame.minX) < 1 && abs($0.width - frame.width) < 1 }) {
                    frames.append(frame)
                }
            }
            view.subviews.forEach(walk)
        }
        walk(window)
        return frames.sorted { $0.minX < $1.minX }
    }

    /// The first row's left edge (relative to its column) and width in every
    /// column that has rows: all columns inset their content the same.
    private func assertColumnsShareOneInset(in window: UIWindow, width: CGFloat) throws {
        let columns = Self.columnFrames(in: window)
        var rows: [(inset: CGFloat, width: CGFloat)] = []
        for column in columns {
            var first: CGRect?
            func walk(_ view: UIView) {
                if view is UICollectionViewCell || view is UITableViewCell {
                    let frame = view.convert(view.bounds, to: window)
                    if frame.width > 100, column.contains(CGPoint(x: frame.midX, y: frame.midY)),
                       first == nil || frame.minY < first!.minY { first = frame }
                }
                view.subviews.forEach(walk)
            }
            walk(window)
            if let first { rows.append((first.minX - column.minX, first.width)) }
        }
        XCTAssertGreaterThanOrEqual(rows.count, 2, "rows found in columns at \(width)")
        for row in rows.dropFirst() {
            XCTAssertEqual(row.inset, rows[0].inset, accuracy: 1, "content inset differs between columns at \(width): \(rows)")
            XCTAssertEqual(row.width, rows[0].width, accuracy: 1, "content width differs between columns at \(width): \(rows)")
        }
    }

    /// The category list: the left-most scroll view, which is the only one
    /// that starts at the window's left edge.
    private static func sidebar(in window: UIWindow) -> UIView? {
        var lists: [UIScrollView] = []
        func walk(_ view: UIView) {
            if let scroll = view as? UIScrollView, scroll.bounds.width > 0 { lists.append(scroll) }
            view.subviews.forEach(walk)
        }
        walk(window)
        return lists.min { $0.convert($0.bounds, to: window).minX < $1.convert($1.bounds, to: window).minX }
    }
}

private struct MarginModifier: ViewModifier {
    let margin: CGFloat?
    func body(content: Content) -> some View {
        if let margin {
            content.contentMargins(.horizontal, margin, for: .scrollContent)
                .environment(\.settingsDetailMargin, margin)
        } else {
            content
        }
    }
}
