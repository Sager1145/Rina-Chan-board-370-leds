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

    /// Presents the editor of `AppRouter.editingGroupID` as a sheet, the way
    /// the control centre's group sheets do.
    private struct EditorSheetHost: View {
        @Environment(AppRouter.self) private var router

        var body: some View {
            Color.clear.sheet(isPresented: Binding(
                get: { router.editingGroupID != nil },
                set: { if !$0 { router.editingGroupID = nil } }
            )) {
                NavigationStack {
                    if let id = router.editingGroupID {
                        BoardGroupEditorView(groupID: id, instanceIDOverride: GroupSheetStabilityTests.editorID)
                    }
                }
            }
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
        try rig.mount(EditorSheetHost())

        rig.router.editingGroupID = group.id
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

        await rig.boards.connect("CCCC")
        rig.scope.refresh()
        try await check("a third board connecting")
        rig.boards.connection("CCCC").disconnect()
        rig.scope.refresh()
        try await check("a board leaving")
    }
}
