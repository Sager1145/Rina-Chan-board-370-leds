import XCTest
@testable import RinaCore

/// These tests never depend on a translation existing: they compare against
/// the same `NSLocalizedString` lookup the code performs (which returns the
/// zh-Hans key when the bundle has no catalog) or assert on structure.
final class RinaErrorTextTests: XCTestCase {
    private func localized(_ key: String) -> String {
        NSLocalizedString(key, comment: "")
    }

    private let genericSystemFragments = ["couldn’t be completed", "couldn't be completed", "RinaCore."]

    private func assertSpecific(_ message: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(message.isEmpty, file: file, line: line)
        for fragment in genericSystemFragments {
            XCTAssertFalse(message.contains(fragment), "generic text leaked: \(message)", file: file, line: line)
        }
    }

    // MARK: Board table

    func testExactFirmwareTextMapsToItsOwnMessage() {
        let message = RinaErrorText.boardMessage("scroll upload already in progress", code: 409)
        XCTAssertEqual(message, localized("面板正在接收另一段滚动文字，请稍后重试"))
        XCTAssertFalse(message.contains("scroll upload already in progress"))
        XCTAssertTrue(RinaErrorText.isKnownBoardText("scroll upload already in progress"))
    }

    func testExactMatchIgnoresSurroundingWhitespaceAndCode() {
        XCTAssertEqual(RinaErrorText.boardMessage("  boot_mismatch\n", code: nil),
                       RinaErrorText.boardMessage("boot_mismatch", code: 409))
        XCTAssertEqual(RinaErrorText.boardMessage("boot_mismatch", code: 409),
                       localized("面板已重启，请重新同步后重试"))
    }

    func testPrefixMatchCarriesTheVariableTail() {
        let unknown = RinaErrorText.boardMessage("unknown command: set_sparkle", code: 400)
        XCTAssertEqual(unknown, String(format: localized("面板不支持指令 %@，请更新面板固件"), "set_sparkle"))
        XCTAssertTrue(unknown.contains("set_sparkle"))

        let missing = RinaErrorText.boardMessage("saved face not found: local_abc", code: 404)
        XCTAssertTrue(missing.contains("local_abc"))
        XCTAssertFalse(missing.contains("saved face not found"))

        let json = RinaErrorText.boardMessage("invalid JSON: IncompleteInput", code: 400)
        XCTAssertTrue(json.contains("IncompleteInput"))
    }

    func testPrefixMatchExtractsLimits() {
        let name = RinaErrorText.boardMessage("name too long (max 24 bytes)", code: 400)
        XCTAssertEqual(name, String(format: localized("面板名称过长，最多 %@ 字节"), "24"))
        let chars = RinaErrorText.boardMessage("name too long (max 16 characters)", code: 400)
        XCTAssertEqual(chars, String(format: localized("面板名称过长，最多 %@ 个字符"), "16"))

        let full = RinaErrorText.boardMessage("too many faces; firmware max is 64", code: 413)
        XCTAssertEqual(full, String(format: localized("面板表情库已满，最多保存 %@ 个表情"), "64"))

        let led = RinaErrorText.boardMessage("led must be -1 or 0..369", code: 400)
        XCTAssertTrue(led.contains("369"))
    }

    func testCommandPrefixedSavedFacesTextsMatch() {
        let parse = RinaErrorText.boardMessage("face_upsert: saved_faces.json parse failed: InvalidInput", code: 500)
        XCTAssertEqual(parse, String(format: localized("面板上的表情库文件已损坏：%@"), "InvalidInput"))

        let unreadable = RinaErrorText.boardMessage("face_delete: saved_faces.json not found or unreadable", code: 500)
        XCTAssertEqual(unreadable, localized("面板上的表情库文件无法读取"))
    }

    func testEveryPlausibleFirmwareTextHasAnEntry() {
        let texts = [
            "failed to start wifi scan", "invalid ssid or password", "invalid mode", "invalid targetMode",
            "AP IP changes require Bluetooth",
            "invalid AP settings (private canonical IPv4 host 1-254 required) or AP start failed",
            "unknown command: x", "saved faces changed; reload before writing", "LittleFS is not mounted",
            "saved_faces.json exceeds firmware size limit", "faces document too large",
            "name must be 1..64 chars", "face.name must be 1..64 bytes", "name is not valid UTF-8",
            "cannot rename a default face", "cannot delete a default face", "cannot overwrite a default face",
            "cannot remove the last default face", "unknown face id", "face id already exists",
            "face changed since it was loaded; reload before overwriting",
            "ids must list every face exactly once (bad id: local_1)", "too many faces on disk for reorder",
            "boot_mismatch", "no_timeline", "sourceText too large", "saved faces unavailable",
            "insufficient memory for scroll meta", "insufficient memory for scroll upload",
            "insufficient memory for scroll_bitmap upload", "insufficient memory for scroll_bitmap expansion",
            "scroll frame buffer unavailable", "too many scroll frames", "scroll upload was superseded",
            "failed to write scroll frames", "insufficient memory for faces upload",
            "saved faces changed during upload", "saved_faces.json changed mid-transfer",
            "inbound overflow", "frame payload too large", "JSON response exceeds capacity",
            "unexpected chunk offset", "no active blob session", "incomplete blob upload",
            "face.frameHex must be 94 hex chars", "face.frameBytes must contain 47 bytes",
            "invalid scroll frame: packed frame has non-zero unused bits",
            "color must be #RRGGBB or RRGGBB (hex)", "mirror must be -1 or 0..369",
        ]
        for text in texts {
            XCTAssertTrue(RinaErrorText.isKnownBoardText(text), "no table entry for: \(text)")
            let message = RinaErrorText.boardMessage(text, code: 400)
            assertSpecific(message)
            XCTAssertNotEqual(message, text)
        }
    }

    func testNewlyCoveredFirmwareTextsHaveTheirOwnMessage() {
        let malformed = localized("App 发送的数据格式不正确，请更新 App 或重试")
        for text in ["empty CMD payload", "unknown command: ", "empty BLOB_BEGIN payload", "invalid totalBytes",
                     "BLOB_CHUNK payload too short", "invalid faces read cursor", "ids must be strings",
                     "expectedBootId and expectedGen must be supplied together"] {
            XCTAssertEqual(RinaErrorText.boardMessage(text, code: 400), malformed, text)
        }
        // A named unknown command still names it.
        XCTAssertTrue(RinaErrorText.boardMessage("unknown command: x", code: 400).contains("x"))

        XCTAssertEqual(RinaErrorText.boardMessage("identify requires number 1..9 and ttlMs 0..30000", code: 400),
                       localized("识别编号必须在 1 到 9 之间，显示时长不能超过 30 秒"))
        XCTAssertEqual(
            RinaErrorText.boardMessage("group_start requires atUs (u64), intervalMs 17..2000, startFrame 0..65535", code: 400),
            localized("同步播放参数无效：帧间隔必须在 17 到 2000 毫秒之间，起始帧必须在 0 到 65535 之间"))
        XCTAssertEqual(RinaErrorText.boardMessage("startFrame exceeds frameCount-1", code: 400),
                       localized("滚动的起始位置超出了文字长度"))
        XCTAssertEqual(RinaErrorText.boardMessage("scroll_bitmap width out of range", code: 400),
                       localized("滚动文字过短或过长，面板无法接收"))
        XCTAssertEqual(RinaErrorText.boardMessage("scroll_bitmap viewportX out of range", code: 400),
                       localized("拼接屏的宽度或这块面板在其中的位置超出面板支持的范围"))
        XCTAssertEqual(RinaErrorText.boardMessage("face ids must be unique", code: 400),
                       localized("表情库数据格式不正确，面板无法接受"))
        XCTAssertEqual(RinaErrorText.boardMessage("face.expect: face.frameHex must be 94 hex chars", code: 400),
                       localized("表情画面数据无效"))
        XCTAssertEqual(RinaErrorText.boardMessage("frame output buffer is null", code: 500),
                       localized("面板内部错误，请重启面板后重试"))
    }

    // MARK: Firmware sources

    /// One error text the firmware can send, as a concrete sample: variable
    /// parts of the C++ expression are replaced by `7`.
    private struct FirmwareErrorText {
        let location: String
        let sample: String
    }

    private static var firmwareSourceURL: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // RinaErrorTextTests.swift -> RinaCoreTests/
            .deletingLastPathComponent() // RinaCoreTests -> Tests/
            .deletingLastPathComponent() // Tests -> RinaCore/ (package root)
            .deletingLastPathComponent() // RinaCore -> Packages/
            .deletingLastPathComponent() // Packages -> ios/
            .deletingLastPathComponent() // ios -> repo root
            .appendingPathComponent("esp32s3_firmware/src")
    }

    /// The C++ expression starting at `start`, up to the first `,` `;` or
    /// unbalanced `)` outside string literals and parentheses.
    private func cppExpression(in text: [Character], from start: Int) -> (expression: [Character], end: Int) {
        var depth = 0
        var inString = false
        var index = start
        while index < text.count {
            let ch = text[index]
            if inString {
                if ch == "\\" { index += 1 } else if ch == "\"" { inString = false }
            } else if ch == "\"" {
                inString = true
            } else if ch == "(" {
                depth += 1
            } else if ch == ")" {
                if depth == 0 { break }
                depth -= 1
            } else if (ch == "," && depth == 0) || ch == ";" {
                break
            }
            index += 1
        }
        return (Array(text[start..<min(index, text.count)]), index)
    }

    /// The texts a C++ string expression can evaluate to: its literals joined,
    /// with `7` standing in for each non-literal operand. A `?:` expression
    /// yields each literal on its own. Empty when there is no literal.
    private func samples(ofCppExpression expression: [Character]) -> [String] {
        var literals: [String] = []
        var sample = ""
        var gap = ""
        var hasTernary = false
        func closeGap() {
            if gap.contains("?") { hasTernary = true }
            let operand = gap.replacingOccurrences(of: "String(", with: "").filter { !" \t\n()+".contains($0) }
            if !operand.isEmpty { sample += "7" }
            gap = ""
        }
        var index = 0
        while index < expression.count {
            guard expression[index] == "\"" else {
                gap.append(expression[index])
                index += 1
                continue
            }
            closeGap()
            var literal = ""
            index += 1
            while index < expression.count, expression[index] != "\"" {
                if expression[index] == "\\", index + 1 < expression.count { index += 1 }
                literal.append(expression[index])
                index += 1
            }
            index += 1
            literals.append(literal)
            sample += literal
        }
        closeGap()
        guard literals.contains(where: { !$0.isEmpty }) else { return [] }
        return hasTernary ? literals.filter { !$0.isEmpty } : [sample]
    }

    /// Every error text in the firmware sources: the message argument of each
    /// `sendErrorReply(...)` call, and each string assigned to an error
    /// variable (`error`, `err`, `errMsg`, `faceError`, …) or to `["error"]`,
    /// and each `"error"` value in a hand-built JSON literal. `unscannable`
    /// lists the `sendErrorReply` calls whose message this cannot follow.
    private func firmwareErrorTexts() throws -> (texts: [FirmwareErrorText], unscannable: [String]) {
        let files = try FileManager.default.contentsOfDirectory(at: Self.firmwareSourceURL, includingPropertiesForKeys: nil)
            .filter { ["cpp", "h"].contains($0.pathExtension) }
            // The setup web page's HTTP API: its codes go to the page's own
            // script, never over RinaLink to the app.
            .filter { $0.lastPathComponent != "web_setup.cpp" }
            .sorted { $0.path < $1.path }
        let call = "sendErrorReply("
        let errorVariable = #"\b\w*[Ee]rr(?:or|Msg)?"#
        // `err = …`, `err += …`, `["error"] = …` and `String err(…)`.
        let assignment = try NSRegularExpression(
            pattern: "(?:\(errorVariable)|\\[\"error\"\\])\\s*\\+?=(?!=)|\\bString\\s+\(errorVariable)\\s*[({]")
        let jsonError = try NSRegularExpression(pattern: #"\\"error\\":\\"([^"\\]+)\\""#)
        var found: [FirmwareErrorText] = []
        var unscannable: [String] = []
        for file in files {
            // Blank out comment lines, keeping line numbers.
            let source = try String(contentsOf: file, encoding: .utf8)
                .components(separatedBy: "\n")
                .map { $0.trimmingCharacters(in: .whitespaces).hasPrefix("//") ? "" : $0 }
                .joined(separator: "\n")
            let text = Array(source)
            var starts: [Int] = []
            func line(of offset: Int) -> Int { text[..<offset].reduce(1) { $1 == "\n" ? $0 + 1 : $0 } }
            // Whether `offset` is code, not inside a string literal such as a
            // log format ("... err=%s").
            func isCode(_ offset: Int) -> Bool {
                let lineStart = (text[..<offset].lastIndex(of: "\n") ?? -1) + 1
                let before = String(text[lineStart..<offset])
                    .replacingOccurrences(of: "\\\"", with: "")
                    .replacingOccurrences(of: "'\"'", with: "")
                return before.filter { $0 == "\"" }.count.isMultiple(of: 2)
            }

            var search = source.startIndex
            while let range = source.range(of: call, range: search..<source.endIndex) {
                search = range.upperBound
                // The message is the fourth argument.
                var index = source.distance(from: source.startIndex, to: range.upperBound)
                var argument = 0
                while argument < 3, index < text.count {
                    let end = cppExpression(in: text, from: index).end
                    guard end < text.count, text[end] == "," else { break }
                    index = end + 1
                    argument += 1
                }
                guard argument == 3, isCode(index) else { continue }
                starts.append(index)
                // A message with no literal of its own must be an error
                // variable, whose assignments are scanned below; any other
                // name or a helper call would add texts this cannot see.
                let message = cppExpression(in: text, from: index).expression
                let name = String(message).trimmingCharacters(in: .whitespacesAndNewlines)
                let isDefinition = name.contains("&")
                if samples(ofCppExpression: message).isEmpty, !isDefinition,
                   name.range(of: "^\(errorVariable)$", options: .regularExpression) == nil {
                    unscannable.append("\(file.lastPathComponent):\(line(of: index)): \(name)")
                }
            }
            let whole = NSRange(source.startIndex..<source.endIndex, in: source)
            for match in assignment.matches(in: source, range: whole) {
                guard let range = Range(match.range, in: source) else { continue }
                let start = source.distance(from: source.startIndex, to: range.upperBound)
                if isCode(start) { starts.append(start) }
            }
            for match in jsonError.matches(in: source, range: whole) {
                guard let range = Range(match.range, in: source), let value = Range(match.range(at: 1), in: source) else { continue }
                let offset = source.distance(from: source.startIndex, to: range.lowerBound)
                found.append(FirmwareErrorText(location: "\(file.lastPathComponent):\(line(of: offset))", sample: String(source[value])))
            }

            for start in starts.sorted() {
                let line = line(of: start)
                for sample in samples(ofCppExpression: cppExpression(in: text, from: start).expression) {
                    found.append(FirmwareErrorText(location: "\(file.lastPathComponent):\(line)", sample: sample))
                }
            }
        }
        return (found, unscannable)
    }

    /// A firmware error without a rule here reaches the person as raw English
    /// behind a generic sentence. This reads the firmware sources so that
    /// adding one there fails until `RinaErrorText.boardRules` covers it.
    func testEveryErrorTextInTheFirmwareSourcesHasARule() throws {
        let (texts, unscannable) = try firmwareErrorTexts()
        XCTAssertEqual(unscannable, [], "sendErrorReply message is neither a literal nor an error variable (name it err/…Error)")
        let samples = Set(texts.map(\.sample))
        // The scan itself must keep working: one text from each kind of site
        // and each source file that reports errors.
        for expected in [
            "empty CMD payload",                                         // sendErrorReply literal
            "group_start requires atUs (u64), intervalMs 17..2000, startFrame 0..65535", // wrapped call
            "unknown command: 7",                                        // literal + variable
            "7: saved_faces.json not found or unreadable",               // variable + literal
            "ids must list every face exactly once (bad id: 7)",         // literal + variable + literal
            "invalid mode",                                              // out["error"] =
            "JSON response exceeds capacity",                            // hand-built JSON literal
            "saved faces changed; reload before writing",                // `;` inside a literal
            "saved_faces.json must keep at least one type:\"default\" face", // escaped quotes
            "document.faces must be an array",                           // storage.cpp
            "packed frame is null",                                      // led_renderer.cpp
            "name too long (max 7 bytes)",                               // transport_ble.cpp
            "name too long (max 7 characters)",                          // transport_ble.cpp
        ] {
            XCTAssertTrue(samples.contains(expected), "firmware scan no longer finds: \(expected)")
        }
        XCTAssertGreaterThan(samples.count, 120)

        for text in texts {
            XCTAssertTrue(RinaErrorText.isKnownBoardText(text.sample),
                          "\(text.location): no RinaErrorText rule for firmware error \"\(text.sample)\"")
            let message = RinaErrorText.boardMessage(text.sample, code: 400)
            assertSpecific(message)
            XCTAssertNotEqual(message, text.sample)
        }
    }

    // MARK: Board fallback

    func testUnknownTextFallsBackByCodeAndKeepsRawTextAndCode() {
        let cases: [(Int, String)] = [
            (400, "面板拒绝了请求"), (404, "面板上找不到请求的内容"), (409, "面板状态已变化，请刷新后重试"),
            (413, "发送的内容超出面板限制"), (500, "面板内部错误"), (503, "面板暂时无法处理请求"),
            (507, "面板内存不足"), (418, "面板返回了错误"),
        ]
        for (code, head) in cases {
            let raw = "some brand new firmware text \(code)"
            XCTAssertFalse(RinaErrorText.isKnownBoardText(raw))
            let message = RinaErrorText.boardMessage(raw, code: code)
            XCTAssertTrue(message.contains(raw), message)
            XCTAssertTrue(message.contains(String(code)), message)
            XCTAssertTrue(message.contains(localized(head)), message)
            XCTAssertEqual(message, String(format: localized("%1$@（%2$lld）：%3$@"), localized(head), code, raw))
        }
        let heads = Set(cases.map { RinaErrorText.boardMessage("x", code: $0.0) })
        XCTAssertEqual(heads.count, cases.count, "each code class has its own sentence")
    }

    func testFallbackWithOnlyTextOrOnlyCode() {
        let textOnly = RinaErrorText.boardMessage("denied by policy", code: nil)
        XCTAssertEqual(textOnly, String(format: localized("%1$@：%2$@"), localized("面板返回了错误"), "denied by policy"))
        XCTAssertTrue(textOnly.contains("denied by policy"))

        let codeOnly = RinaErrorText.boardMessage("", code: 503)
        XCTAssertEqual(codeOnly, String(format: localized("%1$@（%2$lld）"), localized("面板暂时无法处理请求"), 503))
        XCTAssertTrue(codeOnly.contains("503"))
    }

    func testNoTextAndNoCodeIsTheUnknownBoardError() {
        let expected = localized("面板返回了未知错误")
        XCTAssertEqual(RinaErrorText.boardMessage(nil, code: nil), expected)
        XCTAssertEqual(RinaErrorText.boardMessage("", code: nil), expected)
        XCTAssertEqual(RinaErrorText.boardMessage(" \n", code: nil), expected)
    }

    // MARK: RinaLinkError

    func testRinaLinkErrorDescriptionIsTheBoardMessageAndRawTextStays() {
        let error = RinaLinkError(error: "scroll upload was superseded", code: 409)
        XCTAssertEqual(error.error, "scroll upload was superseded")
        XCTAssertEqual(error.boardText, "scroll upload was superseded")
        XCTAssertEqual(error.errorDescription, RinaErrorText.boardMessage("scroll upload was superseded", code: 409))
        XCTAssertEqual(error.localizedDescription, error.errorDescription)
        XCTAssertEqual(RinaErrorText.message(for: error), error.errorDescription)
        XCTAssertEqual((error as any Error).rinaUserMessage, error.errorDescription)
    }

    func testErrorFramePayloadWellFormedDecodesExactly() throws {
        let original = RinaLinkError(error: "unexpected chunk offset", code: 400, expectedOffset: 188)
        let payload = try JSONEncoder().encode(original)
        XCTAssertEqual(RinaLinkError(errorFramePayload: payload), original)
        XCTAssertEqual(RinaLinkError(errorFramePayload: Data(#"{"error":"busy","code":409}"#.utf8)),
                       RinaLinkError(error: "busy", code: 409))
    }

    func testErrorFramePayloadReadsLooseFields() {
        let message = RinaLinkError(errorFramePayload: Data(#"{"ok":false,"message":"flash busy","code":"503"}"#.utf8))
        XCTAssertEqual(message, RinaLinkError(error: "flash busy", code: 503))

        let nested = RinaLinkError(errorFramePayload: Data(#"{"error":{"message":"nested"},"status":500}"#.utf8))
        XCTAssertEqual(nested, RinaLinkError(error: "nested", code: 500))

        let codeOnly = RinaLinkError(errorFramePayload: Data(#"{"ok":false,"code":507}"#.utf8))
        XCTAssertEqual(codeOnly, RinaLinkError(error: "", code: 507))
        XCTAssertTrue(RinaErrorText.message(for: codeOnly).contains("507"))

        let boolCode = RinaLinkError(errorFramePayload: Data(#"{"msg":"x","code":true}"#.utf8))
        XCTAssertEqual(boolCode, RinaLinkError(error: "x"))
    }

    func testErrorFramePayloadFallsBackToTextThenEmpty() {
        let truncated = RinaLinkError(errorFramePayload: Data(#"  {"ok":false,"error":"LittleFS is not mou"#.utf8))
        XCTAssertEqual(truncated.error, #"{"ok":false,"error":"LittleFS is not mou"#)
        XCTAssertNil(truncated.code)
        XCTAssertTrue(RinaErrorText.message(for: truncated).contains("LittleFS is not mou"))

        let fragment = RinaLinkError(errorFramePayload: Data(#""plain string""#.utf8))
        XCTAssertEqual(fragment.error, "plain string")

        let long = RinaLinkError(errorFramePayload: Data(String(repeating: "x", count: 5000).utf8))
        XCTAssertEqual(long.error.count, RinaLinkError.maxUndecodableTextLength + 1)

        let unknown = localized("面板返回了未知错误")
        XCTAssertEqual(RinaErrorText.message(for: RinaLinkError(errorFramePayload: Data())), unknown)
        XCTAssertEqual(RinaErrorText.message(for: RinaLinkError(errorFramePayload: Data([0xFF, 0xFE, 0x80]))), unknown)
        XCTAssertEqual(RinaErrorText.message(for: RinaLinkError(errorFramePayload: Data("{}".utf8))), unknown)
    }

    // MARK: Other errors

    func testTransportAndLocalizedErrorsUseTheirOwnDescription() {
        XCTAssertEqual(RinaErrorText.message(for: RinaTransportError.timeout), localized("面板响应超时"))
        XCTAssertEqual(RinaErrorText.message(for: RinaTransportError.underlying("具体原因")), "具体原因")
        XCTAssertEqual(RinaErrorText.message(for: PackedFrameParseError.wrongIntCount(3)),
                       String(format: localized("画面数据需要 47 个整数，实际是 %lld 个"), 3))
    }

    func testCancellationErrorUsesTheCancelledString() {
        XCTAssertEqual(RinaErrorText.message(for: CancellationError()), localized("操作已取消"))
        XCTAssertEqual(RinaErrorText.message(for: CancellationError()),
                       RinaErrorText.message(for: RinaTransportError.cancelled))
    }

    private struct Reply: Decodable {
        struct Face: Decodable { let frameHex: String }
        let faces: [Face]
        let gen: Int
    }

    private func decodingError(_ json: String) -> any Error {
        do {
            _ = try JSONDecoder().decode(Reply.self, from: Data(json.utf8))
            XCTFail("expected a decoding error")
            return CancellationError()
        } catch {
            return error
        }
    }

    func testDecodingErrorNamesTheField() {
        let missing = RinaErrorText.message(for: decodingError(#"{"faces":[{"frameHex":"00"},{}],"gen":1}"#))
        XCTAssertEqual(missing, String(format: localized("数据无法解析：缺少字段 %@"), "faces[1].frameHex"))

        let mismatch = RinaErrorText.message(for: decodingError(#"{"faces":[],"gen":"one"}"#))
        XCTAssertEqual(mismatch, String(format: localized("数据无法解析：字段 %@ 的类型不符"), "gen"))

        let null = RinaErrorText.message(for: decodingError(#"{"faces":[],"gen":null}"#))
        XCTAssertTrue(null.contains("gen"), null)

        let garbage = RinaErrorText.message(for: decodingError("not json"))
        XCTAssertEqual(garbage, localized("数据无法解析：格式不正确"))

        for message in [missing, mismatch, null, garbage] { assertSpecific(message) }
    }

    private enum PlainError: Error { case somethingOdd(Int) }

    func testPlainErrorKeepsItsDescribedValue() {
        let message = RinaErrorText.message(for: PlainError.somethingOdd(7))
        XCTAssertEqual(message, String(format: localized("发生未知错误：%@"), "somethingOdd(7)"))
        XCTAssertTrue(message.contains("somethingOdd(7)"))
        XCTAssertFalse(message.contains("couldn’t be completed"))
        XCTAssertEqual(PlainError.somethingOdd(7).rinaUserMessage, message)
    }

    private struct BlankDescription: LocalizedError {
        var errorDescription: String? { "  " }
    }

    func testBlankLocalizedDescriptionFallsThroughToGeneric() {
        let message = RinaErrorText.message(for: BlankDescription())
        XCTAssertTrue(message.contains("BlankDescription"), message)
    }

    func testSystemNSErrorUsesItsOwnLocalizedDescription() {
        let error = NSError(domain: NSCocoaErrorDomain, code: 4,
                            userInfo: [NSLocalizedDescriptionKey: "The file doesn’t exist."])
        XCTAssertEqual(RinaErrorText.message(for: error), "The file doesn’t exist.")

        let url = URLError(.notConnectedToInternet)
        XCTAssertEqual(RinaErrorText.message(for: url), (url as NSError).localizedDescription)
    }

    // MARK: Conformances added alongside

    func testCoreErrorEnumsDescribeTheirValues() {
        XCTAssertTrue(LivePerformanceScriptError.badKeyframe(line: 12, text: "3!oops").localizedDescription.contains("12"))
        XCTAssertTrue(LivePerformanceScriptError.badKeyframe(line: 12, text: "3!oops").localizedDescription.contains("3!oops"))
        let part = LivePerformanceScriptError.unknownPart(line: 4, group: .mouth, value: "999").localizedDescription
        XCTAssertTrue(part.contains("4") && part.contains("999") && part.contains(PartGroup.mouth.displayName), part)
        XCTAssertTrue(StitchedScreenLayout.LayoutError.invalidGap(index: 1, value: 12).localizedDescription.contains("12"))
        XCTAssertTrue(GroupScrollBitmap.BuildError.tooManyFrames(frameCount: 4000, limit: 3072)
            .localizedDescription.contains("4000"))
        XCTAssertTrue(RinaResources.LoaderError.resourceNotFound(name: "ark12", ext: "json")
            .localizedDescription.contains("ark12.json"))
        XCTAssertTrue(PackedFrameParseError.intOutOfRange(300).localizedDescription.contains("300"))
        XCTAssertTrue(ScrollRasterizer.RasterizerError.tooManyFrames(projected: 5000).localizedDescription.contains("5000"))
        let all: [any Error] = [
            ArkPixelFont.FontError.invalidFormat, ArkPixelFont.FontError.invalidGlyphTable,
            GroupScrollBitmap.BuildError.emptyText, LivePerformanceScriptError.empty,
            PackedFrameParseError.empty, ScrollRasterizer.RasterizerError.textTooLong,
            StitchedScreenLayout.LayoutError.invalidSlotCount(9),
        ]
        for error in all { assertSpecific(RinaErrorText.message(for: error)) }
    }
}
