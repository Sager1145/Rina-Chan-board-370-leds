import Foundation
import XCTest
import RinaCore
@testable import RinaBoard

/// M13 (global multi-board design): an editor drawing is kept while the pages
/// look at another board, with its undo history and save target. Only an
/// explicit send or 即时预览 puts it on a board.
@MainActor
final class ControlDraftBoardSwitchTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ControlDraftBoardSwitchTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() async throws {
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

    func testFirstBoardClaimsAnEarlierDraftAndReconnectingKeepsIt() async {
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

    func testViewingAnotherBoardKeepsTheDraftUndoAndSaveTarget() async throws {
        let model = await makeModel()
        model.boardDidChange(to: "ble:A")
        drawSomething(on: model)
        model.editingFaceId = "face_on_A"
        let drawn = model.draftFrame

        model.boardDidChange(to: "ble:B")

        XCTAssertEqual(model.draftBoardID, "ble:A", "the draft keeps the board it was claimed for")
        XCTAssertEqual(model.draftFrame, drawn)
        XCTAssertTrue(model.canUndo)
        XCTAssertEqual(model.editingFaceId, "face_on_A")
        XCTAssertEqual(model.saveName, "unsaved")

        // Touched, so the other board's display does not replace it.
        var boardFrame = PackedFrame()
        boardFrame[5] = true
        model.adoptBoardFrameIfUntouched(boardFrame)
        XCTAssertEqual(model.draftFrame, drawn)

        model.boardDidChange(to: "ble:A")
        XCTAssertEqual(model.draftFrame, drawn)
        XCTAssertTrue(model.canUndo)
    }

    func testBoardKeyUsesTheBoardsOwnIdOverEveryTransport() {
        let viaWifiStatus = BoardConnection.normalizedBoardIdentity(wifiBoardID: "80b54ef48e09", defaultName: nil)
        let viaInfo = BoardConnection.normalizedBoardIdentity(wifiBoardID: nil, defaultName: "RinaBoard-80B54EF48E09")
        XCTAssertEqual(viaWifiStatus, "80B54EF48E09")
        XCTAssertEqual(viaInfo, "80B54EF48E09")
        XCTAssertNil(BoardConnection.normalizedBoardIdentity(wifiBoardID: " ", defaultName: "RinaBoard-"))

        let peripheral = UUID()
        XCTAssertEqual(BoardConnection.boardKey(identity: viaInfo, transportKind: .bluetooth, peripheralID: peripheral),
                       BoardConnection.boardKey(identity: viaWifiStatus, transportKind: .wifi(host: "10.0.0.5", port: 5370),
                                                peripheralID: nil))
        XCTAssertEqual(BoardConnection.boardKey(identity: nil, transportKind: .bluetooth, peripheralID: peripheral),
                       "ble:\(peripheral.uuidString)")
        XCTAssertNil(BoardConnection.boardKey(identity: nil, transportKind: .hotspot, peripheralID: nil))
    }

    func testKeptDraftIsRestoredAfterRelaunch() async throws {
        let model = await makeModel()
        model.boardDidChange(to: "ble:A")
        drawSomething(on: model)
        await model.persistDraft()

        model.boardDidChange(to: "ble:B")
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

    func testRestoredDraftKeepsItsBoardWhenAnotherBoardIsViewed() async throws {
        let model = await makeModel()
        model.boardDidChange(to: "wifi:10.0.0.5")
        drawSomething(on: model)
        await model.persistDraft()

        let relaunched = await makeModel()
        XCTAssertEqual(relaunched.draftBoardID, "wifi:10.0.0.5")
        XCTAssertEqual(relaunched.saveName, "unsaved")

        relaunched.boardDidChange(to: "ble:B")
        XCTAssertEqual(relaunched.saveName, "unsaved")
        XCTAssertEqual(relaunched.draftBoardID, "wifi:10.0.0.5")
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
