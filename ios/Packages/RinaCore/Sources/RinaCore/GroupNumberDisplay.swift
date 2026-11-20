import Foundation

/// The rules of "Show numbers": which number each board of a group shows.
public enum GroupNumberRules {
    /// How long the numbers stay up. Fixed, not a setting.
    public static let durationMs = 3000

    /// The number each board shows: its position in `order`, counted from 1,
    /// for the boards in `showing`. A board that cannot show one (offline,
    /// taken by another output) keeps its position, so the others' numbers
    /// do not move. The board's digit overlay has one digit (1...9).
    public static func numbers(order: [String], showing: Set<String>) -> [String: Int] {
        var result: [String: Int] = [:]
        for (slot, board) in order.enumerated() where slot < 9 && showing.contains(board) && result[board] == nil {
            result[board] = slot + 1
        }
        return result
    }
}

/// What a group looks like at one moment, as far as its numbers go.
public struct GroupNumberScene: Equatable, Sendable {
    /// `physicalBoardID`s in slot order.
    public var order: [String]
    /// Members that can show a number now: connected, able to, and not
    /// playing in another group's stitch.
    public var reachable: Set<String>
    /// Members with a link, whether or not they can show a number.
    public var connected: Set<String>
    /// The group's stitched text is being prepared, playing or paused, or a
    /// group scroll this app does not drive runs on its boards.
    public var isPlaybackLocked: Bool

    /// - Parameter connected: Nil when every connected member is reachable.
    public init(order: [String], reachable: Set<String>, connected: Set<String>? = nil,
                isPlaybackLocked: Bool = false) {
        self.order = order
        self.reachable = reachable
        self.connected = (connected ?? []).union(reachable)
        self.isPlaybackLocked = isPlaybackLocked
    }
}

/// The state of "Show numbers" for every group: on, off, expiry and restart,
/// and what each board should be showing as a result. It holds no clock and
/// sends nothing; the app tells it what happened and applies `shown`.
///
/// A board shows a number for one group at a time: of the groups that are on
/// and have it, the one whose switch was turned on last.
public struct GroupNumberDirector: Sendable {
    public enum Refusal: Equatable, Sendable {
        /// The group's stitched text is on its boards.
        case playing
        /// No member can show a number now.
        case noBoards
    }

    /// What one board should be showing.
    public struct Shown: Equatable, Sendable {
        public let group: UUID
        public let number: Int
        /// When the number goes away by itself.
        public let untilMs: Int64

        public init(group: UUID, number: Int, untilMs: Int64) {
            self.group = group
            self.number = number
            self.untilMs = untilMs
        }
    }

    private struct Display: Sendable {
        var untilMs: Int64
        var numbers: [String: Int]
        /// Boards another output took, or that refused the number. A board
        /// that drops its link is forgotten here: it returns as a new board.
        var dropped: Set<String> = []
        /// The order the switches were turned on in.
        var asked: Int
    }

    private var displays: [UUID: Display] = [:]
    private var asks = 0

    public init() {}

    // MARK: Reads

    public func isOn(_ group: UUID) -> Bool { displays[group] != nil }

    public var groupsOn: Set<UUID> { Set(displays.keys) }

    /// By `physicalBoardID`: the number each board should be showing.
    public var shown: [String: Shown] {
        var result: [String: Shown] = [:]
        for (group, display) in displays {
            for (board, number) in display.numbers {
                result[board] = Shown(group: group, number: number, untilMs: display.untilMs)
            }
        }
        return result
    }

    /// When the next group's numbers end by themselves.
    public var nextExpiryMs: Int64? { displays.values.map(\.untilMs).min() }

    // MARK: Events

    /// The switch was turned on. Starts the group's three seconds, also when
    /// it is on already. Boards another output took earlier are asked again:
    /// this is a new request.
    @discardableResult
    public mutating func turnOn(_ group: UUID, scene: GroupNumberScene, nowMs: Int64) -> Refusal? {
        expire(nowMs: nowMs)
        if scene.isPlaybackLocked {
            displays[group] = nil
            return .playing
        }
        let numbers = GroupNumberRules.numbers(order: scene.order, showing: scene.reachable)
        guard !numbers.isEmpty else {
            displays[group] = nil
            return .noBoards
        }
        asks += 1
        displays[group] = Display(untilMs: nowMs + Int64(GroupNumberRules.durationMs), numbers: numbers, asked: asks)
        // Asked last: its boards stop showing another group's number.
        for other in displays.keys where other != group {
            for board in numbers.keys { displays[other]?.numbers[board] = nil }
        }
        dropEmpty()
        return nil
    }

    /// The switch was turned off, or the group went out of view.
    public mutating func turnOff(_ group: UUID) { displays[group] = nil }

    public mutating func turnOffAll() { displays = [:] }

    /// Something changed, or time passed. `scenes` holds the groups that are
    /// on; one with no scene no longer exists.
    ///
    /// - A number that changed (a reorder, a member removed in front) starts
    ///   the three seconds again, so the new number can be read.
    /// - A board that joined or came back shows its number for the time left.
    /// - A board that left or dropped stops; the rest stay as they are.
    /// - A board two groups share shows the number of the one asked last.
    /// - The group's stitch taking its boards ends the numbers.
    public mutating func refresh(scenes: [UUID: GroupNumberScene], nowMs: Int64) {
        expire(nowMs: nowMs)
        // The group asked last goes first and keeps the boards it shares; a
        // group asked earlier that is still on has them back once that one
        // is over.
        var claimed: Set<String> = []
        for group in displays.keys.sorted(by: { displays[$0]!.asked > displays[$1]!.asked }) {
            guard var display = displays[group] else { continue }
            guard let scene = scenes[group], !scene.isPlaybackLocked else {
                displays[group] = nil
                continue
            }
            display.dropped.formIntersection(scene.connected)
            let showing = scene.reachable.subtracting(display.dropped).subtracting(claimed)
            let numbers = GroupNumberRules.numbers(order: scene.order, showing: showing)
            if numbers.contains(where: { board, number in
                display.numbers[board].map { $0 != number } ?? false
            }) {
                display.untilMs = nowMs + Int64(GroupNumberRules.durationMs)
            }
            display.numbers = numbers
            claimed.formUnion(numbers.keys)
            displays[group] = display
        }
        dropEmpty()
    }

    /// Another output took the board (a face, a text, a stitch): it wins, and
    /// the board is not shown a number again until the switch is turned on.
    public mutating func boardTaken(_ board: String) {
        // In every group that is on, also one that gave the board up to a
        // group asked later: it must not have it back.
        for group in displays.keys {
            displays[group]?.numbers[board] = nil
            displays[group]?.dropped.insert(board)
        }
        dropEmpty()
    }

    /// The board did not take the number `group` sent it.
    public mutating func sendFailed(board: String, group: UUID) {
        drop(board, from: group)
        dropEmpty()
    }

    // MARK: Private

    private mutating func drop(_ board: String, from group: UUID) {
        guard displays[group]?.numbers[board] != nil else { return }
        displays[group]?.numbers[board] = nil
        displays[group]?.dropped.insert(board)
    }

    private mutating func expire(nowMs: Int64) {
        displays = displays.filter { $0.value.untilMs > nowMs }
    }

    /// A group none of whose boards shows a number is off.
    private mutating func dropEmpty() {
        displays = displays.filter { !$0.value.numbers.isEmpty }
    }
}
