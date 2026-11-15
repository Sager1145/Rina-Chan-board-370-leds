import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// One board-status row per window. The page's state card shows the board's
/// mode line only when the page owns it (the control centre is a pop-up, as
/// on iPhone); beside an embedded control centre it keeps just the notice
/// about its own action. The whole-window tests mount the real pages through
/// `BoardSplitPage`, so which column carries the modifier is exercised, not
/// scanned for.
@MainActor
final class BoardStatusOwnerTests: XCTestCase {
    private var rig: PageRig!

    override func setUp() async throws {
        BoardStatusProbe.reset()
    }

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    /// A board in the face mode, looked at from the text page: the page's
    /// action would switch it, so the notice is shown too.
    private func mountCard(owner: BoardStatusOwner?) async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.look(at: "AAAA")
        let card = List { BoardStateCard(page: .text, action: {}) }
        if let owner {
            try rig.mount(card.environment(\.boardStatusOwner, owner))
        } else {
            try rig.mount(card)
        }
        await rig.settle()
    }

    func testDefaultOwnerIsThePageSoAPhoneShowsTheRowOnce() async throws {
        XCTAssertEqual(EnvironmentValues().boardStatusOwner, .page)
        try await mountCard(owner: nil)
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 1)
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1)
    }

    func testBesideTheControlCenterThePageKeepsOnlyTheNotice() async throws {
        try await mountCard(owner: .controlCenter)
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 0, "the page repeats the control centre's row")
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1, "the mismatch notice must stay in the page")
    }

    /// The control centre's own line: the "控制对象" row names the board and
    /// "连接状态" says whether it is connected, so the line keeps to the mode
    /// and has nothing to say about a board that is not connected.
    func testControlCenterLineLeavesTheConnectionToItsOwnRow() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.look(at: "AAAA")
        try rig.mount(List { BoardModeLine(page: .control, namesBoard: false) })
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 1)
        rig.boards.connection("AAAA").disconnect()
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 0, "an offline board is the connection row's to report")
    }

    // MARK: Whole window

    /// A real page in the layout `split` selects: a regular-width Mac window,
    /// or on iOS the two-column path an iPad takes (the simulator here is a
    /// phone, so the workspace flag stands in for the iPad idiom).
    private func mountPage(split: Bool) async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.look(at: "AAAA")
        let page = ScrollTextView()
        #if targetEnvironment(macCatalyst)
        try rig.mount(page.environment(\.macWindowWidth, split ? 1280 : 800))
        #else
        try rig.mount(page.environment(\.duoWorkspace, split))
        #endif
        await rig.settle()
    }

    func testWideWindowShowsTheBoardRowOnceAndTheNoticeOnce() async throws {
        try await mountPage(split: true)
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 0, "the page repeats the control centre's row")
        XCTAssertEqual(BoardStatusProbe.count("controlCenterModeLine"), 1, "the control centre's row is the one")
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1)
    }

    /// The narrow Mac window's one list: the mode sits at the TOP of the page
    /// (the card), and the embedded control centre below leaves its line out,
    /// whether or not the lazy list has built it yet.
    func testNarrowWindowShowsTheBoardRowOnceAndTheNoticeOnce() async throws {
        try await mountPage(split: false)
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 1, "the page's row, at the top")
        XCTAssertEqual(BoardStatusProbe.count("controlCenterModeLine"), 0)
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1)
    }

    /// The control centre's own line is left out where the page's card carries
    /// it, and is the only one where it does not.
    func testTheControlCenterOmitsItsLineOnlyWhereItSharesThePageList() async throws {
        for shares in [true, false] {
            BoardStatusProbe.reset()
            let rig = PageRig(defaults: makeIsolatedDefaults())
            self.rig = rig
            await rig.boards.connect("AAAA")
            try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
            rig.look(at: "AAAA")
            try rig.mount(BoardControlCenterView(isEmbedded: true)
                .environment(\.controlCenterSharesPageList, shares))
            await rig.settle()
            XCTAssertEqual(BoardStatusProbe.count("controlCenterModeLine"), shares ? 0 : 1, "shares: \(shares)")
            rig.unmount()
        }
        self.rig = nil
    }

    private func mountSharedControlCentre(on tab: AppTab) async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.text.text = "Rina"
        try await rig.scrollText(on: "AAAA")
        rig.look(at: "AAAA")
        try rig.mount(BoardControlCenterView(isEmbedded: true)
            .environment(\.controlCenterSharesPageList, true))
        // The app's first-connection sync moves to the text tab once its board round trips finish.
        await waitUntilTrue("the first sync never moved to the text tab", timeout: 5) { rig.router.selectedTab == .text }
        // Something on the way (the text send) selects the text tab.
        rig.router.selectedTab = tab
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("controlCenterModeLine"), 0, "the page's card carries the mode row")
    }

    /// The narrow Mac's list leaves the control centre's mode row to the
    /// page's card, but the warning that 上一个/下一个/自动 switch a board
    /// that scrolls text stays on every page but 表情 (whose card has it).
    func testSharedListKeepsTheControlCentreWarningOnTheTextPage() async throws {
        try await mountSharedControlCentre(on: .text)
        XCTAssertEqual(BoardStatusProbe.count("controlCenterModeLineNotice"), 1)
    }

    func testSharedListLeavesTheWarningToTheFacePageCard() async throws {
        try await mountSharedControlCentre(on: .control)
        XCTAssertEqual(BoardStatusProbe.count("controlCenterModeLineNotice"), 0)
    }

    /// An offline board is stated at the top of the narrow Mac's list, by the
    /// page's own card, not only by the control centre's row at the bottom.
    func testNarrowWindowStatesAnOfflineBoardInThePageCard() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.look(at: "AAAA")
        rig.boards.connection("AAAA").disconnect()
        let page = ScrollTextView()
        #if targetEnvironment(macCatalyst)
        try rig.mount(page.environment(\.macWindowWidth, 800))
        #else
        try rig.mount(page.environment(\.duoWorkspace, false))
        #endif
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("banner"), 1)
    }

    /// Beside the control centre a mismatch is one notice and no per-board
    /// list: the control centre's own rows list each board.
    func testWideWindowWithAMixedScopeKeepsTheNoticeAndDropsThePageBoardLines() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB"] { await rig.boards.connect(id) }
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.text.text = "Rina"
        try await rig.scrollText(on: "BBBB")
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.look(at: "AAAA")
        rig.scope.refresh()
        let page = ScrollTextView()
        #if targetEnvironment(macCatalyst)
        try rig.mount(page.environment(\.macWindowWidth, 1280))
        #else
        try rig.mount(page.environment(\.duoWorkspace, true))
        #endif
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("boardLine"), 0, "the page lists the boards the control centre lists")
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1)
    }

    /// A board that is not connected is said once in the window: by the
    /// banner. Not again by the mode line or by the preview's footer.
    func testAnOfflineBoardIsStatedOnceOnEveryPage() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.look(at: "AAAA")
        rig.boards.connection("AAAA").disconnect()
        let pages: [(String, AnyView)] = [("control", AnyView(ControlView())), ("text", AnyView(ScrollTextView()))]
        for (name, page) in pages {
            BoardStatusProbe.reset()
            try rig.mount(page)
            await rig.settle()
            #if !targetEnvironment(macCatalyst)
            // A wide Mac window states it in the control centre instead.
            XCTAssertEqual(BoardStatusProbe.count("banner"), 1, name)
            #endif
            XCTAssertEqual(BoardStatusProbe.count("modeLine"), 0, "\(name): the mode line repeats it")
            XCTAssertEqual(BoardStatusProbe.count("footerState"), 0, "\(name): the footer repeats it")
            rig.unmount()
        }
    }

    /// A phone has no launcher on its pages, yet the grey banner of a board
    /// that is not connected still offers 连接面板, through the card's entry.
    func testTheOfflineBannerOffersConnectOnAPhoneThroughTheCardEntry() async throws {
        #if !targetEnvironment(macCatalyst)
        for offersEntry in [true, false] {
            let rig = PageRig(defaults: makeIsolatedDefaults())
            self.rig = rig
            await rig.boards.connect("AAAA")
            rig.look(at: "AAAA")
            rig.boards.connection("AAAA").disconnect()
            BoardStatusProbe.reset()
            let entry: BoardConnectEntry? = offersEntry ? BoardConnectEntry {} : nil
            try rig.mount(ControlView().environment(\.boardConnectEntry, entry))
            await rig.settle()
            XCTAssertEqual(BoardStatusProbe.count("connectEntry"), offersEntry ? 1 : 0)
            rig.unmount()
        }
        #endif
    }

    /// Settings: the sidebar's row is the one config-board picker; without
    /// the sidebar the page's header carries it.
    func testSettingsHeaderLeavesThePickerToTheSidebarWhenItIsVisible() async throws {
        for sidebar in [true, false] {
            BoardStatusProbe.reset()
            let rig = PageRig(defaults: makeIsolatedDefaults())
            self.rig = rig
            let store = SettingsBoardStore(sessions: rig.boards.sessions, boardStore: rig.knownBoards,
                                           defaults: rig.defaults)
            try rig.mount(List { SettingsBoardHeaderSection(page: .board) }
                .environment(store)
                .environment(\.settingsSidebarIsVisible, sidebar))
            await rig.settle()
            XCTAssertEqual(BoardStatusProbe.count("configBoardPicker"), sidebar ? 0 : 1,
                           "sidebar visible: \(sidebar)")
            rig.unmount()
        }
        self.rig = nil
    }

    // MARK: Five boards

    /// Five mirrored boards in different modes: the mismatch is one notice and,
    /// where the page owns the status, one line for each board.
    private func mountFiveMixedBoards(owner: BoardStatusOwner?) async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB", "CCCC", "DDDD", "EEEE"] { await rig.boards.connect(id) }
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.text.text = "Rina"
        try await rig.scrollText(on: "BBBB")
        try rig.boards.target(["AAAA", "BBBB", "CCCC", "DDDD", "EEEE"], mode: .mirror)
        rig.look(at: "AAAA")
        rig.scope.refresh()
        let card = List { BoardStateCard(page: .text, action: {}) }
        if let owner {
            try rig.mount(card.environment(\.boardStatusOwner, owner))
        } else {
            try rig.mount(card)
        }
        await rig.settle()
    }

    func testFiveBoardsGetOneLineEachAndOneNoticeOnAPhone() async throws {
        try await mountFiveMixedBoards(owner: nil)
        XCTAssertEqual(BoardStatusProbe.count("boardLine"), 5)
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1)
    }

    func testFiveBoardsBesideTheControlCentreKeepOneNoticeAndNoLines() async throws {
        try await mountFiveMixedBoards(owner: .controlCenter)
        XCTAssertEqual(BoardStatusProbe.count("boardLine"), 0)
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1)
    }
}
