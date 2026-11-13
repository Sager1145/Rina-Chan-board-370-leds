import XCTest
import RinaCore
@testable import RinaBoard

/// M17 of the independent review: the editor's live preview goes on to a
/// member that drops and comes back (design 3.5, frame streams). A hand-sent
/// face is not replayed, but the next edit reaches every board of the scope
/// that shows a plain face.
@MainActor
final class LivePreviewRejoinTests: XCTestCase {
    private var rig: PageRig!

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    func testTheNextEditReachesAMemberThatDroppedAndCameBack() async throws {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ["AAAA", "BBBB"] {
            await rig.boards.connect(id)
            try await rig.boards.connection(id).sendManualFrame(ledFrame(3), reason: "test")
        }
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.look(at: "AAAA")
        let a = rig.current

        rig.editor.toggle(led: 10, connection: a)
        await waitUntilTrue("the first edit never reached both boards") {
            rig.boards.frames("AAAA").count == 2 && rig.boards.frames("BBBB").count == 2
        }

        rig.boards.drop("BBBB")
        rig.editor.toggle(led: 11, connection: a)
        await waitUntilTrue("A never got the edit made while B was away") { rig.boards.frames("AAAA").count == 3 }

        let wire = await rig.boards.bringBack("BBBB")
        await rig.settle()
        XCTAssertTrue(wire.receivedFrameBytes.isEmpty, "coming back sends nothing by itself")

        rig.editor.toggle(led: 12, connection: a)
        await waitUntilTrue("the edit never reached the member that came back") { wire.receivedFrameBytes.count == 1 }
        XCTAssertEqual(rig.boards.frames("AAAA").count, 4)
    }
}
