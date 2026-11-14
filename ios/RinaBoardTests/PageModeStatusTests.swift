import XCTest
import RinaCore
@testable import RinaBoard

/// R1: every page shows the mode of the boards it looks at, and a clear
/// notice when its own action would switch them. Reading it sends nothing.
/// R2: with one connected board that switch asks nothing, on every page.
@MainActor
final class PageModeStatusTests: XCTestCase {
    private var rig: PageRig!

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
        return rig
    }

    func testEveryPageExposesTheBoardsModeAndAMismatchWithoutWritingAnything() async throws {
        let rig = try await makeRig(["AAAA"])
        let before = rig.writes("AAAA")
        for page in ContentPage.allCases {
            let status = rig.scope.modeStatus(for: page)
            XCTAssertEqual(status.units.map(\.mode), [.manualFace], "\(page)")
            XCTAssertEqual(status.mismatch, page != .control, "\(page): a face is the control page's own mode")
        }
        XCTAssertEqual(rig.writes("AAAA"), before, "showing the mode wrote nothing")
    }

    func testModeFollowsTheBoardAndBackOnTheOwnPage() async throws {
        let rig = try await makeRig(["AAAA"])
        try await rig.scrollText(on: "AAAA")
        XCTAssertEqual(rig.scope.modeStatus(for: .text).units.map(\.mode), [.textScroll])
        XCTAssertFalse(rig.scope.modeStatus(for: .text).mismatch)
        XCTAssertTrue(rig.scope.modeStatus(for: .control).mismatch)
    }

    func testAScopeOfSeveralUnitsExposesEachUnitsMode() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        try await rig.scrollText(on: "BBBB")
        try rig.boards.target(["AAAA", "BBBB"], mode: .mirror)
        rig.scope.refresh()
        let status = rig.scope.modeStatus(for: .text)
        XCTAssertEqual(status.summary, .mixed)
        XCTAssertEqual(status.units.count, 2)
        XCTAssertEqual(Set(status.units.map(\.id)), ["AAAA", "BBBB"])
        XCTAssertEqual(status.switching.map(\.id), ["AAAA"])
    }

    func testAStitchedSetIsOneUnit() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        let group = try rig.boards.target(["AAAA", "BBBB"], mode: .stitched)
        rig.scope.refresh()
        let status = rig.scope.modeStatus(for: .text)
        XCTAssertEqual(status.units.count, 1)
        XCTAssertEqual(status.units.first?.name, group.name)
        XCTAssertEqual(status.units.first?.boardIDs.sorted(), ["AAAA", "BBBB"])
    }

    func testWithTwoSavedBoardsAndOneConnectedNoPageActionAsks() async throws {
        let rig = try await makeRig(["AAAA"])
        rig.knownBoards.upsert(KnownBoard(id: "b.local", name: "B", preferredTransport: "wifi", lastHost: "b.local"))
        for action in PageAction.allCases where action.page != .control {
            var ran = false
            rig.confirmations.request(action) { ran = true }
            XCTAssertNil(rig.confirmations.pending, "\(action) asked with one connected board")
            XCTAssertTrue(ran, "\(action)")
        }
    }

    func testWithTwoConnectedBoardsACrossModeActionStillAsks() async throws {
        let rig = try await makeRig(["AAAA", "BBBB"])
        rig.confirmations.request(.sendText) {}
        XCTAssertNotNil(rig.confirmations.pending)
        rig.confirmations.cancel()
    }

    // MARK: Every page mounts the shared mode display

    private func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("RinaBoard/" + path), encoding: .utf8)
    }

    func testEveryPageMountsTheSharedModeDisplay() throws {
        let pages: [(String, String)] = [
            ("Features/Control/ControlView.swift", "BoardStateCard(page: .control"),
            ("Features/Faces/FaceLibraryView.swift", "BoardStateCard(page: .control"),
            ("Features/Text/ScrollTextView.swift", "BoardStateCard(page: .text"),
            ("Features/LipSync/LipSyncView.swift", "BoardStateCard(page: .lipSync"),
            ("Features/PresetLive/PresetLiveView.swift", "BoardStateCard(page: .performance"),
            ("Features/Video/VideoPlayerView.swift", "BoardStateCard(page: .video"),
            ("Features/ControlCenter/BoardControlCenterView.swift", "BoardModeLine("),
            ("Features/Settings/SettingsBoardPicker.swift", "settings.configBoard.mode"),
        ]
        for (path, needle) in pages {
            XCTAssertTrue(try source(path).contains(needle), "\(path) must show the board's mode (\(needle))")
        }
    }
}
