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
            ".group by takingOver ? .user : playbackInitiator continuing in playbackActivity", // rejoin; the person's own 加入拼接 takes the board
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
        // iCloud conflict copies ("Name 2.swift") are excluded from the build, so
        // they are not app code.
        for case let file as URL in enumerator where file.pathExtension == "swift" && !file.lastPathComponent.hasSuffix(" 2.swift") {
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
        // Every view file of Features/ (the models and view models run the
        // confirmations on purpose): none spells out its own `perform`.
        for (path, text) in code where path.hasPrefix("Features/") && !path.hasSuffix("Model.swift") {
            XCTAssertEqual(try count(#"\.perform\s*\(\s*\."#, in: text), 0, "\(path) asks with its own perform")
        }
        // Each button that starts something asks exactly as often as it has
        // buttons: one view dropping its ask cannot hide behind another's.
        let expected: [String: [String: Int]] = [
            "Features/LipSync/LipSyncView.swift": ["startLipSync": 1],
            "Features/Video/VideoPlayerView.swift": ["playVideo": 2],
            "Features/PresetLive/PresetLiveView.swift": ["playPerformance": 1],
            "Features/Text/ScrollTextView.swift": ["sendText": 1],
            "Features/Control/ControlView.swift": ["showFace": 1],
            "Features/Faces/FaceLibraryView.swift": ["showFace": 1],
            "Features/ControlCenter/BoardControlCenterView.swift": ["stepFace": 1],
            "Features/ControlCenter/BoardControlCenterAccessory.swift": ["stepFace": 1],
        ]
        for (path, text) in code where path.hasPrefix("Features/") {
            let actions = ["sendText", "startLipSync", "playVideo", "playPerformance", "showFace", "stepFace"]
            var found: [String: Int] = [:]
            for action in actions {
                let n = try count("\\.request\\(\\.\(action)\\)", in: text)
                if n > 0 { found[action] = n }
            }
            XCTAssertEqual(found, expected[path] ?? [:], "\(path) asks for a different set of actions")
        }
        for path in expected.keys { XCTAssertNotNil(code[path], "\(path) moved; update this test") }
        // The video page's resume button resumes only inside its ask.
        let video = try XCTUnwrap(code["Features/Video/VideoPlayerView.swift"])
        XCTAssertEqual(try count(#"resumeBoardOutput\s*\("#, in: video), 1)
        XCTAssertEqual(try count(#"\.request\(\.playVideo\)\s*\{\s*model\.resumeBoardOutput\("#, in: video), 1)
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

    /// The other things Settings does that drop a board's link ask too: the
    /// carrier picker, joining a Wi-Fi, the board's Wi-Fi mode and its
    /// hotspot name and password. Exact counts, per file.
    func testTheSettingsLinkChangesAskAboutAPlayingStitchFirst() throws {
        let expected: [String: [String: Int]] = [
            "Features/Connection/BoardLinkSection.swift": ["switchLink": 1],
            "Features/Connection/ConnectionView.swift": ["joinNetwork": 1],
            "Features/Connection/BoardNetworkSettingsView.swift": ["changeWiFi": 2],
            // `joinNetwork`, which the password sheet calls.
            "Features/Settings/SettingsWorkspace.swift": ["changeWiFi": 1],
        ]
        let code = try appCode()
        for (path, text) in code where path.hasPrefix("Features/Settings/") || path.hasPrefix("Features/Connection/") {
            var found: [String: Int] = [:]
            for action in ["switchLink", "changeWiFi"] {
                let n = try count("breakingStitch\\s*\\(\\s*\\.\(action)\\b", in: text)
                if n > 0 { found[action] = n }
            }
            let joins = try count(#"workspace\.joinNetwork\s*\("#, in: text)
            if joins > 0 { found["joinNetwork"] = joins }
            XCTAssertEqual(found, expected[path] ?? [:], "\(path) changes a link without the stitch question")
        }
        // The transport picker's `selectTransport` and the board's mode and
        // hotspot writes sit inside those asks.
        let link = try XCTUnwrap(code["Features/Connection/BoardLinkSection.swift"])
        XCTAssertEqual(try count(#"selectTransport\s*\("#, in: link), 1)
        let network = try XCTUnwrap(code["Features/Connection/BoardNetworkSettingsView.swift"])
        XCTAssertEqual(try count(#"breakingStitch\s*\(\s*\.changeWiFi[\s\S]{0,600}?applyMode\s*\("#, in: network), 1)
        XCTAssertEqual(try count(#"\.setAp\s*\([\s\S]{0,600}?breakingStitch\s*\(\s*\.changeWiFi[\s\S]{0,200}?then:\s*save"#, in: network), 1)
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
