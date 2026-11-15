import Foundation
import XCTest
import RinaCore
@testable import RinaBoard

/// M13 (global multi-board design): an editor drawing is kept while the pages
/// look at another board, with its undo history and save target. Only an
/// explicit send or 即时预览 puts it on a board. The "looks at" tests run the
/// app's real sync (`PageRig.lookAndSync`); `boardDidChange` is the draft's
/// claim, so the tests that call it say "claim".
@MainActor
final class ControlDraftBoardSwitchTests: XCTestCase {
    private var directory: URL!
    private var rig: PageRig!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ControlDraftBoardSwitchTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func makeModel() async -> ControlViewModel {
        let model = ControlViewModel(draftStorage: DraftStorage(directory: directory))
        await model.restoreDraft()
        return model
    }

    private func drawSomething(on model: ControlViewModel) {
        let connection = BoardConnection()
        model.toggle(led: 0, connection: connection)
        model.invert(connection: connection)
        model.saveName = "unsaved"
    }

    func testFirstClaimTakesAnEarlierDraftAndClaimingAgainKeepsIt() async {
        let model = await makeModel()
        drawSomething(on: model)
        let drawn = model.draftFrame

        model.boardDidChange(to: "ble:A")
        model.boardDidChange(to: "ble:A")

        XCTAssertEqual(model.draftBoardID, "ble:A")
        XCTAssertEqual(model.draftFrame, drawn)
        XCTAssertTrue(model.canUndo)
        XCTAssertEqual(model.saveName, "unsaved")
    }

    /// Looking at a board is what the app does when the pages move to it:
    /// the scope changes and `BoardSyncCoordinator.synchronize` runs for its
    /// link (`PageRig.lookAndSync`). It is never a call to the draft's own
    /// claim, which only an explicit send or live preview makes.
    private func makeRig(boardBMode: String? = nil) async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        let b = rig.boards.sessions.session(for: "ble:\(UUID().uuidString)", name: "BBBB")
        let wire = GroupControlFakeTransport()
        wire.wifiBoardId = "BBBB"
        _ = await b.connection.connect(using: wire)
        rig.boards.adopt(wire, as: "BBBB")
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        try await rig.boards.connection("BBBB").sendManualFrame(ledFrame(5), reason: "test")
        rig.look(at: "AAAA")
        rig.editor.livePreview = false
        return rig
    }

    private struct DraftState: Equatable {
        let owner: String?
        let frame: PackedFrame
        let canUndo: Bool
        let saveName: String
        let editingFaceId: String?
    }

    private func state(of editor: ControlViewModel) -> DraftState {
        DraftState(owner: editor.draftBoardID, frame: editor.draftFrame, canUndo: editor.canUndo,
                   saveName: editor.saveName, editingFaceId: editor.editingFaceId)
    }

    func testRealSyncOfAnotherBoardKeepsTheDraftUndoAndSaveTarget() async throws {
        let rig = try await makeRig()
        await rig.lookAndSync(at: "AAAA")
        rig.editor.toggle(led: 0, connection: rig.current)
        rig.editor.saveName = "unsaved"
        rig.editor.editingFaceId = "face_on_A"
        await rig.editor.send(connection: rig.current)
        let ownerA = try XCTUnwrap(rig.current.boardKey)
        rig.editor.toggle(led: 1, connection: rig.current)
        let kept = state(of: rig.editor)
        XCTAssertEqual(kept.owner, ownerA, "the explicit send claimed the draft for A")
        XCTAssertTrue(kept.canUndo)
        let writesOfB = rig.writes("BBBB")

        await rig.lookAndSync(at: "BBBB")

        XCTAssertTrue(rig.current === rig.boards.connection("BBBB"), "the pages moved to B")
        XCTAssertEqual(state(of: rig.editor), kept, "the draft keeps its board, undo and save target")
        XCTAssertEqual(rig.writes("BBBB"), writesOfB, "viewing B wrote nothing to it")

        // Touched, so B's display does not replace it either.
        var boardFrame = PackedFrame()
        boardFrame[5] = true
        rig.editor.adoptBoardFrameIfUntouched(boardFrame)
        XCTAssertEqual(state(of: rig.editor), kept)

        // An explicit send puts the kept draft on B, once.
        await rig.editor.send(connection: rig.current)
        XCTAssertEqual(rig.writes("BBBB").count, writesOfB.count + 1)
    }

    func testRealSyncNeverClaimsAnUnsentDraftForTheBoardLookedAt() async throws {
        let rig = try await makeRig()
        rig.editor.toggle(led: 0, connection: rig.current)
        rig.editor.saveName = "unsent"
        XCTAssertNil(rig.editor.draftBoardID, "nothing claimed it yet")
        let drawn = rig.editor.draftFrame
        let writes = ["AAAA", "BBBB"].map(rig.writes)

        await rig.lookAndSync(at: "AAAA")
        await rig.lookAndSync(at: "BBBB")

        XCTAssertNil(rig.editor.draftBoardID, "looking at a board does not claim the draft for it")
        XCTAssertEqual(rig.editor.draftFrame, drawn)
        XCTAssertEqual(rig.editor.saveName, "unsent")
        XCTAssertEqual(["AAAA", "BBBB"].map(rig.writes), writes, "looking wrote nothing")
    }

    func testRealSyncOfABoardInAnotherModeKeepsTheDraft() async throws {
        let rig = try await makeRig()
        await rig.lookAndSync(at: "AAAA")
        rig.editor.toggle(led: 0, connection: rig.current)
        rig.editor.saveName = "unsaved"
        await rig.editor.send(connection: rig.current)
        rig.editor.toggle(led: 1, connection: rig.current)
        let kept = state(of: rig.editor)
        try await rig.scrollText(on: "BBBB")
        let writesOfB = rig.writes("BBBB")

        await rig.lookAndSync(at: "BBBB")
        await rig.lookAndSync(at: "AAAA")
        await rig.lookAndSync(at: "BBBB")

        XCTAssertEqual(state(of: rig.editor), kept)
        XCTAssertEqual(rig.writes("BBBB"), writesOfB)
    }

    func testBoardKeyUsesTheBoardsOwnIdOverEveryTransport() {
        let viaWifiStatus = BoardConnection.normalizedBoardIdentity(infoBoardID: nil, wifiBoardID: "80b54ef48e09",
                                                                    defaultName: nil)
        let viaInfo = BoardConnection.normalizedBoardIdentity(infoBoardID: nil, wifiBoardID: nil,
                                                              defaultName: "RinaBoard-80B54EF48E09")
        XCTAssertEqual(viaWifiStatus, "80B54EF48E09")
        XCTAssertEqual(viaInfo, "80B54EF48E09")
        XCTAssertNil(BoardConnection.normalizedBoardIdentity(infoBoardID: nil, wifiBoardID: " ", defaultName: "RinaBoard-"))
        // Current firmware: the short default "Rina-XXXX" is never an id;
        // get_info.boardId carries it and wins.
        XCTAssertNil(BoardConnection.normalizedBoardIdentity(infoBoardID: nil, wifiBoardID: nil, defaultName: "Rina-8E09"))
        XCTAssertEqual(BoardConnection.normalizedBoardIdentity(infoBoardID: "80b54ef48e09", wifiBoardID: nil,
                                                               defaultName: "Rina-8E09"), "80B54EF48E09")

        let peripheral = UUID()
        XCTAssertEqual(BoardConnection.boardKey(identity: viaInfo, transportKind: .bluetooth, peripheralID: peripheral),
                       BoardConnection.boardKey(identity: viaWifiStatus, transportKind: .wifi(host: "10.0.0.5", port: 5370),
                                                peripheralID: nil))
        XCTAssertEqual(BoardConnection.boardKey(identity: nil, transportKind: .bluetooth, peripheralID: peripheral),
                       "ble:\(peripheral.uuidString)")
        XCTAssertNil(BoardConnection.boardKey(identity: nil, transportKind: .hotspot, peripheralID: nil))
    }

    func testClaimedDraftIsRestoredAfterRelaunch() async throws {
        let model = await makeModel()
        model.boardDidChange(to: "ble:A")
        drawSomething(on: model)
        await model.persistDraft()

        try await Task.sleep(for: .milliseconds(400))

        let relaunched = await makeModel()
        XCTAssertEqual(relaunched.draftBoardID, "ble:A")
        XCTAssertEqual(relaunched.saveName, "unsaved")
        XCTAssertTrue(relaunched.hasUnsentChanges)
    }

    func testBoardFaceIdentitySurvivesRelaunchWithoutABoardClaim() async throws {
        let model = await makeModel()
        let face = SavedFace(id: "board_face", name: "on board", type: .custom,
                         frameBytes: PackedFrame().bytes.map(Int.init), order: 1,
                         editable: true, deletable: true, locked: false)
        model.loadForEditing(FaceEditRequest(id: 1, face: face, location: .board, asCopy: false,
                                             boardID: "board:80B54EF48E09", boardGeneration: nil))
        model.saveName = "renamed"
        await model.persistDraft(force: true)

        let relaunched = await makeModel()
        XCTAssertEqual(relaunched.boardFaceSaveSource?.boardID, "board:80B54EF48E09")
    }

    func testRestoredDraftKeepsItsBoardWhenAnotherBoardIsLookedAtThroughTheRealSync() async throws {
        let rig = try await makeRig()
        await rig.lookAndSync(at: "AAAA")
        rig.editor.toggle(led: 0, connection: rig.current)
        rig.editor.saveName = "unsaved"
        await rig.editor.send(connection: rig.current)
        let owner = try XCTUnwrap(rig.current.boardKey)
        await rig.editor.persistDraft(force: true)

        // The app is relaunched over the same drafts, then looks at B.
        rig.editor = ControlViewModel(draftStorage: rig.draftStorage)
        await rig.editor.restoreDraft()
        XCTAssertEqual(rig.editor.draftBoardID, owner)
        XCTAssertEqual(rig.editor.saveName, "unsaved")
        let writesOfB = rig.writes("BBBB")

        await rig.lookAndSync(at: "BBBB")

        XCTAssertEqual(rig.editor.draftBoardID, owner)
        XCTAssertEqual(rig.editor.saveName, "unsaved")
        XCTAssertTrue(rig.editor.hasUnsentChanges)
        XCTAssertEqual(rig.writes("BBBB"), writesOfB)
    }

    // MARK: Edit-baseline guard (face_upsert `expect`)

    func testLoadForEditingSetsBaselineFromTheFace() async {
        let model = await makeModel()
        var frame = PackedFrame()
        frame.set(3)
        let face = SavedFace(id: "f1", name: "Original", type: .custom,
                             frameBytes: frame.bytes.map(Int.init), order: 1)

        model.loadForEditing(face)

        XCTAssertEqual(model.editingBaseline?.name, "Original")
        XCTAssertEqual(model.editingBaseline?.frameHex, frame.hex94)
    }

    func testStartNewFaceClearsTheBaseline() async {
        let model = await makeModel()
        var frame = PackedFrame()
        frame.set(3)
        let face = SavedFace(id: "f1", name: "Original", type: .custom,
                             frameBytes: frame.bytes.map(Int.init), order: 1)
        model.loadForEditing(face)
        XCTAssertNotNil(model.editingBaseline)

        model.startNewFace()

        XCTAssertNil(model.editingBaseline)
    }

    func testBaselineSurvivesAPersistAndRestoreRoundTrip() async throws {
        let model = await makeModel()
        var frame = PackedFrame()
        frame.set(3)
        let face = SavedFace(id: "f1", name: "Original", type: .custom,
                             frameBytes: frame.bytes.map(Int.init), order: 1)
        model.loadForEditing(face)
        await model.persistDraft()

        let relaunched = await makeModel()

        XCTAssertEqual(relaunched.editingBaseline?.name, "Original")
        XCTAssertEqual(relaunched.editingBaseline?.frameHex, frame.hex94)
    }
}
