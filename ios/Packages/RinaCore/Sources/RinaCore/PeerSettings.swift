import Foundation

/// The settings every selected board is given alike: brightness, colour and
/// auto interval. No board's value is the reference; what a control shows is
/// worked out from all of them.
public enum PeerSettings {
    public enum Field: String, CaseIterable, Codable, Sendable {
        case brightness, color, autoInterval
    }

    /// One value of one setting.
    public enum Value: Equatable, Sendable {
        /// Raw firmware brightness.
        case brightness(Int)
        /// `#rrggbb`. Compared without regard to case.
        case color(String)
        case autoInterval(ms: Int)

        public var field: Field {
            switch self {
            case .brightness: return .brightness
            case .color: return .color
            case .autoInterval: return .autoInterval
            }
        }

        /// The command that writes this value to a board.
        public var command: RinaCommand {
            switch self {
            case .brightness(let raw): return .setBrightness(raw: raw)
            case .color(let hex): return .setColor(hex: hex)
            case .autoInterval(let ms): return .setAutoInterval(ms: ms)
            }
        }

        public static func == (lhs: Value, rhs: Value) -> Bool {
            switch (lhs, rhs) {
            case (.brightness(let a), .brightness(let b)): return a == b
            case (.color(let a), .color(let b)): return a.lowercased() == b.lowercased()
            case (.autoInterval(let a), .autoInterval(let b)): return a == b
            default: return false
            }
        }
    }

    /// A value for each setting that has one: what was asked of a unit, or
    /// what a board reports.
    public struct Values: Equatable, Codable, Sendable {
        public var brightness: Int?
        public var colorHex: String?
        public var autoIntervalMs: Int?

        public init(brightness: Int? = nil, colorHex: String? = nil, autoIntervalMs: Int? = nil) {
            self.brightness = brightness
            self.colorHex = colorHex
            self.autoIntervalMs = autoIntervalMs
        }

        /// What a board's status says its settings are.
        public init(reported renderer: RendererStatus?) {
            self.init(brightness: renderer?.brightness, colorHex: renderer?.color,
                      autoIntervalMs: renderer?.autoIntervalMs)
        }

        public var isEmpty: Bool { Field.allCases.allSatisfy { self[$0] == nil } }

        public subscript(field: Field) -> Value? {
            get {
                switch field {
                case .brightness: return brightness.map(Value.brightness)
                case .color: return colorHex.map(Value.color)
                case .autoInterval: return autoIntervalMs.map(Value.autoInterval)
                }
            }
            set {
                switch field {
                case .brightness: brightness = nil
                case .color: colorHex = nil
                case .autoInterval: autoIntervalMs = nil
                }
                switch newValue {
                case .brightness(let raw): brightness = raw
                case .color(let hex): colorHex = hex
                case .autoInterval(let ms): autoIntervalMs = ms
                case nil: break
                }
            }
        }

        public static func == (lhs: Values, rhs: Values) -> Bool {
            Field.allCases.allSatisfy { lhs[$0] == rhs[$0] }
        }
    }

    /// What a board counts as having: the value asked of it, or else the one
    /// it reports.
    public static func effective(desired: Values, reported: Values) -> Values {
        var out = reported
        for field in Field.allCases {
            if let value = desired[field] { out[field] = value }
        }
        return out
    }

    /// One setting across the selected boards.
    public enum Summary: Equatable, Sendable {
        /// No selected board has a value.
        case unknown
        case uniform(Value)
        /// The boards differ: each board's value, in board order.
        case mixed([Value])

        /// The one value every board has.
        public var uniformValue: Value? {
            if case .uniform(let value) = self { return value }
            return nil
        }
    }

    /// - Parameter boards: each selected board's effective values. A board
    ///   with no value for `field` (offline and never asked) is left out.
    public static func summary(of field: Field, boards: [Values]) -> Summary {
        let values = boards.compactMap { $0[field] }
        guard let first = values.first else { return .unknown }
        return values.allSatisfy { $0 == first } ? .uniform(first) : .mixed(values)
    }

    /// A setting on which a board does not have what was asked of it.
    public struct Difference: Equatable, Sendable {
        public var reported: Value
        public var desired: Value

        public var field: Field { desired.field }

        public init(reported: Value, desired: Value) {
            self.reported = reported
            self.desired = desired
        }
    }

    public static func differences(desired: Values, reported: Values) -> [Difference] {
        Field.allCases.compactMap { field in
            guard let want = desired[field], let have = reported[field], want != have else { return nil }
            return Difference(reported: have, desired: want)
        }
    }

    /// Whether a board's report replaces what was asked of it: it reports a
    /// value the app did not send, so someone changed it on the board or
    /// from another device. A report that merely still shows the old value
    /// (a write failed) keeps the request, and so does any report while a
    /// write is on its way.
    ///
    /// - Parameter previous: the board's last report on this link, nil for
    ///   the first one.
    public static func reportReplacesRequest(
        desired: Value?, reported: Value?, previous: Value?, isWriting: Bool
    ) -> Bool {
        guard let desired, let reported, !isWriting else { return false }
        return reported != desired && reported != previous
    }
}

/// The master brightness of several units (design 3.6, F1): one slider whose
/// position is their mean and whose movement is added to every unit, so the
/// differences between boards placed in different spots are kept. A unit at
/// its limit stops and the others go on. Nothing here sets a unit to
/// another unit's value.
public enum RelativeBrightness {
    /// A unit as a drag began: its value then, and what its board accepts.
    public struct Start: Equatable, Sendable {
        public let value: Int
        public let range: ClosedRange<Int>

        public init(value: Int, range: ClosedRange<Int>) {
            self.value = value
            self.range = range
        }
    }

    /// The master's position: the mean of the units' values, rounded.
    public static func mean(_ values: [Int]) -> Int? {
        guard !values.isEmpty else { return nil }
        return Int((Double(values.reduce(0, +)) / Double(values.count)).rounded())
    }

    /// The units' new values after the master moved by `delta` since the drag
    /// began. Always computed from the values at the start of the drag, so
    /// dragging back restores what a limit had flattened.
    public static func moved(_ starts: [Start], by delta: Int) -> [Int] {
        starts.map { min($0.range.upperBound, max($0.range.lowerBound, $0.value + delta)) }
    }
}
