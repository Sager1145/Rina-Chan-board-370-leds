import XCTest
@testable import RinaCore

final class GroupRunModeTests: XCTestCase {
    func testStitchOnTextIsStitched() {
        let mode = GroupRunMode.decide(savedAsStitch: true, stitchEngaged: true, page: .text)
        XCTAssertEqual(mode, GroupRunMode(label: .stitched, note: nil, warning: nil))
    }

    func testMirrorGroupIsSyncedOnTextWithoutNote() {
        let mode = GroupRunMode.decide(savedAsStitch: false, stitchEngaged: false, page: .text)
        XCTAssertEqual(mode, GroupRunMode(label: .synced, note: nil, warning: nil))
    }

    func testOtherPagesAreSyncedWithNote() {
        for page in ContentPage.allCases where page != .text {
            for stitch in [true, false] {
                let mode = GroupRunMode.decide(savedAsStitch: stitch, stitchEngaged: false, page: page)
                XCTAssertEqual(mode.label, .synced)
                XCTAssertEqual(mode.note, .syncedOnly)
                XCTAssertNil(mode.warning)
            }
        }
    }

    func testEngagedStitchWarnsOnOtherPages() {
        let mode = GroupRunMode.decide(savedAsStitch: true, stitchEngaged: true, page: .lipSync)
        XCTAssertEqual(mode.warning, .leavesStitch)
        XCTAssertEqual(mode.label, .synced, "titled for what this page does, so it agrees with the note; the warning says the stitch is running")
        XCTAssertEqual(mode.note, .syncedOnly)
        XCTAssertNil(GroupRunMode.decide(savedAsStitch: false, stitchEngaged: true, page: .video).warning)
    }

    func testRowWithoutPageShowsSavedLayout() {
        XCTAssertEqual(GroupRunMode.decide(savedAsStitch: true, stitchEngaged: false, page: nil).label, .stitched)
        XCTAssertEqual(GroupRunMode.decide(savedAsStitch: false, stitchEngaged: false, page: nil).label, .synced)
        XCTAssertNil(GroupRunMode.decide(savedAsStitch: true, stitchEngaged: true, page: nil).note)
    }
}
