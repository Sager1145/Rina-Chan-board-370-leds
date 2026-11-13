import CoreTransferable
import Foundation
import UniformTypeIdentifiers

// MARK: - Entry

enum DebugLogLevel: Int, Comparable, CaseIterable, Identifiable, Sendable {
    case debug = 0
    case info = 1
    case warn = 2
    case error = 3

    static func < (lhs: DebugLogLevel, rhs: DebugLogLevel) -> Bool { lhs.rawValue < rhs.rawValue }

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .debug: return NSLocalizedString("详细", comment: "debug log level")
        case .info: return NSLocalizedString("信息", comment: "debug log level")
        case .warn: return NSLocalizedString("警告", comment: "debug log level")
        case .error: return NSLocalizedString("错误", comment: "debug log level")
        }
    }

    /// The one-letter column of a log line, the same in every language so an
    /// exported file reads the same wherever it was made.
    var letter: String {
        switch self {
        case .debug: return "D"
        case .info: return "I"
        case .warn: return "W"
        case .error: return "E"
        }
    }

    /// A firmware `EV_LOG` level ("E", "warn", "INFO" …).
    init(firmwareLevel: String?) {
        switch firmwareLevel?.uppercased().first {
        case "E": self = .error
        case "W": self = .warn
        case "D", "V": self = .debug
        default: self = .info
        }
    }
}

enum DebugLogSource: String, CaseIterable, Identifiable, Sendable {
    case app
    case firmware

    var id: String { rawValue }
    var label: String {
        switch self {
        case .app: return NSLocalizedString("应用", comment: "debug log source")
        case .firmware: return NSLocalizedString("固件", comment: "debug log source")
        }
    }
}

/// The board a log line is about: its session's id and the name it had when
/// the line was written.
struct DebugLogBoard: Identifiable, Hashable, Sendable {
    let id: UUID
    var name: String
}

struct DebugLogEntry: Identifiable, Equatable, Sendable {
    /// Counts up for the life of the log, so a row keeps its identity while
    /// lines are added after it and dropped before it.
    let id: Int
    let date: Date
    let source: DebugLogSource
    let level: DebugLogLevel
    /// `nil` for a line about the app itself.
    let boardID: UUID?
    let boardName: String?
    /// The firmware's tag, kept apart from the message so it can be filtered.
    let tag: String?
    let message: String

    init(id: Int, date: Date = Date(), source: DebugLogSource = .app, level: DebugLogLevel,
         board: DebugLogBoard? = nil, tag: String? = nil, message: String) {
        self.id = id
        self.date = date
        self.source = source
        self.level = level
        boardID = board?.id
        boardName = board?.name
        self.tag = tag
        self.message = message
    }

    private static let timeFormat = Date.VerbatimFormatStyle(
        format: "\(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits):\(second: .twoDigits).\(secondFraction: .fractional(3))",
        timeZone: .current, calendar: Calendar(identifier: .gregorian))

    var timeString: String { date.formatted(Self.timeFormat) }

    /// `HH:mm:ss.SSS  L  板名  tag  消息`: the row on screen and the line of
    /// an export. A line about the app itself has the source where the
    /// board's name would be.
    var line: String {
        var columns = [timeString, level.letter, boardName ?? source.label]
        if let tag { columns.append(tag) }
        columns.append(message)
        return columns.joined(separator: "  ")
    }
}

// MARK: - Filter

/// What the log page shows. The page's own: it neither reads nor writes the
/// board the other pages control or the board Settings is configuring.
struct DebugLogFilter: Equatable, Sendable {
    var levels: Set<DebugLogLevel> = [.error, .warn, .info]
    /// `nil` shows every source.
    var source: DebugLogSource?
    /// `nil` shows every tag.
    var tag: String?
    /// `nil` shows every board and the app's own lines.
    var boardID: UUID?
    var search = ""

    func matches(_ entry: DebugLogEntry) -> Bool {
        guard levels.contains(entry.level),
              source == nil || entry.source == source,
              tag == nil || entry.tag == tag,
              boardID == nil || entry.boardID == boardID else { return false }
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return true }
        return entry.message.localizedCaseInsensitiveContains(query)
            || entry.tag?.localizedCaseInsensitiveContains(query) == true
            || entry.boardName?.localizedCaseInsensitiveContains(query) == true
    }
}

// MARK: - Export

/// Turns log lines into text that can leave the app: passwords, tokens and
/// authorization values are hidden. Not tied to an actor, so an export of the
/// whole buffer runs off the main one.
enum DebugLogExporter {
    static func redactedText(_ entries: [DebugLogEntry]) -> String {
        entries.map { redact($0.line) }.joined(separator: "\n")
    }

    // Compiled once: an export runs these over every line of the buffer.
    private static let quotedValuePattern = #"\"(?:\\.|[^\"\\])*\"|'(?:\\.|[^'\\])*'"#
    // Authorization header values commonly contain a scheme and credential
    // separated by whitespace. Redact the complete value before applying
    // the generic single-value rule below.
    private static let authorizationExpression = try? NSRegularExpression(
        pattern: #"(?i)(\"?authorization\"?\s*[:=]\s*)("# + quotedValuePattern + #"|[^\r\n,}\]]+)"#
    )
    private static let sensitiveValueExpression = try? NSRegularExpression(
        pattern: #"(?i)(\"?(?:password|passwd|pwd|psk|secret|token)\"?\s*[:=]\s*)("# + quotedValuePattern + #"|[^\s,}\]]+)"#
    )

    static func redact(_ value: String) -> String {
        let hidden = NSLocalizedString("<已隐藏>", comment: "redacted debug value placeholder")

        return [authorizationExpression, sensitiveValueExpression].reduce(value) { redacted, expression in
            guard let expression else { return redacted }
            let range = NSRange(redacted.startIndex..<redacted.endIndex, in: redacted)
            return expression.stringByReplacingMatches(in: redacted,
                                                       range: range,
                                                       withTemplate: "$1\(hidden)")
        }
    }
}

/// The log as a `.log` file for the share sheet. The text is only redacted
/// and written when something asks for the file, off the main actor: making
/// one of these for a `ShareLink` costs nothing.
struct RedactedLogFile: Transferable {
    let entries: [DebugLogEntry]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .log) { file in
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("rina-\(Int(Date().timeIntervalSince1970)).log")
            try DebugLogExporter.redactedText(file.entries).write(to: url, atomically: true, encoding: .utf8)
            return SentTransferredFile(url)
        }
    }
}
