import SwiftUI
import UIKit
import XCTest
import RinaCore
@testable import RinaBoard

/// The save sheet's rules (name, board choice, reasons) and its guarantee
/// that a parent redraw never rebuilds it while the user types.
@MainActor
final class FaceSaveSheetTests: XCTestCase {
    private var window: UIWindow?
    private var previousKeyWindow: UIWindow?
    private var boards: [BoardConnection] = []

    override func tearDown() {
        window?.isHidden = true
        window?.rootViewController = nil
        window = nil
        previousKeyWindow?.makeKeyAndVisible()
        previousKeyWindow = nil
        boards.forEach { $0.disconnect() }
        boards = []
        super.tearDown()
    }

    // MARK: Form rules

    func testOneBoardShowsNoListAndSelectsThatBoard() async throws {
        let a = try await destination("one-a.local")
        let form = FaceSaveForm(presentation: presentation([a], origin: nil, coordinator: true))
        XCTAssertFalse(form.showsBoardList)
        XCTAssertEqual(form.selectedIDs, [a.id], "a lone board that is not the origin is still the destination")
        XCTAssertNil(form.blockingReason)
    }

    func testTwoBoardsListThemAndSelectTheOriginOnly() async throws {
        let a = try await destination("two-a.local")
        let b = try await destination("two-b.local")
        var form = FaceSaveForm(presentation: presentation([a, b], origin: a.id, coordinator: true))
        XCTAssertTrue(form.showsBoardList)
        XCTAssertEqual(form.selectedIDs, [a.id])
        form.set("board:connected-later", selected: true)
        XCTAssertEqual(form.selectedIDs, [a.id], "a board that connects later cannot be added")
        form.set(a.id, selected: false)
        XCTAssertEqual(form.blockingReason, String(localized: "请至少选择一块面板"))
        form.set(b.id, selected: true)
        XCTAssertNil(form.blockingReason)
    }

    func testOnlyASingleBoardFormClosesOnReconnect() async throws {
        let d = try await destination("a.local")
        XCTAssertTrue(presentation([d], origin: nil, coordinator: false).closesOnReconnect)
        XCTAssertFalse(presentation([d], origin: nil, coordinator: true).closesOnReconnect)
        let retained = FaceSavePresentation(
            title: "t", initialName: "Face", frame: PackedFrame(), faceID: nil, boardSource: nil,
            connection: d.connection, destinations: [d], originID: nil, offersOverwrite: false,
            isReconciling: false, snapshotNew: nil, snapshotOverwrite: nil,
            usesCoordinator: false, opensInResults: true)
        XCTAssertFalse(retained.closesOnReconnect)
    }

    func testNameReasons() async throws {
        let a = try await destination("name-a.local")
        var form = FaceSaveForm(presentation: presentation([a], origin: a.id, coordinator: false))
        form.name = "   "
        XCTAssertEqual(form.blockingReason, String(localized: "请输入名称"))
        form.name = String(repeating: "a", count: 65)
        XCTAssertEqual(form.blockingReason, String(localized: "名称超过 64 字节（约 21 个汉字）"))
        form.name = String(repeating: "a", count: 64)
        XCTAssertNil(form.blockingReason)
        form.name = String(repeating: "表", count: 22)
        XCTAssertNotNil(form.blockingReason, "66 UTF-8 bytes")
    }

    func testReplaceNoteOnlyOnTheOriginRowWhileReplacing() async throws {
        let a = try await destination("note-a.local")
        let b = try await destination("note-b.local")
        var form = FaceSaveForm(presentation: presentation([a, b], origin: a.id, coordinator: true, offersOverwrite: true))
        XCTAssertTrue(form.asNew)
        form.asNew = false
        XCTAssertNotNil(form.rowNote(for: a.id))
        XCTAssertNil(form.rowNote(for: b.id))
        form.asNew = true
        XCTAssertNil(form.rowNote(for: a.id))
    }

    func testReplacingTheOriginalIsNeverTheDefault() async throws {
        let a = try await destination("default-a.local")
        let form = FaceSaveForm(presentation: presentation([a], origin: a.id, coordinator: false, offersOverwrite: true))
        XCTAssertTrue(form.asNew)
    }

    func testConfirmedRowSaysReplacedOrSaved() {
        func row(replaced: Bool, status: MultiBoardFaceSaveCoordinator.Status?) -> FaceSaveBoardRow {
            FaceSaveBoardRow(id: "x", name: "x", note: nil, isSelected: true, status: status, message: nil, replaced: replaced)
        }
        XCTAssertEqual(row(replaced: true, status: .confirmed).resultTitle, String(localized: "已替换并核对"))
        XCTAssertEqual(row(replaced: false, status: .confirmed).resultTitle, MultiBoardFaceSaveCoordinator.Status.confirmed.title)
        XCTAssertEqual(row(replaced: true, status: .failed).resultTitle, MultiBoardFaceSaveCoordinator.Status.failed.title)
        XCTAssertNil(row(replaced: true, status: nil).resultTitle)
    }

    // MARK: One presentation, no rebuild while typing

    func testParentRedrawsNeverRebuildTheOpenSheet() async throws {
        try XCTSkipUnless(UIApplication.shared.applicationState == .active,
                          "requires the host app to be foregrounded for real render passes")
        let a = try await destination("host-a.local")
        let b = try await destination("host-b.local")
        let p = presentation([a, b], origin: a.id, coordinator: true)
        let ticker = Ticker()
        let host = UIHostingController(rootView: SaveHost(ticker: ticker, controller: makeController(p)))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        self.window = window
        window.rootViewController = host
        window.isHidden = false
        window.makeKeyAndVisible()
        try await Task.sleep(nanoseconds: 3_000_000_000) // focus, keyboard and sizing settle

        let presented = try XCTUnwrap(host.presentedViewController, "the sheet is one presentation")
        let before = FaceSaveBodyProbe.sheet
        for _ in 0..<20 {
            ticker.value += 1 // a status refresh invalidating the parent
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        print("[FaceSaveSheet] body evaluations before=\(before) after=\(FaceSaveBodyProbe.sheet)")
        // One late sizing pass is allowed; a body per parent redraw (20 here) is the regression.
        XCTAssertLessThanOrEqual(FaceSaveBodyProbe.sheet, before + 1, "parent redraws must not re-evaluate the sheet")
        XCTAssertTrue(host.presentedViewController === presented)

        // Typing into the name field keeps the same presentation and its text.
        let field = try XCTUnwrap(Self.textField(in: presented.view), "the name field")
        field.text = "Typed name"
        field.sendActions(for: .editingChanged)
        try await Task.sleep(nanoseconds: 300_000_000)
        ticker.value += 1
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(host.presentedViewController === presented, "typing must not re-create the sheet")
        XCTAssertEqual(Self.textField(in: presented.view)?.text, "Typed name", "form state survives redraws")
    }

    private static func textField(in view: UIView) -> UITextField? {
        if let f = view as? UITextField { return f }
        for sub in view.subviews { if let f = textField(in: sub) { return f } }
        return nil
    }

    // MARK: Helpers

    @Observable @MainActor final class Ticker { var value = 0 }

    private struct SaveHost: View {
        let ticker: Ticker
        let controller: FaceSaveController
        @State private var shown: FaceSaveController?
        var body: some View {
            Text("\(ticker.value)")
                .onAppear { shown = controller }
                .sheet(item: $shown) { c in FaceSaveSheet(controller: c) }
        }
    }

    private func makeController(_ p: FaceSavePresentation) -> FaceSaveController {
        let storage = DraftStorage(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        return FaceSaveController(presentation: p, model: ControlViewModel(draftStorage: storage),
                                  faceLibrary: FaceLibraryModel(),
                                  multiSave: MultiBoardFaceSaveCoordinator(storage: storage),
                                  sessions: BoardSessionStore(), adopt: {})
    }

    private func destination(_ host: String) async throws -> FrozenFaceSaveDestination {
        let transport = FakeRinaTransport(kind: .wifi(host: host, port: RinaLinkConstants.tcpPort))
        transport.commandReply = ["ok": true, "bootId": "1234abcd", "caps": ["faces_conditional_v1"]]
        let connection = BoardConnection()
        let ok = await connection.connect(using: transport)
        XCTAssertTrue(ok)
        boards.append(connection)
        return try XCTUnwrap(FrozenFaceSaveDestination(name: host, connection: connection))
    }

    private func presentation(_ destinations: [FrozenFaceSaveDestination], origin: String?, coordinator: Bool,
                              offersOverwrite: Bool = false) -> FaceSavePresentation {
        FaceSavePresentation(title: "t", initialName: "Face", frame: PackedFrame(), faceID: nil, boardSource: nil,
                             connection: destinations[0].connection, destinations: destinations, originID: origin,
                             offersOverwrite: offersOverwrite, isReconciling: false, snapshotNew: nil,
                             snapshotOverwrite: nil, usesCoordinator: coordinator, opensInResults: false)
    }
}
