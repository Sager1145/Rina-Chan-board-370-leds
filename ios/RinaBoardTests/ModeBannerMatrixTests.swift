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

    private func make(_ surface: Surface, _ boards: [B]) -> (ModeBanner, ModeBannerPresentation) {
        let banner = ModeBanner.resolve(page: surface.page, boards: boards)
        // The title the page computes for one connected board (no question
        // unless a stitch is left or another device's run is taken over).
        let title = ModeSwitchText.switchTitle(surface.page, asks: banner.leavesStitch || banner.takesOver,
                                               leavesStitch: banner.leavesStitch, takesOver: banner.takesOver)
        return (banner, ModeBannerPresentation.make(banner: banner, page: surface.page,
                                                    hasAction: surface.hasAction, switchTitle: title))
    }

    // MARK: The wording table, written out

    /// What a board in each state is doing, as the predicate after "面板".
    private func sentence(_ state: String) -> String {
        switch state {
        case "idle": return String(localized: "正在显示表情 · 空闲")
        case "manual": return String(localized: "正在显示表情 · 手动")
        case "firmware auto": return String(localized: "正在自动轮播表情 · 每 \("3") 秒")
        case "synced cycle": return String(localized: "正在与其他面板同步轮播表情")
        case "text scroll": return String(localized: "正在滚动文字")
        case "stitched": return String(localized: "正在与另外 \(1) 块面板拼接滚动文字")
        case "lip sync": return String(localized: "正在口型同步")
        case "performance": return String(localized: "正在演出")
        case "video": return String(localized: "正在播放视频")
        default: preconditionFailure(state)
        }
    }

    /// The states each page shows as its own, so its banner stays neutral.
    private func isOwn(_ state: String, page: ContentPage) -> Bool {
        switch page {
        case .control: return ["idle", "manual", "firmware auto", "synced cycle"].contains(state)
        case .text: return ["text scroll", "stitched"].contains(state)
        case .lipSync: return state == "lip sync"
        case .performance: return state == "performance"
        case .video: return state == "video"
        }
    }

    private func modeName(_ page: ContentPage) -> String {
        switch page {
        case .control: return String(localized: "表情模式")
        case .text: return String(localized: "文字滚动模式")
        case .lipSync: return String(localized: "口型同步模式")
        case .performance: return String(localized: "演出模式")
        case .video: return String(localized: "视频模式")
        }
    }

    private func buttonTitle(_ page: ContentPage, _ kind: String) -> String {
        switch (kind, page) {
        case ("switch", .control): return String(localized: "切换到表情并显示")
        case ("switch", .text): return String(localized: "切换到文字滚动并发送")
        case ("switch", .lipSync): return String(localized: "切换到口型同步并开始")
        case ("switch", .performance): return String(localized: "切换到演出并播放")
        case ("switch", .video): return String(localized: "切换到视频并播放")
        case ("leave", .control): return String(localized: "让此面板离开拼接并显示") + "…"
        case ("leave", .text): return String(localized: "让此面板离开拼接并发送") + "…"
        case ("leave", .lipSync): return String(localized: "让此面板离开拼接并开始") + "…"
        case ("leave", .performance): return String(localized: "让此面板离开拼接并播放") + "…"
        case ("leave", .video): return String(localized: "让此面板离开拼接并播放") + "…"
        case ("takeOver", .control): return String(localized: "接管并显示") + "…"
        case ("takeOver", .text): return String(localized: "接管并发送") + "…"
        case ("takeOver", .lipSync): return String(localized: "接管并开始") + "…"
        case ("takeOver", .performance), ("takeOver", .video): return String(localized: "接管并播放") + "…"
        default: preconditionFailure("\(kind)")
        }
    }

    private struct Expected {
        var tone: ModeBanner.Tone
        var headline: String
        var consequence = ""
        var switchTitle: String?
        var takeOver = false
        var connect = false
    }

    private func expected(_ surface: Surface, _ state: String) -> Expected {
        let page = surface.page
        if state == "offline" {
            return Expected(tone: .notConnected, headline: String(localized: "未连接面板"), connect: true)
        }
        if state == "reading" {
            return Expected(tone: .reading, headline: String(localized: "正在读取面板状态…"))
        }
        if state == "other device" {
            let headline = String(localized: "另一台设备正在播放同步时间线")
            if page == .text {
                return Expected(tone: .lockedByOtherDevice, headline: headline,
                                consequence: String(localized: "这些面板正在播放另一台设备发起的同步时间线。"),
                                takeOver: true)
            }
            return Expected(tone: .lockedByOtherDevice, headline: headline,
                            consequence: String(localized: "接管会停止另一台设备的播放，并切换到\(modeName(page))；本页的内容还没有发送。"),
                            switchTitle: surface.hasAction ? buttonTitle(page, "takeOver") : nil)
        }
        let headline = String(localized: "面板\(sentence(state))")
        if isOwn(state, page: page) {
            return Expected(tone: .neutral, headline: headline)
        }
        if state == "stitched" {
            return Expected(tone: .switchNeeded, headline: headline,
                            consequence: String(localized: "在本页操作会让它离开拼接，并切换到\(modeName(page))；本页的内容还没有发送。"),
                            switchTitle: surface.hasAction ? buttonTitle(page, "leave") : nil)
        }
        return Expected(tone: .switchNeeded, headline: headline,
                        consequence: String(localized: "在本页操作会把它切换到\(modeName(page))；本页的内容还没有发送。"),
                        switchTitle: surface.hasAction ? buttonTitle(page, "switch") : nil)
    }

    private var allStates: [(name: String, board: B)] {
        states + [("reading", B(id: "A", name: "A", mode: .unknown))]
    }

    /// 6 surfaces x 12 states: every cell's tone, headline, consequence, button
    /// title and the takeover and connect buttons against written-out text.
    func testEveryCellOfThePageByStateMatrixSaysAndOffersWhatTheTableSays() {
        for surface in surfaces {
            for (name, board) in allStates {
                let cell = "\(surface.name) / \(name)"
                let (banner, presentation) = make(surface, [board])
                let want = expected(surface, name)
                XCTAssertEqual(banner.tone, want.tone, cell)
                XCTAssertEqual(presentation.headline, want.headline, cell)
                XCTAssertEqual(presentation.consequence, want.consequence, cell)
                XCTAssertEqual(presentation.switchTitle, want.switchTitle, cell)
                XCTAssertEqual(presentation.showsTakeOver, want.takeOver, cell)
                XCTAssertEqual(presentation.showsConnect, want.connect, cell)
                XCTAssertEqual(presentation.isWarning, !want.consequence.isEmpty, cell)
            }
        }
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
