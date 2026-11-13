import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// Step 6a of the global multi-board design, "viewing is not claiming":
/// changing what the pages look at, switching tabs, a page appearing,
/// dragging a draft control and editing with live preview off ask the
/// arbiter for nothing and send no board anything.
///
/// The pages are the app's real views over fake boards. "Nothing" is checked
/// at the wire (every frame, upload and non-read command each board got) and
/// at the arbiter (each board's lease, and the activities on record).
@MainActor
final class ViewingDoesNotClaimTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    /// Board A shows a face this app sent; board B cycles faces by itself.
    private func makeRig() async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        let b = rig.boards.sessions.session(for: "ble:\(UUID().uuidString)", name: "BBBB")
        let wire = GroupControlFakeTransport()
        wire.wifiBoardId = "BBBB"
        wire.rendererMode = "auto"
        _ = await b.connection.connect(using: wire)
        rig.boards.adopt(wire, as: "BBBB")
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.look(at: "AAAA")
        return rig
    }

    /// What must not move while the pages are only looked at.
    private struct Untouched: Equatable {
        let writes: [[String]]
        let leases: [UUID?]
        let activities: Set<UUID>
    }

    private func snapshot(_ rig: PageRig) -> Untouched {
        Untouched(writes: ["AAAA", "BBBB"].map(rig.writes), leases: rig.leases(["AAAA", "BBBB"]),
                  activities: Set(rig.boards.sessions.arbiter.activities.map(\.id)))
    }

    /// The five content pages, as the app's tab view holds them.
    private struct Pages: View {
        @Environment(AppRouter.self) private var router

        var body: some View {
            TabView(selection: Bindable(router).selectedTab) {
                ControlView().tag(AppTab.control)
                ScrollTextView().tag(AppTab.text)
                LipSyncView().tag(AppTab.lipSync)
                PerformanceTabView().tag(AppTab.presetLive)
            }
        }
    }

    // MARK: A page appearing, switching tabs

    func testEveryPageAppearingAndEveryTabSwitchSendsNothingAndTakesNoBoard() async throws {
        let rig = try await makeRig()
        let before = snapshot(rig)

        try rig.mount(Pages())
        await rig.settle()
        XCTAssertEqual(snapshot(rig), before, "the first page appeared")

        for tab in [AppTab.text, .lipSync, .presetLive, .control, .text] {
            rig.router.selectedTab = tab
            await rig.settle()
            XCTAssertEqual(snapshot(rig), before, "switched to \(tab)")
        }
        // 演出 and 视频 share a tab.
        rig.router.show(.video)
        await rig.settle()
        XCTAssertEqual(snapshot(rig), before, "switched to the video page")
    }

    // MARK: Changing the scope

    func testChangingTheScopeOnEveryPageSendsNothingAndEndsNothing() async throws {
        let rig = try await makeRig()
        try rig.mount(Pages())
        await rig.settle()
        let before = snapshot(rig)

        for tab in [AppTab.control, .text, .lipSync, .presetLive] {
            rig.router.selectedTab = tab
            await rig.settle()
            // One board to another, then to a group of both, then back.
            rig.look(at: "BBBB")
            await rig.settle()
            XCTAssertEqual(snapshot(rig), before, "\(tab): looked at B")
            try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
            await rig.settle()
            XCTAssertEqual(snapshot(rig), before, "\(tab): targeted the group")
            rig.boards.selection.target = .single
            rig.look(at: "AAAA")
            await rig.settle()
            XCTAssertEqual(snapshot(rig), before, "\(tab): back to A")
        }
        XCTAssertEqual(rig.boards.connection("AAAA").output.source, .manual, "A keeps the face it was sent")
    }

    func testLivePreviewEndsWithItsScopeAndIsOffForTheNewOne() async throws {
        let rig = try await makeRig()
        try rig.mount(Pages())
        await rig.settle()
        let a = rig.boards.connection("AAAA")

        // On for A, which shows a plain face: an edit reaches it.
        XCTAssertTrue(rig.editor.isLivePreviewOn(connection: a))
        rig.editor.toggle(led: 10, connection: a)
        await waitUntilTrue("the live edit never reached A") { rig.boards.frames("AAAA").count == 2 }
        let before = snapshot(rig)

        rig.look(at: "BBBB")
        await rig.settle()
        XCTAssertFalse(rig.editor.livePreview, "the switch is off for the new scope")
        XCTAssertFalse(rig.editor.isLivePreviewOn(connection: rig.current))
        // An edit now changes the draft only: not on B, and not on A either.
        rig.editor.toggle(led: 11, connection: rig.current)
        await rig.settle()
        XCTAssertEqual(snapshot(rig), before)

        // Back on A it stays off until it is turned on again by hand.
        rig.look(at: "AAAA")
        await rig.settle()
        XCTAssertFalse(rig.editor.isLivePreviewOn(connection: a))
        rig.editor.toggle(led: 12, connection: a)
        await rig.settle()
        XCTAssertEqual(snapshot(rig), before)
        rig.editor.setLivePreview(true, connection: a)
        rig.editor.toggle(led: 13, connection: a)
        await waitUntilTrue("live preview turned on again never sent") { rig.boards.frames("AAAA").count == 3 }
        XCTAssertEqual(rig.writes("BBBB"), before.writes[1])
    }

    // MARK: Editing with live preview off or not in effect

    func testEditorEditsWithLivePreviewOffSendNothing() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection("AAAA")
        rig.editor.setLivePreview(false, connection: a)
        let before = snapshot(rig)

        rig.editor.toggle(led: 1, connection: a)
        _ = rig.editor.paint(led: 2, connection: a)
        rig.editor.invert(connection: a)
        rig.editor.randomizeParts(connection: a)
        rig.editor.undo(connection: a)
        rig.editor.clear(connection: a)
        await rig.settle()

        XCTAssertEqual(snapshot(rig), before)
    }

    func testLivePreviewNeverStartsByItselfOverAnAutoCycle() async throws {
        let rig = try await makeRig()
        rig.look(at: "BBBB")
        let b = rig.boards.connection("BBBB")
        // The person's choice is still "on", as after a fresh launch.
        rig.editor.livePreview = true
        let before = snapshot(rig)

        XCTAssertFalse(rig.editor.isLivePreviewOn(connection: b), "the switch shows off over an auto cycle")
        rig.editor.toggle(led: 1, connection: b)
        rig.editor.clear(connection: b)
        await rig.settle()
        XCTAssertEqual(snapshot(rig), before, "the frames are dropped; only the draft changed")

        // Turning it on by hand is the explicit action that takes the board.
        rig.editor.setLivePreview(true, connection: b)
        await waitUntilTrue("turning live preview on never showed the draft") { rig.boards.frames("BBBB").count == 1 }
        XCTAssertEqual(b.output.source, .manual)
        XCTAssertTrue(rig.editor.isLivePreviewOn(connection: b))
        XCTAssertEqual(rig.writes("AAAA"), before.writes[0])
    }

    // MARK: Dragging draft controls

    /// The text page's speed and loop controls, with the pages looking at a
    /// board that is not scrolling: on a board in another mode, and while a
    /// scroll this page started runs on a board that is not in scope.
    func testTextSpeedAndLoopOverABoardInAnotherModeChangeTheDraftOnly() async throws {
        let rig = try await makeRig()
        let a = rig.boards.connection("AAAA")
        let b = rig.boards.connection("BBBB")
        rig.text.text = "Rina"
        try await rig.scrollText(on: "AAAA")
        XCTAssertTrue(rig.text.controlsScroll(on: a), "the page controls the scroll it sent to A")
        rig.look(at: "BBBB")
        let before = snapshot(rig)

        rig.text.setRequestedFps(42, connection: b)
        await rig.text.setLoopPlayback(false, connection: b)
        await rig.text.setLoopPlayback(true, connection: b)
        rig.text.setRequestedFps(17, connection: b)
        await rig.settle()

        XCTAssertEqual(snapshot(rig), before, "neither B nor the scroll on A was told anything")
        XCTAssertEqual(rig.text.requestedFps, 17, "the draft keeps the value for the next send")
        XCTAssertFalse(rig.text.controlsScroll(on: b))

        // The same controls over the board the page's scroll runs on retune it.
        rig.look(at: "AAAA")
        await rig.text.setLoopPlayback(false, connection: a)
        XCTAssertEqual(rig.boards.transport("AAAA").receivedCmdNames.last, "set_scroll_loop")
        XCTAssertEqual(rig.writes("BBBB"), before.writes[1])
    }

    func testPageRelationFollowsTheBoardsNotThePagesModels() async throws {
        let rig = try await makeRig()
        // A shows a face, B cycles by itself: both are the face page's own.
        XCTAssertEqual(rig.scope.relation(for: .control).summary, .allOwn)
        XCTAssertNil(rig.scope.switchTitle(for: .control))
        // Every other page would have to switch A's mode, and says so.
        for page in [ContentPage.text, .lipSync, .performance, .video] {
            let relation = rig.scope.relation(for: page)
            XCTAssertEqual(relation.summary, .allOther, "\(page)")
            XCTAssertEqual(relation.boards.map(\.relation), [.other(.manualFace)], "\(page)")
            XCTAssertNotNil(rig.scope.switchTitle(for: page), "\(page)")
        }
        rig.look(at: "BBBB")
        XCTAssertEqual(rig.scope.relation(for: .text).boards.map(\.relation), [.other(.auto)])
    }
}
