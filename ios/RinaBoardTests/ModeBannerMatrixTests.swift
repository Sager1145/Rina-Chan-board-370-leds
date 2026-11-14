import SwiftUI
import XCTest
import RinaCore
@testable import RinaBoard

/// A8: what the banner SAYS and OFFERS, for each of the six surfaces (the five
/// content pages and the face-library sheet, which has no main button) in each
/// of the eleven states of the wording table. The tone alone is pinned in
/// RinaCore; this pins the headline, the consequence, the switch button and its
/// ellipsis, the takeover button and the connect button.
@MainActor
final class ModeBannerMatrixTests: XCTestCase {
    private typealias B = PageModeStatus.Board

    private struct Surface {
        let name: String
        let page: ContentPage
        let hasAction: Bool
    }

    private let surfaces: [Surface] = [
        Surface(name: "control", page: .control, hasAction: true),
        Surface(name: "face library", page: .control, hasAction: false),
        Surface(name: "text", page: .text, hasAction: true),
        Surface(name: "lipSync", page: .lipSync, hasAction: true),
        Surface(name: "performance", page: .performance, hasAction: true),
        Surface(name: "video", page: .video, hasAction: true),
    ]

    private let states: [(name: String, board: B)] = [
        ("idle", B(id: "A", name: "A", mode: .idle)),
        ("manual", B(id: "A", name: "A", mode: .manualFace)),
        ("firmware auto", B(id: "A", name: "A", mode: .auto, autoIntervalMs: 3000)),
        ("synced cycle", B(id: "A", name: "A", mode: .auto, isSyncedCycle: true)),
        ("text scroll", B(id: "A", name: "A", mode: .textScroll)),
        ("stitched", B(id: "A", name: "A", mode: .stitched(slot: 0, phase: .playing), stitchSize: 2)),
        ("lip sync", B(id: "A", name: "A", mode: .lipSync)),
        ("performance", B(id: "A", name: "A", mode: .performance)),
        ("video", B(id: "A", name: "A", mode: .video)),
        ("other device", B(id: "A", name: "A", mode: .observedTimeline)),
        ("offline", B(id: "A", name: "A", mode: .offline)),
    ]

    private func make(_ surface: Surface, _ boards: [B], title: String? = "按钮") -> (ModeBanner, ModeBannerPresentation) {
        let banner = ModeBanner.resolve(page: surface.page, boards: boards)
        return (banner, ModeBannerPresentation.make(banner: banner, page: surface.page,
                                                    hasAction: surface.hasAction, switchTitle: title))
    }

    func testEveryCellHasAHeadlineThatMatchesItsToneAndNeverThePlaceholder() {
        for surface in surfaces {
            for (name, board) in states {
                let (banner, presentation) = make(surface, [board])
                let cell = "\(surface.name) / \(name)"
                switch banner.tone {
                case .neutral:
                    XCTAssertEqual(presentation.headline,
                                   banner.activity.map { ModeSwitchText.headline($0, boards: 1) } ?? "", cell)
                case .notConnected: XCTAssertEqual(presentation.headline, String(localized: "未连接面板"), cell)
                case .reading: XCTAssertEqual(presentation.headline, String(localized: "正在读取面板状态…"), cell)
                case .lockedByOtherDevice: XCTAssertEqual(presentation.headline, String(localized: "另一台设备正在播放同步时间线"), cell)
                case .switchNeeded:
                    XCTAssertEqual(presentation.headline, ModeSwitchText.headline(banner.activity!, boards: 1), cell)
                case .mixed: XCTFail("one board cannot be mixed: \(cell)")
                }
                XCTAssertFalse(presentation.headline.isEmpty, cell)
                XCTAssertFalse(presentation.headline.contains("(s)"), cell)
                XCTAssertFalse(presentation.consequence.contains("(s)"), cell)
            }
        }
    }

    func testTheSwitchButtonExistsExactlyWhereABoardWouldSwitchAndThePageHasAnAction() {
        for surface in surfaces {
            for (name, board) in states {
                let (banner, presentation) = make(surface, [board])
                let expected = surface.hasAction && !banner.switching.isEmpty
                XCTAssertEqual(presentation.switchTitle != nil, expected, "\(surface.name) / \(name)")
                if expected { XCTAssertEqual(presentation.switchTitle, "按钮") }
            }
        }
    }

    func testTheTakeOverButtonIsOnlyOnTheTextPageLockedByAnotherDevice() {
        for surface in surfaces {
            for (name, board) in states {
                let (banner, presentation) = make(surface, [board])
                XCTAssertEqual(presentation.showsTakeOver, banner.tone == .lockedByOtherDevice && surface.page == .text,
                               "\(surface.name) / \(name)")
            }
        }
    }

    func testTheConnectButtonIsOnlyOnTheNotConnectedBanner() {
        for surface in surfaces {
            for (name, board) in states {
                let (banner, presentation) = make(surface, [board])
                XCTAssertEqual(presentation.showsConnect, banner.tone == .notConnected, "\(surface.name) / \(name)")
            }
        }
    }

    func testOnlyWarningTonesCarryAConsequence() {
        for surface in surfaces {
            for (name, board) in states {
                let (banner, presentation) = make(surface, [board])
                let warns = [.switchNeeded, .mixed, .lockedByOtherDevice].contains(banner.tone)
                XCTAssertEqual(presentation.isWarning, warns, "\(surface.name) / \(name)")
                XCTAssertEqual(!presentation.consequence.isEmpty, warns, "\(surface.name) / \(name)")
            }
        }
    }

    /// Fixed expectations, so a change to the formula itself cannot go unseen.
    func testFlagsOfFixedCellsAreWrittenOutNotDerived() {
        func flags(_ page: ContentPage, _ mode: OutputArbitration.BoardMode) -> (Bool, Bool, Bool) {
            let banner = ModeBanner.resolve(page: page, boards: [B(id: "A", name: "A", mode: mode)])
            let p = ModeBannerPresentation.make(banner: banner, page: page, hasAction: true, switchTitle: "按钮")
            return (p.isWarning, p.showsTakeOver, p.showsConnect)
        }
        XCTAssertTrue(flags(.text, .observedTimeline) == (true, true, false))
        XCTAssertTrue(flags(.video, .observedTimeline) == (true, false, false))
        XCTAssertTrue(flags(.text, .offline) == (false, false, true))
        XCTAssertTrue(flags(.lipSync, .offline) == (false, false, true))
        XCTAssertTrue(flags(.text, .textScroll) == (false, false, false))
        XCTAssertTrue(flags(.lipSync, .textScroll) == (true, false, false))
    }

    func testTwoBoardsInDifferentModesAreMixedAndSayHowManyAreOff() {
        let boards = [B(id: "A", name: "A", mode: .manualFace), B(id: "B", name: "B", mode: .textScroll)]
        for surface in surfaces {
            let (banner, presentation) = make(surface, boards)
            XCTAssertEqual(banner.tone, .mixed, surface.name)
            XCTAssertEqual(presentation.headline, String(localized: "\(2) 块面板处于不同模式"), surface.name)
            XCTAssertEqual(presentation.switchTitle != nil, surface.hasAction, surface.name)
        }
    }

    func testAStitchMemberTellsThePageItsLeavingTheStitch() {
        let boards = [B(id: "A", name: "A", mode: .stitched(slot: 0, phase: .playing), stitchSize: 2)]
        let (banner, presentation) = make(surfaces[0], boards)
        XCTAssertTrue(banner.leavesStitch)
        XCTAssertEqual(presentation.consequence,
                       ModeSwitchText.consequence(.control, count: 1, leavesStitch: true, takesOver: false))
    }
}

/// A8, with real scopes: the ellipsis on the switch title follows the number of
/// connected boards, and a mounted card shows what its presentation says.
@MainActor
final class ModeBannerScopeTests: XCTestCase {
    private var rig: PageRig!

    override func setUp() async throws { BoardStatusProbe.reset() }
    override func tearDown() async throws {
        rig?.unmount()
        rig = nil
    }

    private func makeRig(_ ids: [String]) async throws -> PageRig {
        let rig = PageRig(defaults: makeIsolatedDefaults())
        self.rig = rig
        for id in ids {
            await rig.boards.connect(id)
            try await rig.boards.connection(id).sendManualFrame(ledFrame(3), reason: "test")
        }
        rig.look(at: ids[0])
        rig.scope.refresh()
        return rig
    }

    func testOneConnectedBoardSwitchesWithoutAQuestionAndTwoAsk() async throws {
        let one = try await makeRig(["AAAA"])
        let single = try XCTUnwrap(one.scope.presentation(for: .text, hasAction: true).switchTitle)
        XCTAssertFalse(single.hasSuffix("…"), single)
        one.unmount()
        let two = try await makeRig(["AAAA", "BBBB"])
        let pair = try XCTUnwrap(two.scope.presentation(for: .text, hasAction: true).switchTitle)
        XCTAssertTrue(pair.hasSuffix("…"), pair)
        XCTAssertNil(two.scope.presentation(for: .text, hasAction: false).switchTitle, "the face library has no button")
    }

    func testAMountedCardShowsTheNoticeOnEveryPageThatWouldSwitchTheBoard() async throws {
        for page in [ContentPage.text, .lipSync, .performance, .video] {
            BoardStatusProbe.reset()
            let rig = try await makeRig(["AAAA"])
            try rig.mount(List { BoardStateCard(page: page, action: {}) })
            await rig.settle()
            XCTAssertEqual(BoardStatusProbe.count("notice"), 1, "\(page)")
            rig.unmount()
        }
    }
}
