import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// Every confirmation and error notice is sized to its content, through the
/// one shared presenter (owner, round 1: the Mac mode-switch popup was a tall,
/// mostly empty sheet of about 335 x 370 pt). On iPhone and iPad it is a
/// system alert; on Mac Catalyst it is a sheet that fits its text.
@MainActor
final class DialogSizingTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    private func makeRig() async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB"] {
            await rig.boards.connect(id)
            try await rig.boards.connection(id).sendManualFrame(ledFrame(3), reason: "test")
        }
        rig.look(at: "AAAA")
        try rig.mount(Color.clear.confirmationHost())
        return rig
    }

    private func presented(_ rig: PageRig) async throws -> UIViewController {
        await waitUntilTrue("no dialog came up", timeout: 10) {
            rig.hostController?.presentedViewController.map { !$0.isBeingPresented } ?? false
        }
        let dialog = try XCTUnwrap(rig.hostController?.presentedViewController)
        dialog.view.layoutIfNeeded()
        return dialog
    }

    func testModeSwitchConfirmationFitsItsContent() async throws {
        let rig = try await makeRig()
        rig.confirmations.request(.startLipSync) {}
        XCTAssertNotNil(rig.confirmations.pending)
        let dialog = try await presented(rig)
        #if targetEnvironment(macCatalyst)
        XCTAssertLessThan(dialog.view.bounds.height, 260, "the Mac dialog must fit its text, was \(dialog.view.bounds.size)")
        XCTAssertLessThan(dialog.view.bounds.width, 560, "was \(dialog.view.bounds.size)")
        #else
        XCTAssertTrue(dialog is UIAlertController, "an alert on iPhone and iPad, was \(type(of: dialog))")
        #endif
        rig.confirmations.cancel()
    }

    func testErrorNoticeFitsItsContent() async throws {
        let rig = try await makeRig()
        rig.confirmations.notice = "状态已变化，请重试"
        let dialog = try await presented(rig)
        #if targetEnvironment(macCatalyst)
        XCTAssertLessThan(dialog.view.bounds.height, 220, "the Mac notice must fit its text, was \(dialog.view.bounds.size)")
        #else
        XCTAssertTrue(dialog is UIAlertController, "was \(type(of: dialog))")
        #endif
        rig.confirmations.notice = nil
    }
}
