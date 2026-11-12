import Foundation

/// One thing a person can tick in the board bar: a single board, or a whole
/// engaged stitch (its members cannot be ticked one by one).
public enum SelectionUnit: Hashable, Sendable, Codable {
    /// A board, by `physicalBoardID`.
    case board(String)
    /// An engaged stitch, by its `BoardGroup.id`.
    case stitch(UUID)

    private enum CodingKeys: String, CodingKey {
        case board, stitch
    }

    // Stored as `{"board": id}` or `{"stitch": uuid}`; the synthesized form
    // would nest the value under `_0`.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let id = try container.decodeIfPresent(String.self, forKey: .board) {
            self = .board(id)
        } else if let id = try container.decodeIfPresent(UUID.self, forKey: .stitch) {
            self = .stitch(id)
        } else {
            throw DecodingError.dataCorrupted(.init(
                codingPath: decoder.codingPath, debugDescription: "selection unit is neither a board nor a stitch"
            ))
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .board(let id): try container.encode(id, forKey: .board)
        case .stitch(let id): try container.encode(id, forKey: .stitch)
        }
    }
}

/// An engaged stitch as the pure selection and arbitration code sees it: its
/// id and its members left to right. The app builds these from its
/// `BoardGroup`s, so this package needs no app type.
public struct EngagedStitch: Equatable, Sendable {
    public var id: UUID
    /// `physicalBoardID`s in slot order.
    public var memberIDs: [String]

    /// Fewer boards than this cannot play as a stitch.
    public static let minMembers = 2

    public init(id: UUID, memberIDs: [String]) {
        self.id = id
        self.memberIDs = memberIDs
    }
}

/// The ordered set of units the next action applies to. It only names a
/// scope: no unit in it is special, and changing it sends nothing.
public struct BoardSelection: Equatable, Sendable, Codable {
    public private(set) var units: [SelectionUnit]

    public static let empty = BoardSelection(units: [], stitches: [])

    /// Builds a selection from raw ticks, see `normalise`.
    public init(units: [SelectionUnit], stitches: [EngagedStitch]) {
        self.units = Self.normalise(units, stitches: stitches)
    }

    /// Rewrites raw ticks into valid units, keeping the order of first
    /// appearance: a board that belongs to an engaged stitch becomes that
    /// stitch, a stitch that is not engaged is dropped, and a unit named
    /// twice is kept once.
    public static func normalise(_ units: [SelectionUnit], stitches: [EngagedStitch]) -> [SelectionUnit] {
        var seen = Set<SelectionUnit>()
        var out: [SelectionUnit] = []
        for unit in units {
            let resolved: SelectionUnit
            switch unit {
            case .board(let id):
                resolved = stitches.first { $0.memberIDs.contains(id) }.map { .stitch($0.id) } ?? unit
            case .stitch(let id):
                guard stitches.contains(where: { $0.id == id }) else { continue }
                resolved = unit
            }
            if seen.insert(resolved).inserted { out.append(resolved) }
        }
        return out
    }

    /// The same scope after the engaged stitches changed from `old` to
    /// `new`: a selected stitch that was taken apart becomes its former
    /// members, and selected boards that were stitched become that stitch.
    public func updated(from old: [EngagedStitch], to new: [EngagedStitch]) -> BoardSelection {
        let ticks = units.flatMap { unit -> [SelectionUnit] in
            guard case .stitch(let id) = unit, !new.contains(where: { $0.id == id }),
                  let former = old.first(where: { $0.id == id }) else { return [unit] }
            return former.memberIDs.map(SelectionUnit.board)
        }
        return BoardSelection(units: ticks, stitches: new)
    }

    /// The boards the selection covers, in unit order and then slot order,
    /// each once. A stitch that is no longer engaged contributes nothing.
    public func expand(stitches: [EngagedStitch]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for unit in units {
            let ids: [String]
            switch unit {
            case .board(let id): ids = [id]
            case .stitch(let id): ids = stitches.first { $0.id == id }?.memberIDs ?? []
            }
            for id in ids where seen.insert(id).inserted { out.append(id) }
        }
        return out
    }
}
