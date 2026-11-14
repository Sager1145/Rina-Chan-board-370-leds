import XCTest

/// Steps 2 and 5 of the global multi-board design: the output arbiter is the
/// only caller of a board's lease, every place the app asks it for a board
/// is listed here, and no board is the one the others follow.
///
/// This reads the app's sources, which only a test on the host can do: the
/// app's own tests run in the simulator. `OutputRequestSiteTests` in the app
/// drives the listed places and checks what each one is granted.
final class OutputLeaseCallSiteTests: XCTestCase {
    /// Every place in `ios/RinaBoard` that asks the arbiter for a board, in
    /// file order, as "kind by initiator", then "continuing" if it keeps the
    /// lease the board holds, then "in activity" if it names the activity to
    /// join. `request` asks for one board; `begin` asks for every board in
    /// scope around one, as peers. A new request site belongs in this list
    /// and in `OutputRequestSiteTests`.
    private let requestSites = [
        "Features/Control/ControlViewModel.swift": [
            ".manual by .user",                                    // send
            ".manual by .user continuing",                         // live preview
        ],
        "Features/ControlCenter/BoardControlCenterModel.swift": [
            #"modeOverride == "auto" ? .automatic : .manual by .user"#, // auto on/off, one board
            ".manual by .user",                                    // previous/next face, one board
        ],
        "Features/Debug/DebugViewModel.swift": [
            ".debug by .user",                                     // command
            ".debug by .user",                                     // pattern
            ".debug by .user",                                     // packed lab
            ".debug by .user",                                     // monitor
        ],
        "Features/Settings/SettingsWorkspace.swift": [
            ".manual by .user",                                    // clear the config board's user faces
        ],
        "Features/Faces/FaceLibraryModel.swift": [
            ".manual by .user",                                    // apply a local face
            ".manual by .user",                                    // apply a board face
        ],
        "Features/LipSync/LipSyncModel.swift": [
            ".lipSync by resumingStreamID == nil ? .user : .automatic", // start, or resume after a reconnect
        ],
        "Features/PresetLive/PresetLiveModel.swift": [
            ".performance by initiator",                           // play, restore, resume board output
        ],
        "Features/Text/TextViewModel.swift": [
            ".text by .user",                                      // send
            ".text by .user continuing",                           // take over a scroll another device runs
            ".text by .automatic continuing",                      // adopt a running scroll
            ".text by .user continuing",                           // transport buttons
        ],
        "Features/Video/VideoPlayerModel.swift": [
            ".video by initiator",                                 // play, restore, resume board output
        ],
        "Services/BoardGroupCoordinator.swift": [
            ".group by playbackInitiator continuing in playbackActivity", // play
            ".group by .user continuing",                          // stop boards the new play left out
            ".group by playbackInitiator continuing in playbackActivity", // rejoin
            ".group by .user continuing",                          // stop a group that is not the active one
            ".group by .user continuing",                          // stop the active group
        ],
        "Services/OutputGroup.swift": [
            "source by initiator continuing: continuing in activityID", // each member of a peer output
        ],
        "Services/SyncedAutoCycle.swift": [
            ".automatic by initiator continuing",                  // synced cycle
            ".manual by .user continuing",                         // step while the cycle is off
        ],
        "Services/WatchLinkService.swift": [
            "enabled ? .automatic : .manual by .watch",            // auto on/off
            ".manual by .watch",                                   // previous/next face
        ],
    ]

    /// The requests that go to every board in scope, the rest being for
    /// one board by design: the single-board firmware paths of the Control
    /// Center and the watch, one board's scroll, debug output, the group
    /// scroll's own members, and `OutputGroup` granting each of its members.
    private let peerRequestFiles: Set = [
        "Features/Control/ControlViewModel.swift",
        "Features/Faces/FaceLibraryModel.swift",
        "Features/LipSync/LipSyncModel.swift",
        "Features/PresetLive/PresetLiveModel.swift",
        "Features/Video/VideoPlayerModel.swift",
        "Services/SyncedAutoCycle.swift",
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

    /// The arguments of each `arbiter.request(` call in `text`, written the
    /// way `requestSites` lists them.
    private func requests(in text: String) throws -> [String] {
        let calls = try NSRegularExpression(pattern: #"\barbiter\s*\.\s*(request|begin)\s*\("#)
            .matches(in: text, range: NSRange(text.startIndex..., in: text))
        return try calls.map { call in
            var depth = 1
            var arguments = [""]
            var index = try XCTUnwrap(Range(call.range, in: text)).upperBound
            while depth > 0 {
                let character = text[index]
                index = text.index(after: index)
                if character == "(" { depth += 1 }
                if character == ")" { depth -= 1 }
                if depth == 0 { break }
                if character == ",", depth == 1 { arguments.append("") } else { arguments[arguments.count - 1].append(character) }
            }
            var kind = "", initiator = "", continuing: String?, activity: String?
            for argument in arguments {
                let words = argument.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if words.hasPrefix("by: ") {
                    initiator = String(words.dropFirst(4))
                } else if words.hasPrefix("continuing: ") {
                    continuing = words == "continuing: true" ? " continuing" : words == "continuing: false" ? nil : " \(words)"
                } else if words.hasPrefix("activity: ") {
                    activity = String(words.dropFirst(10))
                } else if !["on: ", "around: ", "onLeave: "].contains(where: words.hasPrefix) {
                    kind = words
                }
            }
            return "\(kind) by \(initiator)" + (continuing ?? "") + (activity.map { " in \($0)" } ?? "")
        }
    }

    func testEveryRequestSiteIsListed() throws {
        var found: [String: [String]] = [:]
        for (path, text) in try appCode() where path != Self.arbiterFile {
            let requests = try requests(in: text)
            if !requests.isEmpty { found[path] = requests }
        }
        XCTAssertEqual(found.keys.sorted(), requestSites.keys.sorted())
        for (path, expected) in requestSites {
            XCTAssertEqual(found[path], expected, path)
        }
    }

    /// Content for the boards in scope is asked for with `begin`, which
    /// grants each of them alike; `request` names one board.
    func testContentForTheBoardsInScopeIsAskedOfThemAsPeers() throws {
        let code = try appCode()
        for path in peerRequestFiles {
            let text = try XCTUnwrap(code[path], path)
            XCTAssertEqual(try count(#"\barbiter\s*\.\s*request\s*\("#, in: text), 0,
                           "\(path) asks for one board where the boards in scope are peers")
            XCTAssertGreaterThan(try count(#"\barbiter\s*\.\s*begin\s*\("#, in: text), 0, path)
        }
        for (path, text) in code where !peerRequestFiles.contains(path) && path != Self.arbiterFile {
            XCTAssertEqual(try count(#"\barbiter\s*\.\s*begin\s*\("#, in: text), 0, path)
        }
    }

    /// Step 5: nothing names a board the others follow, relays one board's
    /// output through another, or ends a board's output because the pages
    /// show another one. Read with comments, across the app, its tests and
    /// the packages.
    func testNoBoardIsTheOneTheOthersFollow() throws {
        // Spelled in pieces so this file does not contain them.
        let gone = ["primary" + "ID", "primary" + "Connection", "GroupControl" + "FanOut", "GroupAuto" + "Cycler",
                    "BoardOutbound" + "Hook", "outbound" + "Hook", "groupFanOut" + "Policy", "GroupFanOut" + "Policy",
                    "group" + "Control\\b", "retagDraftForGroup" + "Promotion",
                    // The badge, not 主控台 (a console).
                    "主" + "控(?!台)"]
        let ios = appSources.deletingLastPathComponent()
        for directory in ["RinaBoard", "RinaBoardTests", "RinaBoardUITests", "RinaBoardWatch", "RinaWatchLink",
                          "Packages/RinaCore/Sources", "Packages/RinaCore/Tests"] {
            let root = ios.appendingPathComponent(directory)
            guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { continue }
            for case let file as URL in enumerator where ["swift", "xcstrings"].contains(file.pathExtension) {
                let text = try String(contentsOf: file, encoding: .utf8)
                for name in gone {
                    XCTAssertEqual(try count(name, in: text), 0, "\(file.lastPathComponent) still has \(name)")
                }
            }
        }
    }

    /// The code that sends, grants and schedules output does not read the
    /// board the pages show: the selection store hands it the boards.
    func testSyncCodeDoesNotReadTheCurrentBoard() throws {
        let code = try appCode()
        for path in ["Services/OutputGroup.swift", "Services/BoardOutputArbiter.swift", "Services/SyncedAutoCycle.swift",
                     "Services/BoardGroupCoordinator.swift", "Services/BoardPlaybackCoordinator.swift",
                     "Services/BoardConnection.swift", "Services/PeerSettingsDispatcher.swift",
                     "Services/BoardRuntimeStore.swift"] {
            let text = try XCTUnwrap(code[path], path)
            XCTAssertEqual(try count(#"\bsessions\s*\.\s*(active|select)\b|\.\s*active\s*\.\s*connection\b"#, in: text), 0,
                           "\(path) reads or changes the board the pages show")
        }
    }

    /// Step 6a: no page asks the arbiter for a board. Only the models and
    /// services do, from an explicit action, so a page appearing (its
    /// `.onAppear` and `.task`) cannot take one.
    func testNoViewAsksTheArbiterForABoard() throws {
        for (path, text) in try appCode() where path.hasSuffix("View.swift") || path.contains("Views/") {
            XCTAssertEqual(try count(#"\barbiter\s*\.\s*(request|begin)\s*\("#, in: text), 0,
                           "\(path) asks the arbiter for a board from a view")
        }
    }

    /// Settings and the connection pages pick their own board: they never
    /// write the control target, and the one place that selects a session
    /// does it only when its caller asks to.
    func testSettingsAndConnectionPagesDoNotWriteTheControlTarget() throws {
        let write = #"\b(selection|selectionStore)\s*\.\s*target\s*=[^=]|\.setTarget\s*\("#
        for (path, text) in try appCode()
        where path.hasPrefix("Features/Settings/") || path.hasPrefix("Features/Connection/") || path.hasPrefix("Features/Debug/") {
            XCTAssertEqual(try count(write, in: text), 0, "\(path) writes the control target")
            let selects = try count(#"\bsessions\s*\.\s*select\s*\("#, in: text)
            if path == "Features/Connection/ConnectionViewModel.swift" {
                XCTAssertEqual(try count(#"if selects \{ sessions\s*\.\s*select\("#, in: text), selects,
                               "every selection in \(path) is behind the caller's `selects`")
            } else {
                XCTAssertEqual(selects, 0, "\(path) selects a board session")
            }
        }
    }

    /// A page's button asks the presenter through its `PageAction`, which
    /// the confirmation tests run too: a view that spelled out its own
    /// `perform` could stop asking with every test still green, and a
    /// listed action no view uses is a page that stopped asking.
    func testEveryPageActionIsAskedThroughTheSharedRequest() throws {
        let code = try appCode()
        for (path, text) in code where path.hasPrefix("Features/") && path.hasSuffix("View.swift") {
            XCTAssertEqual(try count(#"\.perform\s*\(\s*\."#, in: text), 0, "\(path) asks with its own perform")
        }
        let views = code.filter { $0.key.hasPrefix("Features/") }.map(\.value).joined(separator: "\n")
        for action in ["sendText", "startLipSync", "playVideo", "playPerformance", "showFace", "stepFace"] {
            XCTAssertGreaterThan(try count("\\.request\\(\\.\(action)\\)", in: views), 0, "no page asks for \(action)")
        }
    }

    /// A user's disconnect on a Settings page goes through the stitch
    /// confirmation (rows 15 and 16): the page's button never drops a link
    /// by itself.
    func testTheSettingsDisconnectButtonsAskAboutAPlayingStitchFirst() throws {
        for (path, text) in try appCode()
        where path.hasPrefix("Features/Settings/") || path.hasPrefix("Features/Connection/") {
            let userDisconnects = try count(#"\.disconnect\s*\(\s*userInitiated:\s*true"#, in: text)
            let gated = try count(#"breakingStitch\s*\(\s*\.disconnect[\s\S]{0,500}?\.disconnect\s*\(\s*userInitiated:\s*true"#, in: text)
            XCTAssertEqual(userDisconnects, gated, "\(path) disconnects without asking about a playing stitch")
        }
    }

    /// Showing another board ends nothing on the one left behind.
    func testShowingAnotherBoardEndsNoOutput() throws {
        let store = try XCTUnwrap(try appCode()["Services/BoardSessionStore.swift"])
        XCTAssertEqual(try count(#"\barbiter\s*\.\s*release\s*\(|\boutput\s*\.\s*invalidate\s*\("#, in: store), 0)
    }

    /// Sending a frame used to take a manual lease when the caller had none.
    func testSendingAFrameTakesNoLease() throws {
        let connection = try XCTUnwrap(try appCode()["Services/BoardConnection.swift"])
        XCTAssertEqual(try count(#"\barbiter\s*\.\s*request\s*\("#, in: connection), 0)
        XCTAssertEqual(try count(#"throw OutputNotGrantedError\(\)"#, in: connection), 1)
    }
}
