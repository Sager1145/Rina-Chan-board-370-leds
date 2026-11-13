import XCTest

/// Step 2 of the global multi-board design: the output arbiter is the only
/// caller of a board's lease, and every place the app asks it for a board is
/// listed here.
///
/// This reads the app's sources, which only a test on the host can do: the
/// app's own tests run in the simulator. `OutputRequestSiteTests` in the app
/// drives the listed places and checks what each one is granted.
final class OutputLeaseCallSiteTests: XCTestCase {
    /// Files of `ios/RinaBoard` that ask the arbiter for a board, and how
    /// many times. A new request site belongs in this list and in
    /// `OutputRequestSiteTests`.
    private let requestSites = [
        "Features/Control/ControlViewModel.swift": 2,              // send, live preview
        "Features/ControlCenter/BoardControlCenterModel.swift": 2, // auto on/off, previous/next face
        "Features/Debug/DebugViewModel.swift": 5,                  // command, pattern, packed lab, monitor, clear faces
        "Features/Faces/FaceLibraryModel.swift": 2,                // apply a local face, apply a board face
        "Features/LipSync/LipSyncModel.swift": 1,                  // start, also the resume after a reconnect
        "Features/PresetLive/PresetLiveModel.swift": 2,            // play or restore, resume board output
        "Features/Text/TextViewModel.swift": 3,                    // send, adopt a running scroll, transport buttons
        "Features/Video/VideoPlayerModel.swift": 1,                // play, restore, resume board output
        "Services/BoardGroupCoordinator.swift": 5,                 // play, rejoin, three stops of leftover boards
        "Services/GroupAutoCycler.swift": 2,                       // synced cycle, step while it is off
        "Services/GroupControlFanOut.swift": 2,                    // mirror to all sinks, replay to one sink
        "Services/WatchLinkService.swift": 2,                      // auto on/off, previous/next face
    ]

    private static let arbiterFile = "Services/BoardOutputArbiter.swift"

    /// `ios/RinaBoard`, four levels up from this file's directory.
    private var appSources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RinaBoard")
    }

    /// Each Swift file's code, comments dropped, keyed by its path under
    /// `ios/RinaBoard`.
    private func appCode() throws -> [String: String] {
        let root = appSources
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil),
                                       "cannot read the app sources at \(root.path)")
        var code: [String: String] = [:]
        for case let file as URL in enumerator where file.pathExtension == "swift" {
            let path = String(file.path.dropFirst(root.path.count + 1))
            code[path] = try String(contentsOf: file, encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.drop(while: { $0 == " " }).hasPrefix("//") }
                .joined(separator: "\n")
        }
        XCTAssertNotNil(code[Self.arbiterFile], "the arbiter moved; update this test")
        return code
    }

    private func count(_ pattern: String, in text: String) throws -> Int {
        try NSRegularExpression(pattern: pattern)
            .numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
    }

    func testOnlyTheArbiterTakesOrGivesUpALease() throws {
        for (path, text) in try appCode() where path != Self.arbiterFile {
            XCTAssertEqual(try count(#"\boutput\s*\??\.\s*(begin|claim|invalidate)\s*\("#, in: text), 0,
                           "\(path) changes an output lease without the arbiter")
        }
    }

    func testEveryRequestSiteIsListed() throws {
        var found: [String: Int] = [:]
        for (path, text) in try appCode() where path != Self.arbiterFile {
            let requests = try count(#"\barbiter\s*\.\s*request\s*\("#, in: text)
            if requests > 0 { found[path] = requests }
        }
        XCTAssertEqual(found, requestSites)
    }

    /// Sending a frame used to take a manual lease when the caller had none.
    func testSendingAFrameTakesNoLease() throws {
        let connection = try XCTUnwrap(try appCode()["Services/BoardConnection.swift"])
        XCTAssertEqual(try count(#"\barbiter\s*\.\s*request\s*\("#, in: connection), 0)
        XCTAssertEqual(try count(#"throw OutputNotGrantedError\(\)"#, in: connection), 1)
    }
}
