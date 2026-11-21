import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// The 连接 list's rows (settings revamp step 3): which action a row offers
/// and what it says about its board's link; the "未连接" line of the
/// per-board pages; and the add-board sheet staying up while the Settings
/// layout changes under it.
@MainActor
final class SettingsConnectionRowTests: XCTestCase {
    private var defaults: UserDefaults!
    private var sessions: BoardSessionStore!
    private var boards: BoardStore!

    override func setUp() async throws {
        defaults = makeIsolatedDefaults(prefix: "SettingsConnectionRowTests")
        sessions = BoardSessionStore(scanner: ConfigBoardScanner(), makeBLETransport: { ConfigBoardBLE() })
        boards = BoardStore(defaults: defaults)
    }

    override func tearDown() async throws {
        sessions.sessions.forEach { $0.connection.disconnect() }
    }

    private func link(_ state: BoardConnectionState?, saved: Bool = true, dialling: Bool = false,
                      canRetry: Bool = false, automatic: Bool = true) -> BoardRowLink {
        BoardRowLink(state: state, isSaved: saved, isDiallingSaved: dialling,
                     canRetry: canRetry, isAutomaticReconnectEnabled: automatic)
    }

    // MARK: Row action

    func testSavedBoardNotDialledSinceLaunchOffersConnect() {
        let row = link(nil)
        XCTAssertEqual(row.action, .connect)
        XCTAssertEqual(row.status, .disconnected)
        XCTAssertTrue(row.canConnect)
        XCTAssertFalse(row.canRetry)
        XCTAssertFalse(row.canDisconnect)
    }

    func testOnlineBoardOffersOnlyDisconnect() {
        let row = link(.connected)
        XCTAssertEqual(row.action, .online)
        XCTAssertEqual(row.status, .online)
        XCTAssertFalse(row.canConnect)
        XCTAssertFalse(row.canRetry)
        XCTAssertFalse(row.canStopAutomaticRetry)
        XCTAssertTrue(row.canDisconnect)
    }

    func testDialInFlightShowsProgressAndNothingToTap() {
        // A saved record's connect, before its session has a state.
        let dialling = link(nil, dialling: true)
        XCTAssertEqual(dialling.action, .progress)
        XCTAssertEqual(dialling.status, .connecting)
        XCTAssertFalse(dialling.canConnect)

        let connecting = link(.connecting, canRetry: true)
        XCTAssertEqual(connecting.action, .progress)
        XCTAssertEqual(connecting.status, .connecting)
        XCTAssertFalse(connecting.canConnect)
        // Disconnecting is how a redial is called off.
        XCTAssertTrue(connecting.canDisconnect)

        let reconnecting = link(.reconnecting(attempt: 2), canRetry: true)
        XCTAssertEqual(reconnecting.action, .progress)
        XCTAssertEqual(reconnecting.status, .reconnecting(attempt: 2))
        XCTAssertTrue(reconnecting.canStopAutomaticRetry)
    }

    func testFailedBoardWithACarrierOffersRetryAndKeepsConnectInTheMenu() {
        let row = link(.failed("timeout"), canRetry: true)
        XCTAssertEqual(row.action, .retry)
        XCTAssertEqual(row.status, .failed)
        XCTAssertTrue(row.canConnect)
        XCTAssertTrue(row.canRetry)
        XCTAssertTrue(row.canStopAutomaticRetry)
    }

    func testFailedBoardWithNoCarrierOffersConnect() {
        let row = link(.failed("timeout"))
        XCTAssertEqual(row.action, .connect)
        XCTAssertEqual(row.status, .failed)
    }

    func testBoardWhoseRetriesWereStoppedOffersConnectAndSaysWhy() {
        // 连接 dials the saved record afresh, which is what turns automatic
        // retries back on; 立即重试 stays in the menu.
        let row = link(.disconnected, canRetry: true, automatic: false)
        XCTAssertEqual(row.action, .connect)
        XCTAssertEqual(row.status, .automaticRetryStopped)
        XCTAssertTrue(row.canRetry)
        XCTAssertFalse(row.canStopAutomaticRetry)
    }

    func testUnsavedBoardWithACarrierOffersRetry() {
        // Nothing saved to dial: the carrier it had is the only way back.
        let row = link(.disconnected, saved: false, canRetry: true)
        XCTAssertEqual(row.action, .retry)
        XCTAssertFalse(row.canConnect)
    }

    func testUnsavedBoardWithNoCarrierOffersNothing() {
        let row = link(.disconnected, saved: false)
        XCTAssertEqual(row.action, .none)
        XCTAssertFalse(row.canConnect)
        XCTAssertFalse(row.canRetry)
        XCTAssertFalse(row.canDisconnect)
    }

    func testManualRedialAfterStoppedRetriesReadsAsConnecting() {
        // What is happening now, not why it stopped before: VoiceOver reads
        // this status as the row's value.
        let row = link(.connecting, canRetry: true, automatic: false)
        XCTAssertEqual(row.action, .progress)
        XCTAssertEqual(row.status, .connecting)
    }

    func testEveryOfflineStatusHasItsOwnWording() {
        let statuses: [BoardRowLink.Status] = [
            .online, .connecting, .reconnecting(attempt: 1), .failed, .automaticRetryStopped, .disconnected,
        ]
        XCTAssertEqual(Set(statuses.map(\.label)).count, statuses.count)
        XCTAssertFalse(statuses.contains { $0.label.isEmpty })
    }

    func testRowButtonsNameTheirBoardInEveryLanguage() throws {
        // The VoiceOver labels of the row's 连接 / 重试; an untranslated key
        // would be read in Simplified Chinese.
        let expected = [
            "连接 %@": ["en": "Connect %@", "ja": "%@ に接続", "zh-Hant": "連線 %@"],
            "重试 %@": ["en": "Retry %@", "ja": "%@ を再試行", "zh-Hant": "重試 %@"],
        ]
        for (key, translations) in expected {
            for (language, value) in translations {
                let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
                let bundle = try XCTUnwrap(Bundle(path: path))
                XCTAssertEqual(bundle.localizedString(forKey: key, value: nil, table: nil), value, "\(key) \(language)")
            }
        }
    }

    // MARK: Rows of real sessions

    private func connectBoard(_ host: String, name: String) async -> (session: BoardSession, wire: ConfigBoardWire) {
        boards.upsert(KnownBoard(id: host, name: name, preferredTransport: "wifi", lastHost: host))
        let session = sessions.session(for: host, name: name)
        let wire = ConfigBoardWire(host: host)
        let connected = await session.connection.connect(using: wire)
        XCTAssertTrue(connected)
        return (session, wire)
    }

    private func makeStore() -> SettingsBoardStore {
        SettingsBoardStore(sessions: sessions, boardStore: boards, defaults: defaults)
    }

    func testRowFollowsItsSessionThroughADropAndStoppedRetries() async throws {
        let a = await connectBoard("a.local", name: "A")
        let store = makeStore()
        func row() throws -> BoardRowLink {
            BoardRowLink(try XCTUnwrap(store.boards.first { $0.id == "a.local" }), connectingSavedBoardID: nil)
        }
        XCTAssertEqual(try row().action, .online)

        a.wire.disconnect()
        await waitUntilTrue("the drop was never noticed") { a.session.connection.connectionState != .connected }
        a.session.connection.stopAutomaticReconnect()

        let stopped = try row()
        XCTAssertEqual(stopped.action, .connect)
        XCTAssertEqual(stopped.status, .automaticRetryStopped)
        XCTAssertTrue(stopped.canRetry)
        XCTAssertFalse(stopped.canStopAutomaticRetry)

        // The same record while its connect is in flight.
        XCTAssertEqual(BoardRowLink(try XCTUnwrap(store.boards.first), connectingSavedBoardID: "a.local").action,
                       .progress)
    }

    func testOfflineLineLeadsToTheLinkPageFromEveryOtherPerBoardPage() async throws {
        boards.upsert(KnownBoard(id: "a.local", name: "A", preferredTransport: "wifi", lastHost: "a.local"))
        let store = makeStore()
        store.settle()
        let offline = try XCTUnwrap(store.current)
        XCTAssertEqual(SettingsBoardHeaderSection.offlineBoard(on: .board, current: offline)?.id, "a.local")
        XCTAssertEqual(SettingsBoardHeaderSection.offlineBoard(on: .debug, current: offline)?.id, "a.local")
        // 连接方式与网络 shows the link itself.
        XCTAssertNil(SettingsBoardHeaderSection.offlineBoard(on: .network, current: offline))
        XCTAssertNil(SettingsBoardHeaderSection.offlineBoard(on: .board, current: nil))

        _ = await connectBoard("a.local", name: "A")
        let online = try XCTUnwrap(store.current)
        XCTAssertNil(SettingsBoardHeaderSection.offlineBoard(on: .board, current: online))
        // The line itself stays, so a link change only replaces its text.
        XCTAssertTrue(SettingsBoardHeaderSection.hasLinkLine(on: .board, current: offline))
        XCTAssertTrue(SettingsBoardHeaderSection.hasLinkLine(on: .debug, current: online))
        XCTAssertFalse(SettingsBoardHeaderSection.hasLinkLine(on: .network, current: online))
        XCTAssertFalse(SettingsBoardHeaderSection.hasLinkLine(on: .board, current: nil))
    }

    // MARK: Add-board sheet across the layouts

    func testAddBoardSheetStaysUpWhileTheSettingsLayoutChanges() async throws {
        // The real Settings view in a window, its width driven across the
        // split threshold. A sheet presented from inside a page would be
        // torn down with the page when the layout is rebuilt.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let workspace = SettingsWorkspace(initialSelection: .connection)
        let groups = BoardGroupStore(defaults: defaults)
        let width = SettingsHostWidth(SettingsLayoutPolicy.leaveSplitWidth - 300)
        let coordinator = BoardGroupPlayback(store: groups, sessions: sessions)
        let selection = BoardSelectionStore(groups: groups, sessions: sessions, boards: boards,
                                            defaults: defaults, lastBoardID: nil)
        let runtimes = BoardRuntimeStore(sessions: sessions, groups: groups, coordinator: coordinator,
                                         isInSyncedAuto: { _ in false })
        let host = UIHostingController(rootView: SettingsLayoutHost(width: width)
            .environment(selection)
            .environment(runtimes)
            .environment(workspace)
            .environment(makeStore())
            .environment(sessions)
            .environment(sessions.active.connection)
            .environment(boards)
            .environment(groups)
            .environment(coordinator))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.isHidden = false
        addTeardownBlock { @MainActor in
            workspace.isAddingBoard = false
            window.isHidden = true
        }

        await waitUntilTrue("Settings never laid out", timeout: 10) { workspace.layoutMode == .compact }
        workspace.isAddingBoard = true
        workspace.bluetoothFilter = "rina"
        await waitUntilTrue("the sheet never came up", timeout: 10) {
            host.presentedViewController.map { !$0.isBeingPresented } ?? false
        }
        let sheet = try XCTUnwrap(host.presentedViewController)

        for (target, mode) in [(SettingsLayoutPolicy.enterSplitWidth + 100, SettingsLayoutMode.split),
                               (SettingsLayoutPolicy.leaveSplitWidth - 300, .compact)] {
            width.value = target
            await waitUntilTrue("the layout never became \(mode)", timeout: 10) { workspace.layoutMode == mode }
            // Long enough for a dismissal the rebuild started to show.
            let settled = Date().addingTimeInterval(0.6)
            while Date() < settled {
                XCTAssertTrue(host.presentedViewController === sheet, "the sheet was replaced going \(mode)")
                XCTAssertFalse(sheet.isBeingDismissed, "the sheet was dismissed going \(mode)")
                try await Task.sleep(for: .milliseconds(20))
            }
            XCTAssertTrue(workspace.isAddingBoard)
            XCTAssertEqual(workspace.bluetoothFilter, "rina")
        }
    }

    /// The real Settings view, the board page selected, in the split and in
    /// the stack layout: the config-board picker is on screen once in each,
    /// the sidebar's in one and the page header's in the other.
    func testConfigBoardPickerShowsOnceInTheSplitAndInTheStackLayout() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        for (target, mode) in [(SettingsLayoutPolicy.enterSplitWidth + 100, SettingsLayoutMode.split),
                               (SettingsLayoutPolicy.leaveSplitWidth - 300, .compact)] {
            BoardStatusProbe.reset()
            let workspace = SettingsWorkspace(initialSelection: .board)
            let groups = BoardGroupStore(defaults: defaults)
            let coordinator = BoardGroupPlayback(store: groups, sessions: sessions)
            let selection = BoardSelectionStore(groups: groups, sessions: sessions, boards: boards,
                                                defaults: defaults, lastBoardID: nil)
            let runtimes = BoardRuntimeStore(sessions: sessions, groups: groups, coordinator: coordinator,
                                             isInSyncedAuto: { _ in false })
            let host = UIHostingController(rootView: SettingsLayoutHost(width: SettingsHostWidth(target))
                .environment(selection)
                .environment(runtimes)
                .environment(workspace)
                .environment(makeStore())
                .environment(sessions)
                .environment(sessions.active.connection)
                .environment(boards)
                .environment(groups)
                .environment(coordinator)
                .environment(AppRouter()))
            let window = UIWindow(windowScene: scene)
            window.rootViewController = host
            window.isHidden = false
            await waitUntilTrue("Settings never laid out as \(mode)", timeout: 10) { workspace.layoutMode == mode }
            // Layout changes reset the selection; open the page from the list.
            workspace.selection = nil
            try await Task.sleep(for: .milliseconds(300))
            workspace.selection = .board
            // Split: the sidebar's row, none in the header. Stack: the page's
            // header (the list's row is covered by the pushed page).
            let owner = mode == .split ? "configBoardListPicker" : "configBoardPicker"
            let other = mode == .split ? "configBoardPicker" : "configBoardListPicker"
            await waitUntilTrue("the board page never came up in \(mode)", timeout: 10) {
                BoardStatusProbe.count(owner) >= 1
            }
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(BoardStatusProbe.count(owner), 1, "layout: \(mode)")
            if mode == .split { XCTAssertEqual(BoardStatusProbe.count(other), 0, "layout: \(mode)") }
            window.isHidden = true
        }
    }

    /// The "正在设置" row is a row of the category list that opens a page in
    /// the place every other page opens: the stack pushes it, the split
    /// layout shows it in the detail column with the sidebar row still there.
    /// The page lists the saved boards with the current one checked.
    func testConfigBoardRowOpensAPageListingTheSavedBoards() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        boards.upsert(KnownBoard(id: "a.local", name: "A", preferredTransport: "wifi", lastHost: "a.local"))
        boards.upsert(KnownBoard(id: "b.local", name: "B", preferredTransport: "wifi", lastHost: "b.local"))
        XCTAssertEqual(SettingsCategory.configBoard.section, .thisBoard)
        for (target, mode) in [(SettingsLayoutPolicy.leaveSplitWidth - 300, SettingsLayoutMode.compact),
                               (SettingsLayoutPolicy.enterSplitWidth + 100, .split)] {
            BoardStatusProbe.reset()
            let workspace = SettingsWorkspace(initialSelection: nil)
            let groups = BoardGroupStore(defaults: defaults)
            let coordinator = BoardGroupPlayback(store: groups, sessions: sessions)
            let selection = BoardSelectionStore(groups: groups, sessions: sessions, boards: boards,
                                                defaults: defaults, lastBoardID: nil)
            let runtimes = BoardRuntimeStore(sessions: sessions, groups: groups, coordinator: coordinator,
                                             isInSyncedAuto: { _ in false })
            let store = SettingsBoardStore(sessions: sessions, boardStore: boards, defaults: defaults)
            let host = UIHostingController(rootView: SettingsLayoutHost(width: SettingsHostWidth(target))
                .environment(selection)
                .environment(runtimes)
                .environment(workspace)
                .environment(store)
                .environment(sessions)
                .environment(sessions.active.connection)
                .environment(boards)
                .environment(groups)
                .environment(coordinator)
                .environment(AppRouter()))
            let window = UIWindow(windowScene: scene)
            window.rootViewController = host
            window.isHidden = false
            await waitUntilTrue("Settings never laid out as \(mode)", timeout: 10) { workspace.layoutMode == mode }
            workspace.selection = nil
            try await Task.sleep(for: .milliseconds(300))
            if mode == .compact {
                // The list's row is there; the page is not yet.
                await waitUntilTrue("the row never appeared", timeout: 10) {
                    BoardStatusProbe.count("configBoardListPicker") == 1
                }
                XCTAssertEqual(BoardStatusProbe.count("configBoardRow") + BoardStatusProbe.count("configBoardRowChecked"), 0)
            }
            workspace.selection = .configBoard
            await waitUntilTrue("the board page never came up in \(mode)", timeout: 10) {
                BoardStatusProbe.count("configBoardRow") + BoardStatusProbe.count("configBoardRowChecked") == 2
            }
            XCTAssertEqual(BoardStatusProbe.count("configBoardRowChecked"), 1, "layout: \(mode)")
            XCTAssertEqual(BoardStatusProbe.count("configBoardRow"), 1, "layout: \(mode)")

            // Choosing the other board moves the check; the list stays up.
            SettingsBoardPage.choose("b.local", in: store, workspace: workspace,
                                     sidebarIsVisible: mode == .split)
            XCTAssertEqual(workspace.selection, mode == .split ? .configBoard : nil, "layout: \(mode)")
            if mode == .compact { workspace.selection = .configBoard }
            await waitUntilTrue("the check never moved in \(mode)", timeout: 10) {
                store.rowSnapshots(groups: []).first(where: \.isCurrent)?.id == "b.local"
                    && BoardStatusProbe.count("configBoardRowChecked") == 1
            }
            XCTAssertEqual(BoardStatusProbe.count("configBoardRow"), 1, "layout: \(mode)")
            if mode == .split { XCTAssertEqual(BoardStatusProbe.count("configBoardListPicker"), 1) }
            window.isHidden = true
            // A board the other test layout reads is a different one.
            store.choose(id: "a.local")
        }
    }
}

@Observable @MainActor
private final class SettingsHostWidth {
    var value: CGFloat
    init(_ value: CGFloat) { self.value = value }
}

/// `SettingsView` at a width the test sets, in the regular width class the
/// split layout needs, whatever the device.
private struct SettingsLayoutHost: View {
    let width: SettingsHostWidth

    var body: some View {
        SettingsView()
            .environment(\.horizontalSizeClass, .regular)
            .frame(width: width.value)
    }
}
