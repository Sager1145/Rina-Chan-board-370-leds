import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// The window's error (a failed board read, switch or Control Center send) is
/// a strip in the board-mode notice's place, never an alert: one per window,
/// in the preview's notice slot, or in the Control Center's own list where
/// there is no preview to draw it on.
@MainActor
final class WindowErrorNoticeTests: XCTestCase {
    private var rig: PageRig!

    override func setUp() async throws {
        BoardStatusProbe.reset()
        BoardLayoutProbe.reset()
    }

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    /// The text page over a board showing a face: its mode notice is up.
    private func mountTextPage(split: Bool, errorOnPreview: Bool = true) async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.look(at: "AAAA")
        let page = ScrollTextView().environment(\.windowErrorOnPreview, errorOnPreview)
        #if targetEnvironment(macCatalyst)
        try rig.mount(page.environment(\.macWindowWidth, split ? 1280 : 800))
        #else
        try rig.mount(page.environment(\.duoWorkspace, split))
        #endif
        await rig.settle()
    }

    func testAnErrorTakesTheNoticeSlotWithoutAnAlertAndTheNoticeComesBack() async throws {
        for split in [false, true] {
            BoardStatusProbe.reset()
            BoardLayoutProbe.reset()
            try await mountTextPage(split: split)
            XCTAssertEqual(BoardStatusProbe.count("notice"), 1, "split: \(split)")
            let picture = BoardLayoutProbe.frames["previewPicture"]
            XCTAssertNotNil(picture, "split: \(split)")

            rig.faceLibrary.errorMessage = "读取面板表情失败：测试"
            await rig.settle()
            XCTAssertEqual(BoardStatusProbe.count("errorNotice"), 1, "one error strip per window, split: \(split)")
            // The error holds the preview's strip; the notice and its switch
            // button move into the page's list meanwhile.
            XCTAssertEqual(BoardStatusProbe.count("notice"), 1, "the notice stays in the window, split: \(split)")
            XCTAssertNil(rig.hostController?.presentedViewController, "an error is no alert or sheet, split: \(split)")
            XCTAssertEqual(BoardLayoutProbe.frames["previewPicture"], picture, "the strip moved the preview, split: \(split)")

            rig.faceLibrary.errorMessage = nil
            await rig.settle()
            XCTAssertEqual(BoardStatusProbe.count("errorNotice"), 0, "split: \(split)")
            XCTAssertEqual(BoardStatusProbe.count("notice"), 1, "the mode notice comes back, split: \(split)")
            rig.unmount()
        }
        rig = nil
    }

    /// While the Control Center's own list is up it states the error, so the
    /// preview behind it leaves it out.
    func testThePreviewLeavesTheErrorToAListThatStatesIt() async throws {
        try await mountTextPage(split: false, errorOnPreview: false)
        rig.faceLibrary.errorMessage = "读取面板表情失败：测试"
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("errorNotice"), 0)
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1)
    }

    /// The 表情 page under the Control Center's card: the card's list states
    /// the error, so the page's own narrowing (its face library sheet) never
    /// turns the preview's copy back on.
    func testTheControlPageKeepsThePreviewsCopyOffWhileTheControlCenterIsUp() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.look(at: "AAAA")
        try rig.mount(ControlView().environment(\.windowErrorOnPreview, false))
        await rig.settle()
        rig.faceLibrary.errorMessage = "读取面板表情失败：测试"
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("errorNotice"), 0)
    }

    /// A failed read stays failed once its error is closed (the library is not
    /// shown as empty), and a re-read keeps the error up until it ends.
    func testAFailedReadIsRememberedAndARereadKeepsTheErrorUntilItEnds() async throws {
        let transport = FakeRinaTransport()
        let connection = BoardConnection()
        let connected = await connection.connect(using: transport)
        XCTAssertTrue(connected)
        let model = FaceLibraryModel()
        struct Unreadable: Error {}
        model.boardLibraryDecoder = { _ in throw Unreadable() }
        let failed = await model.reload(connection: connection)
        XCTAssertFalse(failed)
        let message = try XCTUnwrap(model.errorMessage)
        XCTAssertTrue(model.boardReadFailed)
        model.errorMessage = nil
        XCTAssertTrue(model.boardReadFailed, "closing the error does not make the library empty")
        model.errorMessage = message

        model.boardLibraryDecoder = { try FaceLibraryModel.decodeBoardLibrary($0) }
        transport.automaticallyReplies = false
        let reread = Task { await model.reload(connection: connection) }
        try await transport.waitForSent(type: .getFaces, count: 2)
        XCTAssertEqual(model.errorMessage, message, "the error stays up while the board is read again")
        let reply = withUnsafeBytes(of: UInt32(1).littleEndian) { Data($0) } + (try FaceDocument().encoded())
        transport.replyToNext(type: .getFaces, payload: reply)
        let loaded = await reread.value
        XCTAssertTrue(loaded)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.boardReadFailed)
    }

    /// The Control Center on its own (the phone's card, Settings › 面板控制):
    /// the error is the list's first row, not an alert.
    func testTheControlCentersOwnListStatesTheErrorOnce() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        await rig.boards.connect("AAAA")
        rig.look(at: "AAAA")
        try rig.mount(NavigationStack { BoardControlCenterView() })
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("errorNotice"), 0)
        rig.controlCenter.errorMessage = "发送失败：测试"
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("errorNotice"), 1)
        XCTAssertNil(rig.hostController?.presentedViewController, "an error is no alert or sheet")
    }

    func testTheControlCentersErrorComesBeforeTheLibrarysAndClosingClearsEverySource() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        rig.controlCenter.errorMessage = "控制中心"
        rig.faceLibrary.errorMessage = "表情库"
        XCTAssertEqual(WindowError.message(switcher: rig.targetSwitcher, controlCenter: rig.controlCenter,
                                           faceLibrary: rig.faceLibrary), "控制中心")
        rig.controlCenter.errorMessage = nil
        XCTAssertEqual(WindowError.message(switcher: rig.targetSwitcher, controlCenter: rig.controlCenter,
                                           faceLibrary: rig.faceLibrary), "表情库")
        rig.controlCenter.errorMessage = "控制中心"
        WindowError.clear(switcher: rig.targetSwitcher, controlCenter: rig.controlCenter, faceLibrary: rig.faceLibrary)
        XCTAssertNil(rig.controlCenter.errorMessage)
        XCTAssertNil(rig.faceLibrary.errorMessage)
        XCTAssertNil(rig.targetSwitcher.lastErrorMessage)
    }
}
