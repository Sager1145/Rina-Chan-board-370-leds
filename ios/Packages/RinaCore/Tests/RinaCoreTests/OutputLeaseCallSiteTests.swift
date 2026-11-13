import XCTest

/// Step 2 of the global multi-board design: the output arbiter is the only
/// caller of a board's lease, and every place the app asks it for a board is
/// listed here.
///
/// This reads the app's sources, which only a test on the host can do: the
/// app's own tests run in the simulator. `OutputRequestSiteTests` in the app
/// drives the listed places and checks what each one is granted.
final class OutputLeaseCallSiteTests: XCTestCase {
    /// Every place in `ios/RinaBoard` that asks the arbiter for a board, in
    /// file order, as "kind by initiator", then "continuing" if it keeps the
    /// lease the board holds, then "in activity" if it names the activity to
    /// join. A new request site belongs in this list and in
    /// `OutputRequestSiteTests`.
    private let requestSites = [
        "Features/Control/ControlViewModel.swift": [
            ".manual by .user",                                    // send
            ".manual by .user continuing",                         // live preview
        ],
        "Features/ControlCenter/BoardControlCenterModel.swift": [
            #"modeOverride == "auto" ? .automatic : .manual by .user"#, // auto on/off
            ".manual by .user",                                    // previous/next face
        ],
        "Features/Debug/DebugViewModel.swift": [
            ".debug by .user",                                     // command
            ".debug by .user",                                     // pattern
            ".debug by .user",                                     // packed lab
            ".debug by .user",                                     // monitor
            ".debug by .user",                                     // clear faces
        ],
        "Features/Faces/FaceLibraryModel.swift": [
            ".manual by .user",                                    // apply a local face
            ".manual by .user",                                    // apply a board face
        ],
        "Features/LipSync/LipSyncModel.swift": [
            ".lipSync by resumingStreamID == nil ? .user : .automatic", // start, or resume after a reconnect
        ],
        "Features/PresetLive/PresetLiveModel.swift": [
            ".performance by initiator",                           // play or restore
            ".performance by validateRestore ? .automatic : .user", // resume board output
        ],
        "Features/Text/TextViewModel.swift": [
            ".text by .user",                                      // send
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
        "Services/GroupAutoCycler.swift": [
            ".manual by .user continuing",                         // step while the cycle is off
            ".automatic by initiator continuing",                  // synced cycle
        ],
        "Services/GroupControlFanOut.swift": [
            ".groupControl by .automatic continuing in mirrorActivity", // replay to one sink
            ".groupControl by .automatic continuing in mirrorActivity", // mirror to all sinks
        ],
        "Services/WatchLinkService.swift": [
            "enabled ? .automatic : .manual by .watch",            // auto on/off
            ".manual by .watch",                                   // previous/next face
        ],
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
        let calls = try NSRegularExpression(pattern: #"\barbiter\s*\.\s*request\s*\("#)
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
            var kind = "", initiator = "", continuing = false, activity: String?
            for argument in arguments {
                let words = argument.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if words.hasPrefix("by: ") {
                    initiator = String(words.dropFirst(4))
                } else if words.hasPrefix("continuing: ") {
                    continuing = words == "continuing: true"
                } else if words.hasPrefix("activity: ") {
                    activity = String(words.dropFirst(10))
                } else if !words.hasPrefix("on: ") {
                    kind = words
                }
            }
            return "\(kind) by \(initiator)" + (continuing ? " continuing" : "") + (activity.map { " in \($0)" } ?? "")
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

    /// Sending a frame used to take a manual lease when the caller had none.
    func testSendingAFrameTakesNoLease() throws {
        let connection = try XCTUnwrap(try appCode()["Services/BoardConnection.swift"])
        XCTAssertEqual(try count(#"\barbiter\s*\.\s*request\s*\("#, in: connection), 0)
        XCTAssertEqual(try count(#"throw OutputNotGrantedError\(\)"#, in: connection), 1)
    }
}
