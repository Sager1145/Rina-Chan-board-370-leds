import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// A1/A2/A8: the banner is built from what real boards report. The page x
/// state decision itself is pinned in RinaCore's `ModeBannerTests`; these
/// tests pin that every state a real board can be in reaches it, that the
/// wording table covers every state for every page, and that each window
/// shows the banner once.
@MainActor
final class ModeBannerPageTests: XCTestCase {
    private var rig: PageRig!

    override func setUp() async throws {
        BoardStatusProbe.reset()
    }

    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    private func makeRig(_ ids: [String] = ["AAAA"]) async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ids { await rig.boards.connect(id) }
        rig.look(at: ids[0])
        return rig
    }

    private func activity(_ rig: PageRig, _ page: ContentPage = .control, board: String = "AAAA") -> BoardActivity? {
        rig.scope.refresh()
        return rig.scope.banner(for: page).lines.first { $0.id == FakeBoardIdentity.uuid(board) }?.activity
    }

    // MARK: Real states reach the banner

    func testManualFaceAndIdle() async throws {
        let rig = try await makeRig()
        XCTAssertEqual(activity(rig), .idle)
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        XCTAssertEqual(activity(rig), .manualFace)
        XCTAssertEqual(rig.scope.banner(for: .control).tone, .neutral)
        XCTAssertEqual(rig.scope.banner(for: .text).tone, .switchNeeded)
    }

    func testFirmwareAutoIsNotTheSyncedCycle() async throws {
        let rig = try await makeRig()
        rig.boards.transport("AAAA").rendererMode = "auto"
        rig.boards.transport("AAAA").rendererAutoIntervalMs = 3_000
        _ = try await rig.boards.connection("AAAA").getStatus()
        XCTAssertEqual(activity(rig), .firmwareAuto(intervalMs: 3_000))
    }

    func testTheSyncedCycleIsItsOwnState() async throws {
        let rig = try await makeRig()
        rig.faceLibrary.faceDocument = FaceDocument(faces: [
            SavedFace(id: "a", name: "A", type: .default, frameBytes: ledFrame(0).bytes.map(Int.init), order: 1),
            SavedFace(id: "b", name: "B", type: .custom, frameBytes: ledFrame(1).bytes.map(Int.init), order: 2),
        ])
        XCTAssertTrue(rig.cycle.start(by: .user, around: rig.current))
        let found = activity(rig)
        guard case .syncedCycle = found else { return XCTFail("\(String(describing: found))") }
        XCTAssertEqual(rig.scope.banner(for: .control).tone, .neutral)
    }

    func testATextScrollAndALeftBoard() async throws {
        let rig = try await makeRig()
        rig.text.text = "Rina"
        try await rig.scrollText(on: "AAAA")
        XCTAssertEqual(activity(rig), .textScroll)
        XCTAssertEqual(rig.scope.banner(for: .text).tone, .neutral)
        XCTAssertEqual(rig.scope.banner(for: .control).tone, .switchNeeded)
        rig.boards.drop("AAAA")
        await rig.settle()
        XCTAssertEqual(rig.scope.banner(for: .control).tone, .notConnected)
    }

    func testAnotherDevicesTimelineIsLocked() async throws {
        let rig = try await makeRig()
        rig.boards.transport("AAAA").rendererFields = [
            "firmwareScrollActive": true, "firmwareScrollPaused": false, "scrollLoop": true, "groupTimed": true,
            "scrollTimelineId": "other-device"
        ]
        _ = try await rig.boards.connection("AAAA").getStatus()
        _ = try await rig.boards.connection("AAAA").getPreviewSync()
        rig.scope.refresh()
        for page in ContentPage.allCases {
            XCTAssertEqual(rig.scope.banner(for: page).tone, .lockedByOtherDevice, "\(page)")
        }
    }

    // MARK: A2: one wording table, every state, every page

    func testEveryStateHasASentenceAChipAndEveryPageAButtonTitle() {
        let activities: [BoardActivity] = [
            .idle, .manualFace, .firmwareAuto(intervalMs: 3_000), .firmwareAuto(intervalMs: nil),
            .syncedCycle(intervalMs: nil), .textScroll, .syncedText,
            .stitched(slot: 0, size: 2, phase: .playing), .stitched(slot: 0, size: nil, phase: .playing),
            .stitched(slot: 1, size: 3, phase: .paused), .stitched(slot: 1, size: 3, phase: .preparing),
            .lipSync, .performance, .video, .otherDeviceTimeline, .offline, .reading, .liveStream, .debug
        ]
        for activity in activities {
            XCTAssertFalse(ModeSwitchText.sentence(activity).isEmpty, "\(activity)")
            XCTAssertFalse(ModeSwitchText.chip(activity).isEmpty, "\(activity)")
            XCTAssertFalse(ModeSwitchText.sentence(activity).contains("(s)"), "\(activity)")
        }
        for page in ContentPage.allCases {
            for (stitch, takeOver) in [(false, false), (true, false), (false, true)] {
                for asks in [false, true] {
                    let title = ModeSwitchText.switchTitle(page, asks: asks, leavesStitch: stitch, takesOver: takeOver)
                    XCTAssertFalse(title.isEmpty, "\(page)")
                    XCTAssertEqual(title.hasSuffix("…"), asks, "the ellipsis says a confirmation follows: \(title)")
                }
            }
        }
    }

    func testTheStitchSentenceNamesTheOtherBoards() {
        let sentence = ModeSwitchText.sentence(.stitched(slot: 0, size: 3, phase: .playing))
        XCTAssertTrue(sentence.contains("2"), sentence)
    }

    // MARK: Once per window

    func testTheBannerIsShownOncePerWindowOnEveryPageLayout() async throws {
        let rig = try await makeRig()
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        try rig.mount(List { BoardStateCard(page: .control, action: {}) })
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 1)
        XCTAssertEqual(BoardStatusProbe.count("banner"), 0, "the mode line already says what a neutral banner would")
        XCTAssertEqual(BoardStatusProbe.count("notice"), 0, "a neutral banner is not a warning")
    }

    /// G3: a notice about boards in one other mode does not open with a
    /// headline that repeats the mode line above it.
    func testASwitchNoticeDoesNotRepeatTheModeLineInAHeadline() async throws {
        let rig = try await makeRig()
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        try rig.mount(List { BoardStateCard(page: .text, action: {}) })
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 1)
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1)
        XCTAssertEqual(BoardStatusProbe.count("headline"), 0)
    }

    /// G3: boards in another device's timeline are said so once, on the
    /// board's own line; the notice opens with no headline saying it again.
    func testALockedNoticeOverListedBoardsHasNoHeadline() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        rig.boards.transport("AAAA").rendererFields = [
            "firmwareScrollActive": true, "firmwareScrollPaused": false, "scrollLoop": true, "groupTimed": true,
            "scrollTimelineId": "other-device"
        ]
        _ = try await rig.boards.connection("AAAA").getStatus()
        _ = try await rig.boards.connection("AAAA").getPreviewSync()
        rig.look(at: "AAAA")
        rig.boards.connection("BBBB").disconnect()
        rig.scope.refresh()
        XCTAssertEqual(rig.scope.banner(for: .control).tone, .lockedByOtherDevice)
        try rig.mount(List { BoardStateCard(page: .control, action: {}) })
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("boardLine"), 2)
        XCTAssertEqual(BoardStatusProbe.count("headline"), 0)
    }

    func testAMismatchIsTheBannerWithItsWarningNotASecondItem() async throws {
        let rig = try await makeRig()
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        try rig.mount(List { BoardStateCard(page: .text, action: {}) }
            .environment(\.boardStatusOwner, .controlCenter))
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("banner"), 1)
        XCTAssertEqual(BoardStatusProbe.count("notice"), 1)
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 0, "the control centre owns the name row")
    }

    func testAMixedScopeListsOneLinePerBoardAndNoSecondNameRow() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        try await rig.boards.connection("AAAA").sendManualFrame(ledFrame(3), reason: "test")
        rig.text.text = "Rina"
        try await rig.scrollText(on: "BBBB")
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.look(at: "AAAA")
        rig.scope.refresh()
        XCTAssertEqual(rig.scope.banner(for: .control).tone, .mixed)
        try rig.mount(List { BoardStateCard(page: .control, action: {}) })
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("boardLine"), 2)
        XCTAssertEqual(BoardStatusProbe.count("modeLine"), 0)
        XCTAssertEqual(BoardStatusProbe.count("banner"), 1)
    }

    /// G3: with the boards listed, each line is its board's one statement and
    /// no headline repeats it (two boards in one mode, one headline before).
    func testListedBoardsAreNotSummarisedAgainByAHeadline() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.look(at: "AAAA")
        rig.boards.connection("BBBB").disconnect()
        rig.scope.refresh()
        try rig.mount(List { BoardStateCard(page: .control, action: {}) })
        await rig.settle()
        XCTAssertEqual(BoardStatusProbe.count("boardLine"), 2)
        XCTAssertEqual(BoardStatusProbe.count("headline"), 0)
    }

    // MARK: A9

    func testOnlyTheTextPageDrawsAGroupSideBySide() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        rig.scope.refresh()
        for page in ContentPage.allCases {
            XCTAssertEqual(rig.scope.previewKind(for: page), .single, "single target, \(page)")
        }
        for mode in [BoardGroup.Mode.mirror, .stitched] {
            try rig.boards.target(["AAAA", "BBBB"], mode: mode)
            rig.scope.refresh()
            for page in ContentPage.allCases {
                // Only a stitched set is drawn as one wide display; a mirror
                // group shows one board, on the text page too (D-a).
                XCTAssertEqual(rig.scope.previewKind(for: page), page == .text && mode == .stitched ? .sideBySide : .single,
                               "\(mode), \(page)")
            }
        }
    }

    /// B8: one board in view that plays a stitch shows the stitched
    /// playback on the text page (and only there).
    func testSingleTargetThatPlaysAStitchDrawsItSideBySideOnTheTextPageOnly() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        try await rig.boards.coordinator.play(group: group, text: "AB", fps: 10, loop: true)
        rig.boards.selection.target = .single
        rig.look(at: "AAAA")
        rig.scope.refresh()
        XCTAssertEqual(rig.boards.coordinator.engagedGroup(containing: FakeBoardIdentity.uuid("AAAA"))?.id, group.id)
        for page in ContentPage.allCases {
            XCTAssertEqual(rig.scope.previewKind(for: page), page == .text ? .sideBySide : .single, "\(page)")
        }
        await rig.boards.coordinator.stop(group: group)
        rig.scope.refresh()
        XCTAssertEqual(rig.scope.previewKind(for: .text), .single, "after Stop the board shows its own picture")
    }

    // MARK: A2: one wording table

    func testConfirmationAndSettingsWordingSeparatesTheScrollStatesLikeTheBanner() {
        let words = [OutputArbitration.BoardMode.textScroll, .syncedText, .observedTimeline,
                     .stitched(slot: 0, phase: .playing)].map { ModeSwitchText.activity($0) }
        XCTAssertEqual(Set(words).count, words.count, "\(words)")
        XCTAssertEqual(ModeSwitchText.activity(.textScroll), ModeSwitchText.sentence(.textScroll))
        XCTAssertEqual(ModeSwitchText.activity(.offline), "")
        XCTAssertEqual(ModeSwitchText.activity(.auto, isSyncedCycle: true),
                       ModeSwitchText.sentence(.syncedCycle(intervalMs: nil)))
    }
}
