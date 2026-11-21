import XCTest
@testable import RinaBoard

@MainActor
final class BootLoaderModelTests: XCTestCase {
    /// The tabs stay out of the hierarchy while the loader first breathes,
    /// so a rotation then lays out the loader alone; they mount behind it
    /// once loading is done, and the outro waits for them to draw so its
    /// reveal opens onto the app.
    func testTabsMountBehindTheLoaderAndTheOutroWaitsForThem() async throws {
        let model = BootLoaderModel()
        model.markLoadingComplete()
        model.start(reduceMotion: false)
        XCTAssertFalse(model.allowsContentMount, "Tabs must not mount on the loader's first frames")

        try await waitUntil(timeout: 1) { model.allowsContentMount }
        guard case .breathing = model.phase else { return XCTFail("Tabs mount while breathing, got \(model.phase)") }

        try await Task.sleep(for: .seconds(0.8))
        guard case .breathing = model.phase else { return XCTFail("Outro must wait for the tabs, got \(model.phase)") }

        model.markContentMounted()
        // At most `maxPeakWait` (0.45 s) to the next halo peak.
        try await waitUntil(timeout: 1) {
            if case .outro = model.phase { return true }
            return false
        }
    }

    /// A first page that never reports must not strand the user.
    func testOutroProceedsIfTheTabsNeverReport() async throws {
        let model = BootLoaderModel()
        model.markLoadingComplete()
        model.start(reduceMotion: false)
        try await waitUntil(timeout: 1 + BootLoaderModel.maxContentMountWait + 0.6) {
            if case .outro = model.phase { return true }
            return false
        }
    }

    /// Launch loading still holds the outro, and therefore the tabs.
    func testContentWaitsForLaunchLoading() async throws {
        let model = BootLoaderModel()
        model.start(reduceMotion: false)
        try await Task.sleep(for: .seconds(1.2))
        guard case .breathing = model.phase else { return XCTFail("Outro must wait for loading, got \(model.phase)") }
        XCTAssertFalse(model.allowsContentMount)

        model.markLoadingComplete()
        try await waitUntil(timeout: 2) { model.allowsContentMount }
    }

    /// A replay runs over the already-mounted tabs: they never unmount.
    func testReplayKeepsContentMounted() async throws {
        let model = BootLoaderModel()
        model.markLoadingComplete()
        model.start(reduceMotion: false)
        try await waitUntil(timeout: 2) { model.allowsContentMount }
        model.markContentMounted()

        model.replay()
        XCTAssertTrue(model.allowsContentMount)
        guard case .breathing = model.phase else { return XCTFail("Replay should breathe again, got \(model.phase)") }
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool,
                           file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            if Date() > deadline { return XCTFail("Timed out after \(timeout) s", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
