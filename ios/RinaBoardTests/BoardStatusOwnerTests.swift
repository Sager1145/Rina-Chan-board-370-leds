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
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 1, "both columns show the board row")
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1)
    }

    func testNarrowWindowShowsTheBoardRowOnceAndTheNoticeOnce() async throws {
        try await mountPage(split: false)
        #if targetEnvironment(macCatalyst)
        // The Mac's one list puts the embedded control centre, which owns the
        // row, below the page's controls; the lazy list has not built it yet,
        // so the page building a row of its own is the only way to see one.
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 0, "the page owns the row beside the embedded control centre")
        #else
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 1)
        #endif
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1)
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
}
