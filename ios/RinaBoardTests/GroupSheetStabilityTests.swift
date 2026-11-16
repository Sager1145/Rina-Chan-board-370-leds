import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// Hardware round 1b: the add-board list of the group editor closed by itself
/// a few seconds after it opened. The editor is a sheet and the list a sheet
/// over it; board status keeps changing underneath both. Neither may be
/// replaced or dismissed by a status refresh, a board connecting or leaving,
/// or an error raised elsewhere while they are up.
@MainActor
final class GroupSheetStabilityTests: XCTestCase {
    private var rig: PageRig!
    fileprivate static let editorID = UUID()

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    /// The embedded control centre on its page's list, as the iPad and Mac
    /// mount it, with the window's group-sheet host on top.
    private struct Window: View {
        var body: some View {
            List { BoardControlCenterView(isEmbedded: true) }
                .groupSheetsHost(id: AppRouter.windowSheetHost)
                .environment(\.groupEditorInstanceOverride, GroupSheetStabilityTests.editorID)
        }
    }

    private func settled(_ controller: UIViewController?) -> Bool {
        controller.map { !$0.isBeingPresented } ?? false
    }

    /// Fails if `sheet` is replaced or starts dismissing within `window` seconds.
    private func assertStays(_ sheet: UIViewController, over host: UIViewController?, for window: TimeInterval = 0.6,
                             _ what: String) async throws {
        let until = Date().addingTimeInterval(window)
        while Date() < until {
            XCTAssertTrue(host?.presentedViewController === sheet, "the sheet was replaced after \(what)")
            XCTAssertFalse(sheet.isBeingDismissed, "the sheet was dismissed after \(what)")
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    func testAddBoardListStaysUpThroughStatusRefreshesAndErrors() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        await rig.boards.connect("BBBB")
        rig.look(at: "AAAA")
        let group = rig.boards.groups.create(name: "pair")
        try rig.mount(Window())

        // What the control centre's 编辑组 does, through its own routing: the
        // embedded copy asks the window's host, never a host of its own.
        XCTAssertEqual(BoardControlCenterView.sheetHostID(isEmbedded: true, copyID: UUID()), AppRouter.windowSheetHost)
        rig.router.presentGroupSheet(host: BoardControlCenterView.sheetHostID(isEmbedded: true, copyID: UUID()),
                                     editing: group.id)
        XCTAssertEqual(rig.router.groupSheetHost, AppRouter.windowSheetHost)
        await waitUntilTrue("the editor sheet never came up", timeout: 10) {
            self.settled(rig.hostController?.presentedViewController)
        }
        let editor = try XCTUnwrap(rig.hostController?.presentedViewController)
        rig.router.addingMember = .init(editor: Self.editorID, group: group.id)
        await waitUntilTrue("the add-board list never came up", timeout: 10) {
            self.settled(editor.presentedViewController)
        }
        let addList = try XCTUnwrap(editor.presentedViewController)

        func check(_ what: String) async throws {
            try await assertStays(editor, over: rig.hostController, what)
            try await assertStays(addList, over: editor, what)
            XCTAssertEqual(rig.router.addingMember?.group, group.id, "the add-board flag was cleared after \(what)")
        }

        for id in ["AAAA", "BBBB"] {
            rig.boards.transport(id).rendererFields = ["firmwareScrollActive": true]
            _ = try await rig.boards.connection(id).getStatus()
        }
        rig.scope.refresh()
        try await check("a status refresh")

        rig.faceLibrary.errorMessage = "后台错误"
        try await check("a face library error")
        rig.faceLibrary.errorMessage = nil
        // A real failed switch: every live slot is taken, so a sixth saved
        // board is refused with the too-many-boards message.
        for id in ["CCCC", "DDDD", "EEEE"] { await rig.boards.connect(id) }
        rig.knownBoards.upsert(KnownBoard(id: "FFFF", name: "第六块", preferredTransport: "bluetooth"))
        rig.targetSwitcher.select(.board("FFFF"))
        await waitUntilTrue("the switch error was never raised", timeout: 10) {
            rig.targetSwitcher.lastErrorMessage != nil
        }
        try await check("a board switch error")
        rig.targetSwitcher.lastErrorMessage = nil
        XCTAssertNil(rig.targetSwitcher.lastErrorMessage)

        rig.boards.connection("EEEE").disconnect()
        rig.scope.refresh()
        try await check("a board leaving")
    }

    // MARK: 新建多板组… cleanup

    /// What the control centre's 新建多板组… does, then waits for the sheet.
    private func openNewGroupSheet() async throws -> BoardGroup {
        let group = rig.boards.groups.create()
        rig.boards.selection.target = .group(group.id)
        try rig.mount(Window())
        rig.router.presentGroupSheet(host: BoardControlCenterView.sheetHostID(isEmbedded: true, copyID: UUID()),
                                     newGroup: group)
        await waitUntilTrue("the new-group sheet never came up", timeout: 10) {
            self.settled(self.rig.hostController?.presentedViewController)
        }
        XCTAssertNotNil(rig.hostController?.presentedViewController)
        return group
    }

    private func closeNewGroupSheet() async {
        rig.router.newGroupID = nil
        // The sheet's onDismiss clears the pending id once it has run.
        await waitUntilTrue("the new-group sheet's dismissal never ran", timeout: 10) {
            self.rig.router.pendingNewGroupID == nil
        }
    }

    func testDismissingAnUntouchedNewGroupDeletesIt() async throws {
        rig = PageRig(defaults: makeIsolatedDefaults())
        let group = try await openNewGroupSheet()
        await closeNewGroupSheet()
        XCTAssertFalse(rig.boards.groups.groups.contains { $0.id == group.id })
        XCTAssertEqual(rig.boards.selection.target, .single)
        XCTAssertNil(rig.router.pendingNewGroupID)
        XCTAssertNil(rig.router.pendingNewGroupName)
    }

    func testDismissingARenamedNewGroupKeepsIt() async throws {
        rig = PageRig(defaults: makeIsolatedDefaults())
        let group = try await openNewGroupSheet()
        try rig.boards.groups.rename(id: group.id, to: "舞台")
        await closeNewGroupSheet()
        XCTAssertTrue(rig.boards.groups.groups.contains { $0.id == group.id })
        XCTAssertEqual(rig.boards.selection.target, .group(group.id))
    }

    func testDismissingANewGroupWithAMemberKeepsIt() async throws {
        rig = PageRig(defaults: makeIsolatedDefaults())
        await rig.boards.connect("AAAA")
        let group = try await openNewGroupSheet()
        try rig.boards.groups.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid("AAAA"), displayName: "A"))
        await closeNewGroupSheet()
        XCTAssertTrue(rig.boards.groups.groups.contains { $0.id == group.id })
    }

    func testUnmountingTheHostWithAnUntouchedNewGroupDeletesIt() async throws {
        rig = PageRig(defaults: makeIsolatedDefaults())
        let group = try await openNewGroupSheet()
        rig.unmount()
        await waitUntilTrue("the untouched group was not cleaned up", timeout: 10) {
            !self.rig.boards.groups.groups.contains { $0.id == group.id }
        }
        XCTAssertFalse(rig.router.hasGroupSheet)
    }
}
