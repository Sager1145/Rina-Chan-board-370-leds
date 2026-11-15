import XCTest
@testable import RinaBoard

/// R6 P1: on the Mac the confirmation's buttons keep every title on one
/// line. Cancel and one answer share a row; two answers stack.
final class ConfirmationButtonLayoutTests: XCTestCase {
    private static let languages = ["en", "ja", "zh-Hant"]

    /// The only answer beside Cancel in the row.
    private static let rowTitles = [
        "取消", "停止整个拼接", "重新开始拼接", "接管控制", "加入并接管",
        "接管并显示", "接管并发送", "接管并开始", "接管并播放",
        "切换并显示", "切换并发送", "切换并开始", "切换并播放",
        "切换全部并显示", "切换全部并发送", "切换全部并开始", "切换全部并播放",
    ]

    /// Answers that only ever come with another one, so they are stacked.
    private static let stackedTitles = [
        "仅此面板离开", "仅这些面板离开",
        "只显示到已在表情模式的 %lld 块", "只发送到已在文字滚动模式的 %lld 块",
        "只在已在口型同步模式的 %lld 块上开始", "只在已在演出模式的 %lld 块上播放",
        "只在已在视频模式的 %lld 块上播放",
    ]

    func testTwoOrMoreAnswersStack() {
        XCTAssertFalse(ConfirmationButtonLayout.stacks(answers: 1), "Cancel and one answer share a row")
        XCTAssertTrue(ConfirmationButtonLayout.stacks(answers: 2), "Cancel, stop the stitch, only this board leaves")
        XCTAssertTrue(ConfirmationButtonLayout.stacks(answers: 3))
    }

    /// The dialog's widest content area: its 520 pt maximum less padding.
    private static let contentWidth: CGFloat = 520 - 48
    /// Allowance for a bordered button's own horizontal padding.
    private static let buttonChrome: CGFloat = 28
    private static let rowSpacing: CGFloat = 12

    private func width(_ title: String) -> CGFloat {
        // The dialog's button font (body, 17 pt), measured in pt.
        (title as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: 17)]).width + Self.buttonChrome
    }

    private func localized(_ key: String, _ language: String) throws -> String {
        if language == "zh-Hans" { return key }
        let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"), language)
        let bundle = try XCTUnwrap(Bundle(path: path))
        let title = bundle.localizedString(forKey: key, value: nil, table: nil)
        // Traditional Chinese may share a title with the source (取消).
        if language != "zh-Hant" { XCTAssertNotEqual(title, key, "\(key) is translated in \(language)") }
        return title
    }

    /// Measured widths: Cancel plus the longest single answer fit the
    /// dialog's row, and every stacked answer fits the dialog's width, so
    /// no title is cut off with an ellipsis in any language.
    func testTitlesFitOneLineInEveryLanguage() throws {
        for language in Self.languages + ["zh-Hans"] {
            let cancel = width(try localized("取消", language))
            for key in Self.rowTitles {
                let title = try localized(key, language)
                XCTAssertLessThanOrEqual(cancel + Self.rowSpacing + width(title), Self.contentWidth, "\(language): \(title)")
            }
            for key in Self.stackedTitles {
                let title = String(format: try localized(key, language), 12)
                XCTAssertLessThanOrEqual(width(title), Self.contentWidth, "\(language): \(title)")
            }
        }
    }
}
