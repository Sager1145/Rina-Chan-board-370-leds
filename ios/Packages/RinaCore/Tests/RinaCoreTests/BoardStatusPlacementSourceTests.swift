import XCTest

/// One board-status item per window. A page's own status card and the control
/// centre both show the board's name, mode and connection; in a two-column
/// window they are side by side, so exactly one of them may be mounted. These
/// scans pin where each status item is built and that `BoardSplitPage` hands
/// the row to the control centre wherever it embeds it.
///
/// Reads the app's sources, which only a test on the host can do. The pure
/// layout policy is in the app's `BoardStatusOwnerTests`.
final class BoardStatusPlacementSourceTests: XCTestCase {
    private static let splitPage = "Features/Shared/Components/BoardSplitPage.swift"
    private static let stateCard = "Features/Boards/BoardStateCard.swift"
    private static let pickerFile = "Features/Settings/SettingsBoardPicker.swift"
    private static let settingsFile = "Features/Settings/SettingsView.swift"

    private var appSources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("RinaBoard")
    }

    /// Each Swift file's code, comments dropped, keyed by its path under
    /// `ios/RinaBoard`. Duplicate-named copies (" 2.swift") are skipped.
    private func appCode() throws -> [String: String] {
        let root = appSources
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil),
                                       "cannot read the app sources at \(root.path)")
        var code: [String: String] = [:]
        for case let file as URL in enumerator where file.pathExtension == "swift" && !file.lastPathComponent.hasSuffix(" 2.swift") {
            guard !file.lastPathComponent.contains(" 2.") else { continue }
            let path = String(file.path.dropFirst(root.path.count + 1))
            code[path] = try String(contentsOf: file, encoding: .utf8)
                .split(separator: "\n", omittingEmptySubsequences: false)
                .filter { !$0.drop(while: { $0 == " " }).hasPrefix("//") }
                .joined(separator: "\n")
        }
        for path in [Self.splitPage, Self.stateCard, Self.pickerFile, Self.settingsFile] {
            XCTAssertNotNil(code[path], "\(path) moved; update this test")
        }
        return code
    }

    private func count(_ literal: String, in text: String) -> Int {
        text.components(separatedBy: literal).count - 1
    }

    func testStatusItemsAreBuiltOnlyWhereTheyBelong() throws {
        for (path, text) in try appCode() {
            if path != Self.stateCard, !path.hasPrefix("Features/ControlCenter/") {
                for item in ["BoardModeLine(", "BoardBatteryRow(", "GroupMemberStatusList("] {
                    XCTAssertEqual(count(item, in: text), 0, "\(path) mounts \(item) outside the state card and the control centre")
                }
                XCTAssertEqual(count("LabeledContent(\"连接状态\")", in: text), 0,
                               "\(path) shows the connection row outside the control centre")
            }
            if path != Self.splitPage {
                XCTAssertEqual(count("BoardControlCenterView(isEmbedded: true)", in: text), 0,
                               "\(path) embeds the control centre; only BoardSplitPage decides where it goes")
            }
        }
    }

    /// A9: the boards of a stitched set side by side are only the text page's
    /// preview; no other page builds that view.
    func testOnlyTheTextPageBuildsTheStitchedPreview() throws {
        for (path, text) in try appCode() {
            let allowed = path == "Features/Text/ScrollTextView.swift" || path == "Features/Groups/GroupScrollPreview.swift"
            if !allowed {
                XCTAssertEqual(count("GroupScrollPreview(", in: text), 0, "\(path) draws the stitched preview")
            }
        }
        let card = try XCTUnwrap(appCode()[Self.stateCard])
        XCTAssertEqual(count("HStack(alignment: .top, spacing: 8) {\n                ForEach(boards", in: card), 0,
                       "the state card draws a board next to a board")
    }

    func testStateCardShowsTheModeLineOnlyWhenThePageOwnsIt() throws {
        let card = try XCTUnwrap(appCode()[Self.stateCard])
        XCTAssertEqual(count("BoardModeLine(page: page)", in: card), 1)
        XCTAssertGreaterThan(count("boardStatusOwner", in: card), 0,
                             "the state card must read who owns the status row")
    }

    func testSplitPageGivesTheRowToTheControlCenterWhereverItEmbedsOne() throws {
        let text = try XCTUnwrap(appCode()[Self.splitPage])
        let embedded = count("BoardControlCenterView(isEmbedded: true)", in: text)
        let owned = count(".environment(\\.boardStatusOwner, .controlCenter)", in: text)
        // The narrow Mac window's one list keeps the row on the page and tells
        // the control centre below it to leave its own out.
        let sharing = count(".environment(\\.controlCenterSharesPageList, true)", in: text)
        XCTAssertGreaterThan(embedded, 0)
        XCTAssertEqual(owned + sharing, embedded,
                       "every list of page controls beside an embedded control centre must settle who shows the status row")
    }

    func testPagesNeverChooseTheStatusOwnerThemselves() throws {
        for (path, text) in try appCode() where path != Self.splitPage {
            XCTAssertEqual(count(".environment(\\.boardStatusOwner", in: text), 0,
                           "\(path) sets the status owner; only BoardSplitPage may")
        }
    }

    func testSettingsPickerRowIsInTheSidebarOnlyWhenTheSidebarIsVisible() throws {
        let code = try appCode()
        for (path, text) in code where path != Self.settingsFile && path != Self.pickerFile {
            XCTAssertEqual(count("SettingsBoardPickerRow(", in: text), 0, "\(path) mounts the config-board row")
        }
        XCTAssertGreaterThan(count("settingsSidebarIsVisible", in: try XCTUnwrap(code[Self.pickerFile])), 0,
                             "the per-board header must leave the row to the sidebar when it is visible")
        XCTAssertGreaterThan(count(".environment(\\.settingsSidebarIsVisible, true)", in: try XCTUnwrap(code[Self.settingsFile])), 0)
    }
}
