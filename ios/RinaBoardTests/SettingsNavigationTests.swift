import XCTest
import SwiftUI
import RinaCore
@testable import RinaBoard

/// The Settings layout rule and the route that must survive it.
@MainActor
final class SettingsNavigationTests: XCTestCase {
    func testExpandedDuoKeepsSettingsSplitAcrossRepeatedRotations() {
        var mode: SettingsLayoutMode? = nil
        for width: CGFloat in [950, 668, 950, 668, 950] {
            mode = SettingsLayoutPolicy.resolve(width: width, horizontalSizeClass: .compact,
                                                dynamicTypeSize: .large, previous: mode,
                                                duoWorkspace: true)
            XCTAssertEqual(mode, .split)
        }
        XCTAssertEqual(SettingsLayoutPolicy.resolve(width: 393, horizontalSizeClass: .compact,
                                                     dynamicTypeSize: .large, previous: mode), .compact)
    }

    private func resolve(_ width: CGFloat,
                         _ previous: SettingsLayoutMode?,
                         sizeClass: UserInterfaceSizeClass? = .regular,
                         typeSize: DynamicTypeSize = .large) -> SettingsLayoutMode {
        SettingsLayoutPolicy.resolve(width: width, horizontalSizeClass: sizeClass,
                                     dynamicTypeSize: typeSize, previous: previous)
    }

    func testFirstLayoutSplitsOnlyFromTheEnterWidth() {
        XCTAssertEqual(resolve(799, nil), .compact)
        XCTAssertEqual(resolve(800, nil), .split)
        XCTAssertEqual(resolve(1180, nil), .split)
    }

    func testHysteresisBandKeepsTheCurrentLayout() {
        // Inside 770..<800 the answer depends only on where it came from.
        for width: CGFloat in [770, 785, 799] {
            XCTAssertEqual(resolve(width, .split), .split, "width \(width)")
            XCTAssertEqual(resolve(width, .compact), .compact, "width \(width)")
        }
        XCTAssertEqual(resolve(769, .split), .compact)
        XCTAssertEqual(resolve(800, .compact), .split)
    }

    func testDraggingAcrossOneEdgeDoesNotFlapTheLayout() {
        var mode: SettingsLayoutMode? = nil
        var changes = 0
        for width: CGFloat in [840, 790, 775, 799, 771, 798, 780, 840] {
            let next = resolve(width, mode)
            if mode != nil, next != mode { changes += 1 }
            mode = next
        }
        XCTAssertEqual(changes, 0)
    }

    /// A device resting at one of these must land in the same layout
    /// whichever layout it rotated from.
    func testCommonDeviceWidthsDoNotDependOnHistory() {
        for width: CGFloat in [375, 390, 440, 678, 744, 768, 810, 820, 834, 1024, 1133, 1180, 1366] {
            XCTAssertEqual(resolve(width, .split), resolve(width, .compact), "width \(width)")
        }
    }

    func testCompactWidthClassNeverSplits() {
        XCTAssertEqual(resolve(1366, .split, sizeClass: .compact), .compact)
        XCTAssertEqual(resolve(1366, nil, sizeClass: nil), .compact)
        XCTAssertEqual(resolve(0, .split), .compact)
    }

    func testAccessibilityTextNeedsAWiderWindow() {
        XCTAssertEqual(resolve(900, nil, typeSize: .accessibility2), .compact)
        XCTAssertEqual(resolve(1024, nil, typeSize: .accessibility2), .split)
        XCTAssertEqual(resolve(900, .split, typeSize: .accessibility2), .compact)
    }

    func testLaunchArgumentRoutes() {
        XCTAssertEqual(SettingsRoute(launchArgument: "debug"), SettingsRoute(category: .debug))
        XCTAssertEqual(SettingsRoute(launchArgument: "connect"), SettingsRoute(category: .connection))
        // Adding a board is an action of 连接 now: its argument opens that
        // page with the add-board sheet up.
        XCTAssertEqual(SettingsRoute(launchArgument: "add-board"),
                       SettingsRoute(category: .connection, addsBoard: true))
        XCTAssertNil(SettingsRoute(launchArgument: "settings"))
        XCTAssertNil(SettingsRoute(launchArgument: nil))
    }

    func testAddBoardLaunchArgumentOpensConnectionWithTheAddSheet() {
        let workspace = SettingsWorkspace(route: SettingsRoute(launchArgument: "add-board"))
        XCTAssertEqual(workspace.selection, .connection)
        XCTAssertTrue(workspace.isAddingBoard)
        XCTAssertFalse(SettingsWorkspace(route: SettingsRoute(launchArgument: "connect")).isAddingBoard)
        XCTAssertFalse(SettingsWorkspace(route: nil).isAddingBoard)
    }

    func testSavedAddBoardRouteLandsOnConnection() throws {
        // `addBoard` was a category; a route saved then still means adding
        // a board.
        XCTAssertNil(SettingsCategory(rawValue: "addBoard"))
        XCTAssertEqual(SettingsRoute(rawValue: "addBoard"),
                       SettingsRoute(category: .connection, addsBoard: true))
        XCTAssertEqual(SettingsRoute(rawValue: "network"), SettingsRoute(category: .network))
        XCTAssertNil(SettingsRoute(rawValue: "nowhere"))

        let saved = try JSONDecoder().decode([SettingsCategory].self,
                                             from: Data(#"["addBoard","debug"]"#.utf8))
        XCTAssertEqual(saved, [.connection, .debug])
        XCTAssertThrowsError(try JSONDecoder().decode([SettingsCategory].self,
                                                      from: Data(#"["nowhere"]"#.utf8)))
        // Today's routes are written as before.
        XCTAssertEqual(String(decoding: try JSONEncoder().encode([SettingsCategory.connection]),
                              as: UTF8.self), #"["connection"]"#)
    }

    func testLaunchArgumentsKeepTheirPagesUnderTheNewGrouping() {
        // The arguments are older than the grouping: `debug` still opens the
        // debug tools, now one of the pages about a single board.
        XCTAssertEqual(SettingsRoute(launchArgument: "debug")?.category.section, .thisBoard)
        XCTAssertEqual(SettingsRoute(launchArgument: "connect")?.category.section, .boards)
        XCTAssertEqual(SettingsRoute(launchArgument: "add-board")?.category.section, .boards)
    }

    func testCategoriesAreListedByWhatTheyActOn() {
        // All boards, then the pages about one board, then the app's own,
        // then the log, which covers every board and the app.
        let listed = SettingsWorkspace(initialSelection: nil).categories(controlCenterInSettings: false)
        XCTAssertEqual(listed, [.connection, .groups, .board, .network, .debug, .application, .about, .log])
        let grouped = Dictionary(grouping: listed, by: \.section)
        XCTAssertEqual(grouped[.boards], [.connection, .groups])
        XCTAssertEqual(grouped[.thisBoard], [.board, .network, .debug])
        XCTAssertEqual(grouped[.app], [.application, .about])
        XCTAssertEqual(grouped[.diagnostics], [.log])
        // Each group's rows are adjacent, in the order of the groups.
        XCTAssertEqual(listed.map(\.section).reduce(into: [SettingsCategorySection]()) {
            if $0.last != $1 { $0.append($1) }
        }, [.boards, .thisBoard, .app, .diagnostics])
    }

    func testRoutesKeepTheirRawValues() {
        // The raw value is the route and the accessibility identifier; a
        // renamed page keeps both.
        XCTAssertEqual(SettingsCategory.board.rawValue, "board")
        XCTAssertEqual(SettingsCategory.network.rawValue, "network")
        XCTAssertEqual(SettingsCategory.debug.rawValue, "debug")
        XCTAssertEqual(SettingsCategory.log.rawValue, "log")
    }

    func testReturningToTheListKeepsTheLastVisitedPage() {
        let workspace = SettingsWorkspace(initialSelection: nil)
        workspace.selection = .debug
        workspace.selection = nil
        XCTAssertNil(workspace.selection)
        XCTAssertEqual(workspace.lastVisited, .debug)
    }

    func testLayoutChangeLeavesRouteAndDraftsAlone() {
        let workspace = SettingsWorkspace(initialSelection: .connection)
        workspace.apSSID = "RinaBoard-AP"
        workspace.apPassword = "draft"
        workspace.apIP = "10.244.142.9"
        workspace.debugWorkspace = 3
        workspace.layoutMode = .split
        workspace.layoutMode = .compact
        workspace.layoutMode = .split
        XCTAssertEqual(workspace.selection, .connection)
        XCTAssertEqual(workspace.apSSID, "RinaBoard-AP")
        XCTAssertEqual(workspace.apPassword, "draft")
        XCTAssertEqual(workspace.apIP, "10.244.142.9")
        XCTAssertEqual(workspace.debugWorkspace, 3)
    }

    func testControlCenterEntryStaysWhileOpen() {
        let workspace = SettingsWorkspace(initialSelection: nil)
        XCTAssertFalse(workspace.categories(controlCenterInSettings: false).contains(.controlCenter))
        XCTAssertTrue(workspace.categories(controlCenterInSettings: true).contains(.controlCenter))
        workspace.selection = .controlCenter
        XCTAssertTrue(workspace.categories(controlCenterInSettings: false).contains(.controlCenter))
    }

    func testOpenGroupEditorSurvivesLayoutChangeButNotAnotherCategory() {
        let workspace = SettingsWorkspace(initialSelection: .groups)
        let id = UUID()
        workspace.editingGroupID = id

        workspace.layoutMode = .split
        workspace.layoutMode = .compact
        workspace.selection = .groups
        XCTAssertEqual(workspace.editingGroupID, id)

        workspace.selection = .about
        XCTAssertNil(workspace.editingGroupID)
    }

    // Beside the page the category list is a narrow column, never half the
    // window; a Duo workspace keeps the halves its fold decides.
    func testSplitLayoutGivesTheCategoryListANarrowColumn() throws {
        let width = try XCTUnwrap(SettingsLayoutPolicy.sidebarWidth(dynamicTypeSize: .large, duoWorkspace: false))
        XCTAssertTrue((260...300).contains(width))
        let large = try XCTUnwrap(SettingsLayoutPolicy.sidebarWidth(dynamicTypeSize: .accessibility3,
                                                                    duoWorkspace: false))
        XCTAssertGreaterThan(large, width)
        XCTAssertNil(SettingsLayoutPolicy.sidebarWidth(dynamicTypeSize: .large, duoWorkspace: true))

        let size = CGSize(width: 1200, height: 800)
        let narrow = SettingsColumnPlacement(size: size, division: nil, sidebarWidth: width).panes
        XCTAssertEqual(narrow, [CGRect(x: 0, y: 0, width: width, height: 800),
                                CGRect(x: width, y: 0, width: 1200 - width, height: 800)])
        // Too little room: the list takes at most half.
        let tight = SettingsColumnPlacement(size: CGSize(width: 400, height: 800), division: nil,
                                            sidebarWidth: width).panes
        XCTAssertEqual(tight.map(\.width), [200, 200])
        // No fixed width is the equal halves of the other tabs.
        XCTAssertEqual(SettingsColumnPlacement(size: size, division: nil).panes.map(\.width), [600, 600])
        // An active fold places the columns, whatever width was asked for.
        let fold = CGRect(x: 590, y: 0, width: 20, height: 800)
        XCTAssertEqual(SettingsColumnPlacement(size: size, division: fold, sidebarWidth: width).panes,
                       SettingsColumnPlacement(size: size, division: fold).panes)
    }

    // The narrow column leaves the picker row about 224 pt. A caption and a
    // board name that do not fit side by side stack, so the name keeps the
    // row's width instead of being cut to a few letters; a pair that fits
    // stays on one line.
    @MainActor
    func testConfigBoardPickerRowStacksWhenTheNameWouldBeSqueezed() {
        func height(_ title: String, _ name: String, width: CGFloat) -> CGFloat {
            let label = SettingsBoardPickerLabel(title: title, boardName: name,
                                                 systemImage: "rectangle.badge.checkmark")
                .dynamicTypeSize(.large)
            return UIHostingController(rootView: label)
                .sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
        }
        let oneLine = height("設定するボード", "RinaChanBoard-A1B2", width: 600)
        XCTAssertGreaterThan(height("設定するボード", "RinaChanBoard-A1B2", width: 224), oneLine)
        XCTAssertGreaterThan(height("正在设置", "RinaChanBoard-A1B2", width: 224), oneLine)
        XCTAssertEqual(height("正在设置", "面板 D", width: 224), oneLine, accuracy: 0.5)
        // A name wider than the row wraps rather than losing its middle.
        XCTAssertGreaterThan(height("正在设置", "RinaChanBoard-A1B2-Stage-Left-Spare", width: 224),
                             height("設定するボード", "RinaChanBoard-A1B2", width: 224))
    }

    // Each confirmation says which board it reaches; a missing translation
    // would show the Simplified Chinese title.
    func testConfirmationTitlesNameTheBoardInEveryLanguage() throws {
        let keys = [
            "重启「%@」？", "清空「%@」的用户表情？", "恢复「%@」的默认名称？", "让「%@」忘记家庭 Wi-Fi？",
            "向「%@」发送全亮图案？", "重置「%@」的最低电压？", "重置「%@」的最高电压？", "向「%@」发送此指令？",
        ]
        for language in ["en", "ja", "zh-Hant"] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
            let bundle = try XCTUnwrap(Bundle(path: path))
            for key in keys {
                let value = bundle.localizedString(forKey: key, value: nil, table: nil)
                XCTAssertNotEqual(value, key, "\(key) \(language)")
                XCTAssertTrue(value.contains("%@"), "\(key) \(language)")
            }
        }
    }

    func testSwitchingBoardDropsItsDraftsAndConfirmations() {
        let workspace = SettingsWorkspace(initialSelection: .board)
        let boardA = BoardConnection()
        let boardB = BoardConnection()
        workspace.boardChanged(to: boardA)
        workspace.apSSID = "A-net"
        workspace.apIP = "10.244.142.9"
        workspace.apIPStatus = "saved"
        let saveID = UUID()
        workspace.apIPSaveID = saveID
        workspace.bluetoothFilter = "rina"
        workspace.confirmBoardReboot = true
        workspace.confirmBoardClearFaces = true
        workspace.confirmBoardRestoreName = true
        workspace.confirmForgetNetwork = true
        workspace.confirmDebugAllOn = true
        workspace.confirmDebugMonitorSend = true
        workspace.boardMaintenanceStatus = "cleared A"
        workspace.boardMaintenanceError = "A failed"

        // Re-announcing the same board (a page rebuilt by a resize) keeps all.
        workspace.boardChanged(to: boardA)
        XCTAssertEqual(workspace.apSSID, "A-net")
        XCTAssertEqual(workspace.apIP, "10.244.142.9")
        XCTAssertEqual(workspace.apIPStatus, "saved")
        XCTAssertEqual(workspace.apIPSaveID, saveID)
        XCTAssertTrue(workspace.confirmBoardReboot)
        XCTAssertTrue(workspace.confirmBoardClearFaces)

        workspace.boardChanged(to: boardB)
        XCTAssertEqual(workspace.apSSID, "")
        XCTAssertEqual(workspace.apIP, "")
        XCTAssertNil(workspace.apIPStatus)
        XCTAssertNil(workspace.apIPSaveID)
        XCTAssertFalse(workspace.confirmBoardReboot)
        // A dialog names the board it was opened for: none may stay up to
        // be confirmed against another.
        XCTAssertFalse(workspace.confirmBoardClearFaces)
        XCTAssertFalse(workspace.confirmBoardRestoreName)
        XCTAssertFalse(workspace.confirmForgetNetwork)
        XCTAssertFalse(workspace.confirmDebugAllOn)
        XCTAssertFalse(workspace.confirmDebugMonitorSend)
        XCTAssertNil(workspace.boardMaintenanceStatus)
        XCTAssertNil(workspace.boardMaintenanceError)
        // Not tied to a board.
        XCTAssertEqual(workspace.bluetoothFilter, "rina")
    }

    // 璃奈板信息 has no log, so each way a clear can end must reach the page.
    func testClearingUserFacesAlwaysReportsHowItEnded() async {
        let workspace = SettingsWorkspace(initialSelection: .board)
        var sent = 0

        await workspace.clearBoardUserFaces(boardName: "A") {
            XCTAssertTrue(workspace.isClearingBoardFaces)
            XCTAssertNotNil(workspace.boardMaintenanceStatus)
            sent += 1
            return FaceOpReply(ok: true, gen: 7, count: 12)
        }
        XCTAssertEqual(sent, 1)
        XCTAssertFalse(workspace.isClearingBoardFaces)
        XCTAssertNil(workspace.boardMaintenanceError)
        let status = workspace.boardMaintenanceStatus
        XCTAssertEqual(status?.contains("A"), true)
        XCTAssertEqual(status?.contains("12"), true)

        struct Timeout: Error {}
        let failures: [@MainActor () async throws -> FaceOpReply] = [
            { FaceOpReply(ok: false) },
            { throw Timeout() },
            { throw CancellationError() },
        ]
        for send in failures {
            workspace.boardMaintenanceError = nil
            await workspace.clearBoardUserFaces(boardName: "A", send: send)
            XCTAssertEqual(workspace.boardMaintenanceError?.contains("A"), true)
            // A stale "cleared" or "clearing" must not sit beside the failure.
            XCTAssertNil(workspace.boardMaintenanceStatus)
            XCTAssertFalse(workspace.isClearingBoardFaces)
        }
    }

    // The config board is independent of the scope, so it can be a member of
    // the stitched group that is scrolling. A settings action that takes its
    // output waits for a confirmation that names what it will stop.
    func testTakingABusyConfigBoardsOutputAsksFirst() {
        let workspace = SettingsWorkspace(initialSelection: .debug)
        var ran = 0
        let busy: [OutputArbitration.BoardMode] = [
            .stitched(slot: 0, phase: .playing), .textScroll, .syncedText, .observedTimeline,
            .auto, .liveStream, .lipSync, .performance, .video,
        ]
        for mode in busy {
            workspace.takeOutput(boardName: "B", mode: mode) { ran += 1 }
            XCTAssertEqual(ran, 0, "\(mode) must wait")
            XCTAssertEqual(workspace.pendingTakeover?.boardName, "B")
            XCTAssertEqual(workspace.pendingTakeover?.activity, ModeSwitchText.activity(mode))
            workspace.cancelTakeover()
            XCTAssertNil(workspace.pendingTakeover)
            XCTAssertEqual(ran, 0, "cancel leaves the board alone")
        }

        workspace.takeOutput(boardName: "B", mode: .stitched(slot: 1, phase: .playing)) { ran += 1 }
        workspace.confirmTakeover()
        XCTAssertEqual(ran, 1)
        XCTAssertNil(workspace.pendingTakeover)
    }

    func testTakingAnIdleConfigBoardsOutputDoesNotAsk() {
        let workspace = SettingsWorkspace(initialSelection: .debug)
        var ran = 0
        for mode: OutputArbitration.BoardMode in [.idle, .manualFace, .debug, .unknown, .offline] {
            workspace.takeOutput(boardName: "B", mode: mode) { ran += 1 }
            XCTAssertNil(workspace.pendingTakeover)
        }
        XCTAssertEqual(ran, 5)
    }

    // The counters on 调试工具 say they only count what that page started.
    func testClearingUserFacesIsNotCountedAsADebugCommand() async {
        let workspace = SettingsWorkspace(initialSelection: .board)
        struct Timeout: Error {}
        await workspace.clearBoardUserFaces(boardName: "A") { throw Timeout() }
        XCTAssertEqual(workspace.debug.commandAttempts, 0)
        XCTAssertEqual(workspace.debug.commandFailures, 0)
    }

    func testConnectionErrorAlertsOnlyOnThePageThatActed() {
        let workspace = SettingsWorkspace(initialSelection: .connection)
        workspace.connection.lastErrorMessage = "boom"
        // An error no page claimed belongs to 连接.
        XCTAssertEqual(workspace.connectionError(for: .connection).wrappedValue, "boom")
        XCTAssertNil(workspace.connectionError(for: .network).wrappedValue)

        workspace.markConnectionAction(from: .network)
        XCTAssertEqual(workspace.connectionError(for: .network).wrappedValue, "boom")
        XCTAssertNil(workspace.connectionError(for: .connection).wrappedValue)

        workspace.connectionError(for: .network).wrappedValue = nil
        XCTAssertNil(workspace.connection.lastErrorMessage)
    }

    func testAddBoardSheetShowsConnectionErrorsWhileItIsUp() {
        // A page under a sheet cannot alert, so the sheet takes every error,
        // a page's included.
        let workspace = SettingsWorkspace(initialSelection: .network)
        XCTAssertNil(workspace.addBoardConnectionError.wrappedValue)
        workspace.markConnectionAction(from: .network)
        workspace.isAddingBoard = true
        workspace.connection.lastErrorMessage = "boom"
        XCTAssertEqual(workspace.addBoardConnectionError.wrappedValue, "boom")
        XCTAssertNil(workspace.connectionError(for: .connection).wrappedValue)
        XCTAssertNil(workspace.connectionError(for: .network).wrappedValue)
        XCTAssertNil(workspace.closedAddBoardConnectionError.wrappedValue)

        // Closed, the page's error is the page's again.
        workspace.isAddingBoard = false
        XCTAssertNil(workspace.addBoardConnectionError.wrappedValue)
        XCTAssertEqual(workspace.connectionError(for: .network).wrappedValue, "boom")
        XCTAssertNil(workspace.closedAddBoardConnectionError.wrappedValue)

        workspace.isAddingBoard = true
        workspace.addBoardConnectionError.wrappedValue = nil
        XCTAssertNil(workspace.connection.lastErrorMessage)
    }

    func testErrorFromAClosedAddBoardSheetIsShownAtOnceAndNotLeftForAPage() {
        // The sheet opens over any page (the config board picker offers it),
        // and a dial started in it can fail after 完成. No page may keep
        // that error back until it is next opened: Settings alerts it itself.
        for page in [SettingsCategory.network, .connection, .debug, nil] {
            let workspace = SettingsWorkspace(initialSelection: page)
            workspace.isAddingBoard = true
            workspace.markAddBoardAction()
            workspace.isAddingBoard = false
            workspace.connection.lastErrorMessage = "boom"

            XCTAssertEqual(workspace.closedAddBoardConnectionError.wrappedValue, "boom", "\(String(describing: page))")
            for alerting in SettingsCategory.allCases {
                XCTAssertNil(workspace.connectionError(for: alerting).wrappedValue, "\(alerting)")
            }
            XCTAssertNil(workspace.addBoardConnectionError.wrappedValue)

            workspace.closedAddBoardConnectionError.wrappedValue = nil
            XCTAssertNil(workspace.connection.lastErrorMessage)
        }

        // A page's later action takes the attribution back.
        let workspace = SettingsWorkspace(initialSelection: .network)
        workspace.markAddBoardAction()
        workspace.markConnectionAction(from: .network)
        workspace.connection.lastErrorMessage = "boom"
        XCTAssertNil(workspace.closedAddBoardConnectionError.wrappedValue)
        XCTAssertEqual(workspace.connectionError(for: .network).wrappedValue, "boom")
    }

    func testEveryCategoryGroupExceptTheControlCenterLinkHasAHeading() {
        // The Control Center link stands alone at the top; every other group
        // is told apart by its heading, not by a gap alone.
        for section in SettingsCategorySection.allCases {
            XCTAssertEqual(section.title == nil, section == .controlCenter, "\(section)")
        }
    }

    func testNoGroupHeadingRepeatsARowBelowIt() {
        // A heading reading the same as a row under it is one more row that
        // cannot be tapped, and VoiceOver reads the name twice.
        for category in SettingsCategory.allCases {
            XCTAssertNotEqual(category.section.title, category.title, "\(category)")
        }
    }

    func testAppGroupHeadingIsTranslatedInEveryLanguage() throws {
        // The heading has its own catalog key, so a missing translation would
        // show the key itself.
        let key = "settingsSection.app"
        XCTAssertEqual(SettingsCategorySection.app.title, LocalizedStringKey(key))
        let expected = ["zh-Hans": "应用", "zh-Hant": "應用程式", "ja": "アプリ", "en": "App"]
        for (language, heading) in expected {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
            let bundle = try XCTUnwrap(Bundle(path: path))
            XCTAssertEqual(bundle.localizedString(forKey: key, value: nil, table: nil), heading, language)
        }
    }

    func testRenamedPagesAndTheirGroupAreTranslatedInEveryLanguage() throws {
        XCTAssertEqual(SettingsCategorySection.thisBoard.title, LocalizedStringKey("此璃奈板"))
        XCTAssertEqual(SettingsCategory.board.title, LocalizedStringKey("璃奈板信息"))
        XCTAssertEqual(SettingsCategory.network.title, LocalizedStringKey("连接方式与网络"))
        XCTAssertEqual(SettingsCategory.debug.title, LocalizedStringKey("调试工具"))
        // An untranslated key would show in Simplified Chinese.
        let expected = [
            "此璃奈板": ["en": "This Board", "ja": "この璃奈ボード", "zh-Hant": "此璃奈板"],
            "璃奈板信息": ["en": "Board Info", "ja": "璃奈ボードの情報", "zh-Hant": "璃奈板資訊"],
            "连接方式与网络": ["en": "Connection & Network", "ja": "接続方法とネットワーク", "zh-Hant": "連線方式與網路"],
            "调试工具": ["en": "Debug Tools", "ja": "デバッグツール", "zh-Hant": "除錯工具"],
        ]
        for (key, translations) in expected {
            for (language, title) in translations {
                let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
                let bundle = try XCTUnwrap(Bundle(path: path))
                XCTAssertEqual(bundle.localizedString(forKey: key, value: nil, table: nil), title, "\(key) \(language)")
            }
        }
    }

    func testLogPageAndItsGroupAreTranslatedInEveryLanguage() throws {
        XCTAssertEqual(SettingsCategorySection.diagnostics.title, LocalizedStringKey("诊断"))
        XCTAssertEqual(SettingsCategory.log.title, LocalizedStringKey("日志"))
        let expected = [
            "诊断": ["en": "Diagnostics", "ja": "診断", "zh-Hant": "診斷"],
            "日志": ["en": "Logs", "ja": "ログ", "zh-Hant": "記錄"],
        ]
        for (key, translations) in expected {
            for (language, title) in translations {
                let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
                let bundle = try XCTUnwrap(Bundle(path: path))
                XCTAssertEqual(bundle.localizedString(forKey: key, value: nil, table: nil), title, "\(key) \(language)")
            }
        }
    }

    /// S4: the reboot dialog may not say the other boards are unaffected
    /// while the config board plays in a stitch.
    func testTheRebootDialogKnowsAPlayingStitchMember() {
        XCTAssertTrue(SettingsWorkspace.isPlayingStitchMember(.stitched(slot: 1, phase: .playing)))
        XCTAssertTrue(SettingsWorkspace.isPlayingStitchMember(.stitched(slot: 0, phase: .paused)))
        XCTAssertFalse(SettingsWorkspace.isPlayingStitchMember(.stitched(slot: 0, phase: .standby)))
        XCTAssertFalse(SettingsWorkspace.isPlayingStitchMember(.textScroll))
        XCTAssertFalse(SettingsWorkspace.isPlayingStitchMember(.idle))
    }

    /// S4, rows 15 and 16: a disconnect, a change of link or a Wi-Fi change
    /// on a board that plays in a stitch waits for the user, and says which
    /// stitch it takes the board out of. Cancelling leaves the link alone.
    func testBreakingAPlayingStitchMembersLinkAsksFirst() {
        let workspace = SettingsWorkspace(initialSelection: .connection)
        let group = BoardGroup(name: "舞台拼接", mode: .stitched)
        let member = SettingsWorkspace.stitchedMembership(
            mode: .stitched(slot: 1, phase: .playing), playingGroupID: group.id, groups: [group])
        XCTAssertEqual(member, SettingsWorkspace.StitchedMembership(groupName: "舞台拼接"))

        var ran = 0
        for action: SettingsWorkspace.StitchBreakingAction in [.disconnect, .switchLink, .changeWiFi] {
            workspace.breakingStitch(action, boardName: "B", membership: member) { ran += 1 }
            XCTAssertEqual(ran, 0, "\(action) must wait")
            XCTAssertEqual(workspace.pendingStitchBreak?.boardName, "B")
            XCTAssertEqual(workspace.pendingStitchBreak?.groupName, "舞台拼接")
            XCTAssertEqual(workspace.pendingStitchBreak?.action, action)
            workspace.cancelStitchBreak()
            XCTAssertNil(workspace.pendingStitchBreak)
            XCTAssertEqual(ran, 0, "cancel leaves the link alone")
        }
        workspace.breakingStitch(.disconnect, boardName: "B", membership: member) { ran += 1 }
        workspace.confirmStitchBreak()
        XCTAssertEqual(ran, 1)
        XCTAssertNil(workspace.pendingStitchBreak)
    }

    /// The Wi-Fi join is asked from inside the password sheet that started
    /// it: the sheet stays up with its password, so cancelling loses nothing,
    /// and no page dialog is raised under a sheet.
    func testAJoinAskedAboutAStitchIsShownByTheSheetAndKeepsThePassword() {
        let workspace = SettingsWorkspace(initialSelection: .network)
        let network = WifiNetwork(ssid: "Home", rssi: -50, secure: true)
        workspace.passwordInput = "secret"
        workspace.networkForPassword = network
        var joined: [(String, String)] = []

        let member = SettingsWorkspace.StitchedMembership(groupName: "舞台拼接")
        workspace.joinNetwork(network, boardName: "B", membership: member) { joined.append(($0, $1)) }
        XCTAssertTrue(joined.isEmpty, "the join waits")
        XCTAssertNil(workspace.pendingStitchBreak(shownBy: .page), "nothing is raised under the sheet")
        XCTAssertEqual(workspace.pendingStitchBreak(shownBy: .sheet)?.action, .changeWiFi)
        XCTAssertEqual(workspace.networkForPassword, network, "the sheet stays up")
        XCTAssertEqual(workspace.passwordInput, "secret")

        workspace.cancelStitchBreak()
        XCTAssertEqual(workspace.networkForPassword, network)
        XCTAssertEqual(workspace.passwordInput, "secret", "cancelling keeps what was typed")
        XCTAssertTrue(joined.isEmpty)

        workspace.joinNetwork(network, boardName: "B", membership: member) { joined.append(($0, $1)) }
        workspace.confirmStitchBreak()
        XCTAssertEqual(joined.count, 1)
        XCTAssertEqual(joined.first?.0, "Home")
        XCTAssertEqual(joined.first?.1, "secret")
        XCTAssertNil(workspace.networkForPassword)
        XCTAssertEqual(workspace.passwordInput, "")
    }

    func testAJoinOutsideAStitchDismissesTheSheetAndJoinsAtOnce() {
        let workspace = SettingsWorkspace(initialSelection: .network)
        let network = WifiNetwork(ssid: "Home", rssi: -50, secure: true)
        workspace.passwordInput = "secret"
        workspace.networkForPassword = network
        var joined = 0
        workspace.joinNetwork(network, boardName: "B", membership: nil) { _, _ in joined += 1 }
        XCTAssertEqual(joined, 1)
        XCTAssertNil(workspace.pendingStitchBreak)
        XCTAssertNil(workspace.networkForPassword)
        XCTAssertEqual(workspace.passwordInput, "")
    }

    func testBreakingTheLinkOfABoardOutsideAStitchDoesNotAsk() {
        let workspace = SettingsWorkspace(initialSelection: .connection)
        var ran = 0
        let others: [OutputArbitration.BoardMode] = [
            .idle, .manualFace, .textScroll, .syncedText, .auto, .video, .offline, .unknown,
            .stitched(slot: 0, phase: .standby),
        ]
        for mode in others {
            let membership = SettingsWorkspace.stitchedMembership(mode: mode, playingGroupID: UUID(), groups: [])
            XCTAssertNil(membership, "\(mode)")
            workspace.breakingStitch(.disconnect, boardName: "B", membership: membership) { ran += 1 }
            XCTAssertNil(workspace.pendingStitchBreak)
        }
        XCTAssertEqual(ran, others.count)
    }

    /// A member held paused is still a slot of the picture.
    func testAPausedStitchMemberIsAskedAboutToo() {
        let member = SettingsWorkspace.stitchedMembership(
            mode: .stitched(slot: 0, phase: .paused), playingGroupID: nil, groups: [])
        XCTAssertEqual(member, SettingsWorkspace.StitchedMembership(groupName: nil))
    }

    /// The takeover dialog says a stitch member's picture loses a slot, not
    /// that the other boards are unaffected.
    func testTheTakeoverDialogKnowsAStitchMember() {
        let workspace = SettingsWorkspace(initialSelection: .debug)
        workspace.takeOutput(boardName: "B", mode: .stitched(slot: 0, phase: .playing)) {}
        XCTAssertEqual(workspace.pendingTakeover?.leavesStitch, true)
        workspace.cancelTakeover()
        workspace.takeOutput(boardName: "B", mode: .textScroll) {}
        XCTAssertEqual(workspace.pendingTakeover?.leavesStitch, false)
    }
}
