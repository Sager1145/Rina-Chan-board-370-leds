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
            let panes = SettingsColumnMetrics.panes(windowWidth: width, height: 800, dynamicTypeSize: .large)
            XCTAssertEqual(panes.sidebar.width, 280, "sidebar at \(width)")
            XCTAssertEqual(panes.detail.minX, panes.sidebar.maxX)
            XCTAssertEqual(panes.sidebar.width + panes.detail.width, width)
            let again = SettingsColumnMetrics.panes(windowWidth: width, height: 800, dynamicTypeSize: .large)
            XCTAssertEqual(panes.sidebar, again.sidebar)
            XCTAssertEqual(panes.detail, again.detail)
        }
        XCTAssertEqual(SettingsColumnMetrics.panes(windowWidth: 1280, height: 800,
                                                   dynamicTypeSize: .accessibility3).sidebar.width, 360)
    }

    func testMacDetailContentIsCentredAndCapped() {
        var previous: CGFloat = 0
        for width: CGFloat in [724, 800, 900, 1000, 1200, 1500, 2000] {
            let margin = SettingsColumnMetrics.detailMargin(detailWidth: width, isMac: true)
            XCTAssertGreaterThanOrEqual(margin, SettingsColumnMetrics.macMinimumMargin)
            XCTAssertEqual(margin, margin.rounded(), "whole points")
            let content = width - 2 * margin
            XCTAssertLessThanOrEqual(content, SettingsColumnMetrics.macContentMaxWidth + 1)
            // The content never shrinks as the window grows.
            XCTAssertGreaterThanOrEqual(content, previous)
            previous = content
        }
        XCTAssertEqual(SettingsColumnMetrics.detailMargin(detailWidth: 1500, isMac: false), 12)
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
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        BoardStatusProbe.reset()
        let defaults = makeIsolatedDefaults(prefix: "SettingsColumnStabilityTests")
        let sessions = BoardSessionStore(scanner: ConfigBoardScanner(), makeBLETransport: { ConfigBoardBLE() })
        let boards = BoardStore(defaults: defaults)
        defer { sessions.sessions.forEach { $0.connection.disconnect() } }
        let store = SettingsBoardStore(sessions: sessions, boardStore: boards, defaults: defaults)
        let groups = BoardGroupStore(defaults: defaults)
        let coordinator = BoardGroupCoordinator(store: groups, sessions: sessions)
        let selection = BoardSelectionStore(groups: groups, sessions: sessions, boards: boards,
                                            defaults: defaults, lastBoardID: nil)
        let runtimes = BoardRuntimeStore(sessions: sessions, groups: groups, coordinator: coordinator,
                                         isInSyncedAuto: { _ in false })
        let workspace = SettingsWorkspace(initialSelection: .about)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: SettingsView()
            .environment(\.horizontalSizeClass, .regular)
            .frame(width: 1280)
            .environment(selection).environment(runtimes).environment(workspace)
            .environment(store).environment(sessions).environment(sessions.active.connection)
            .environment(boards).environment(groups).environment(coordinator)
            .environment(BootLoaderModel()))
        window.isHidden = true
        window.isHidden = false
        addTeardownBlock { @MainActor in window.isHidden = true }

        await waitUntilTrue("Settings never laid out as two columns", timeout: 10) { workspace.layoutMode == .split }
        await waitUntilTrue("the sidebar never appeared", timeout: 10) { Self.sidebar(in: window) != nil }
        workspace.selection = .application
        try await Task.sleep(for: .milliseconds(500))
        let sidebar = try XCTUnwrap(Self.sidebar(in: window))
        XCTAssertEqual(BoardStatusProbe.count("settingsDetailColumn"), 1)
        XCTAssertEqual(BoardStatusProbe.count("settingsSidebarColumn"), 1)
        BoardStatusProbe.reset()
        let sidebarFrame = sidebar.convert(sidebar.bounds, to: window)

        for category in SettingsCategory.allCases where category != .controlCenter {
            workspace.selection = category
            try await Task.sleep(for: .milliseconds(350))
            XCTAssertTrue(Self.sidebar(in: window) === sidebar, "sidebar re-created for \(category)")
            XCTAssertEqual(sidebar.convert(sidebar.bounds, to: window), sidebarFrame, "sidebar moved for \(category)")
            XCTAssertEqual(BoardStatusProbe.appearanceCount("settingsDetailColumn"), 0,
                           "the detail column was re-created for \(category)")
            XCTAssertEqual(BoardStatusProbe.appearanceCount("settingsSidebarColumn"), 0,
                           "the sidebar was re-created for \(category)")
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
