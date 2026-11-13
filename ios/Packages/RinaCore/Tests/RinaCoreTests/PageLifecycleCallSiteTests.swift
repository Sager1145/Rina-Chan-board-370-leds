import XCTest

/// Step 6a of the global multi-board design, "viewing is not claiming": a
/// page appearing, disappearing, or reacting to a change may read the board
/// and restore local material, and nothing else. No such handler reaches
/// the arbiter or one of the pages' explicit actions.
///
/// Like `OutputLeaseCallSiteTests` this reads the app's sources, which only
/// a test on the host can do. Every call a lifecycle handler of a content
/// page makes is listed here, so a new one is looked at before it lands;
/// `ViewingDoesNotClaimTests` in the app drives the same pages over fake
/// boards and checks that nothing reaches them.
final class PageLifecycleCallSiteTests: XCTestCase {
    /// The content pages, and what their `.onAppear`, `.onDisappear`,
    /// `.task` and `.onChange` handlers call, in file order.
    private let lifecycleCalls: [String: [String]] = [
        "Features/Control/ControlView.swift": [
            "model.endStroke",                // a finger left the board: closes the undo step
            "model.syncBoardHint", "model.syncBoardHint", "model.syncBoardHint", "model.syncBoardHint",
            "bootLoader.beginWaterfall",
            "multiSave.restore",              // reads the saved-face operation left on disk
            "model.runDisplayRefreshLoop",    // reads the board's frame
            "faceLibrary.reload",             // reads the board's saved faces
        ],
        "Features/LipSync/LipSyncView.swift": [],
        "Features/PresetLive/PerformanceTabView.swift": [
            "mode.restore", "newMode.restore", // local material only
            "presetLive.pause",
        ],
        "Features/PresetLive/PresetLiveView.swift": [],
        "Features/Text/ScrollTextView.swift": [
            "model.loadDefaultsIfNeeded",
            "model.observe",                  // the status already read; no link given, so nothing is bound
            "model.refreshPreview",           // reads the board's preview sample
            "model.cancelScrub", "model.suspendPreviewLoop",
            "model.observe",                  // a preview sample
            "model.refreshPreview", "model.suspendPreviewLoop",
            "selectionStore.validate",
            "model.restoreDefaultTextIfEmpty",
            "model.cancelScrub",
        ],
        "Features/Video/VideoPlayerView.swift": [
            "model.importFromPhotos",         // a video picked from the photo library
        ],
    ]

    /// What only an explicit, labelled control may reach.
    private let explicitActions = [
        "arbiter", "confirmations", "requestSend", "requestPlay", "requestStart", "sendOrPlayGroup",
        "adoptIfOrphaned", "adoptRunningScroll", "restoreOnConnect", "setLivePreview", "resumeBoardOutput",
        ".send(", ".play(", ".start(", ".resume(", ".step(", ".apply(",
    ]

    /// `ios/RinaBoard`, four levels up from this file's directory.
    private var appSources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RinaBoard")
    }

    /// The file's code with comments dropped.
    private func code(_ path: String) throws -> String {
        try String(contentsOf: appSources.appendingPathComponent(path), encoding: .utf8)
            .split(separator: "\n", omittingEmptySubsequences: false)
            .filter { !$0.drop(while: { $0 == " " }).hasPrefix("//") }
            .joined(separator: "\n")
    }

    /// The body of every lifecycle handler in `text`: from the modifier to
    /// the brace that closes its trailing closure.
    private func lifecycleBodies(in text: String) throws -> [String] {
        let modifiers = try NSRegularExpression(pattern: #"\.(onAppear|onDisappear|task|onChange)\b"#)
            .matches(in: text, range: NSRange(text.startIndex..., in: text))
        return try modifiers.compactMap { modifier in
            var index = try XCTUnwrap(Range(modifier.range, in: text)).upperBound
            // Skip the modifier's own arguments, then find its closure.
            var parentheses = 0
            while index < text.endIndex, text[index] != "{" || parentheses > 0 {
                if text[index] == "(" { parentheses += 1 }
                if text[index] == ")" { parentheses -= 1 }
                if parentheses < 0 { return nil }
                index = text.index(after: index)
            }
            guard index < text.endIndex else { return nil }
            let start = text.index(after: index)
            var depth = 1
            index = start
            while depth > 0, index < text.endIndex {
                if text[index] == "{" { depth += 1 }
                if text[index] == "}" { depth -= 1 }
                index = text.index(after: index)
            }
            return String(text[start..<text.index(before: index)])
        }
    }

    /// The method calls on an object in `body`, as "object.method".
    private func calls(in body: String) throws -> [String] {
        try NSRegularExpression(pattern: #"\b([a-z][A-Za-z]*)\.([a-z][A-Za-z]*)\("#)
            .matches(in: body, range: NSRange(body.startIndex..., in: body))
            .map { match in
                let object = body[try XCTUnwrap(Range(match.range(at: 1), in: body))]
                let method = body[try XCTUnwrap(Range(match.range(at: 2), in: body))]
                return "\(object).\(method)"
            }
            // Building a value or scheduling the handler's own work is not a call on a model.
            .filter { !["Task.sleep", "connection.status", "task.value"].contains($0) }
    }

    func testEveryCallOfAPageLifecycleHandlerIsListed() throws {
        for (path, expected) in lifecycleCalls {
            let found = try lifecycleBodies(in: try code(path)).flatMap(calls)
            XCTAssertEqual(found, expected, path)
        }
    }

    func testNoPageLifecycleHandlerReachesAnExplicitAction() throws {
        for path in lifecycleCalls.keys {
            for body in try lifecycleBodies(in: try code(path)) {
                for action in explicitActions {
                    XCTAssertFalse(body.contains(action), "\(path): a lifecycle handler reaches \(action)\n\(body)")
                }
            }
        }
    }

    /// The pages never ask the arbiter themselves: their explicit actions go
    /// through the page models, behind the confirmation presenter.
    func testNoPageViewNamesTheArbiter() throws {
        for path in lifecycleCalls.keys {
            XCTAssertFalse(try code(path).contains("arbiter"), path)
        }
    }
}
