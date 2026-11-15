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
        func panes(_ width: CGFloat, _ sidebar: CGFloat) -> [CGRect] {
            SettingsColumnPlacement(size: CGSize(width: width, height: 800), division: nil,
                                    sidebarWidth: sidebar).panes
        }
        for width: CGFloat in [1004, 1024, 1100, 1280, 1440, 1728, 2560] {
            let p = panes(width, 280)
            XCTAssertEqual(p[0].width, 280, "sidebar at \(width)")
            XCTAssertEqual(p[1].minX, p[0].maxX)
            XCTAssertEqual(p[0].width + p[1].width, width)
            XCTAssertEqual(p, panes(width, 280))
        }
        XCTAssertEqual(panes(1280, SettingsLayoutPolicy.sidebarWidth(dynamicTypeSize: .accessibility3,
                                                                     duoWorkspace: false) ?? 280)[0].width, 360)
        XCTAssertEqual(panes(500, 360)[0].width, 250, "never more than half")
    }

    func testMacMarginsClearTheLegacyScroller() {
        let legacyScroller: CGFloat = 15
        XCTAssertGreaterThan(SettingsColumnMetrics.scrollerGutter, legacyScroller)
        XCTAssertGreaterThan(SettingsColumnMetrics.macMinimumMargin, legacyScroller)
        for width: CGFloat in [724, 1000, 2000] {
            for caps in [true, false] {
                XCTAssertGreaterThan(SettingsColumnMetrics.detailMargin(detailWidth: width, isMac: true, capsContent: caps),
                                     legacyScroller)
            }
        }
    }

    func testSplitColumnGutterIsMacOnly() {
        XCTAssertEqual(SettingsColumnMetrics.splitColumnTrailingMargin(isMac: true), SettingsColumnMetrics.scrollerGutter)
        XCTAssertGreaterThan(SettingsColumnMetrics.splitColumnTrailingMargin(isMac: true) ?? 0, 15)
        XCTAssertNil(SettingsColumnMetrics.splitColumnTrailingMargin(isMac: false),
                     "iPad lists keep their own symmetric inset")
    }

    func testMacDetailContentIsCentredAndCapped() {
        var previous: CGFloat = 0
        for width: CGFloat in [724, 800, 900, 1000, 1200, 1500, 2000] {
            let margin = SettingsColumnMetrics.detailMargin(detailWidth: width, isMac: true, capsContent: true)
            XCTAssertGreaterThanOrEqual(margin, SettingsColumnMetrics.macMinimumMargin)
            XCTAssertEqual(margin, margin.rounded(), "whole points")
            let content = width - 2 * margin
            XCTAssertLessThanOrEqual(content, SettingsColumnMetrics.macContentMaxWidth + 1)
            // The content never shrinks as the window grows.
            XCTAssertGreaterThanOrEqual(content, previous)
            previous = content
        }
        XCTAssertEqual(SettingsColumnMetrics.detailMargin(detailWidth: 1500, isMac: false, capsContent: true), 12)
    }

    // The log's one-line rows use the whole column, whatever its width.
    func testLogPageIsNotCappedToTheReadableWidth() {
        for width: CGFloat in [724, 1000, 1448, 2000] {
            XCTAssertEqual(SettingsColumnMetrics.detailMargin(detailWidth: width, isMac: true, capsContent: false),
                           SettingsColumnMetrics.macMinimumMargin, "\(width)")
        }
        XCTAssertFalse(SettingsColumnMetrics.capsContent(.log))
        for category in SettingsCategory.allCases where category != .log {
            XCTAssertTrue(SettingsColumnMetrics.capsContent(category), "\(category)")
        }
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
        window.rootViewController = UIHostingController(rootView: SettingsView()
            .environment(\.horizontalSizeClass, .regular)
            .frame(width: width)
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

        // F3: a group's own page opens in the detail column; the sidebar
        // beside it neither moves nor goes away.
        let group = groups.create(name: "舞台组")
        workspace.selection = .groups
        try await Task.sleep(for: .milliseconds(350))
        BoardStatusProbe.reset()
        workspace.editingGroupID = group.id
        try await Task.sleep(for: .milliseconds(500))
        assertStable("an open group page")
        workspace.editingGroupID = nil
        try await Task.sleep(for: .milliseconds(500))
        assertStable("a closed group page")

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
