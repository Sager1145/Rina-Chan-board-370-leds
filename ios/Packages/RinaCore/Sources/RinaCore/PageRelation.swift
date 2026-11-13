import Foundation

/// The kinds of output a board can be in. Whether a request "changes the
/// board's mode" is decided by group, not by tier: a face over an auto cycle
/// stays in one group, a face over a scroll does not.
public enum ModeGroup: Sendable, CaseIterable {
    case face, text, lipSync, performance, video, debug
}

/// A page whose main action puts boards into one mode group.
public enum ContentPage: String, Sendable, CaseIterable {
    case control, text, lipSync, performance, video

    public var modeGroup: ModeGroup {
        switch self {
        case .control: return .face
        case .text: return .text
        case .lipSync: return .lipSync
        case .performance: return .performance
        case .video: return .video
        }
    }
}

extension OutputArbitration.BoardMode {
    /// `nil` while unknown or offline: there is nothing to compare.
    public var modeGroup: ModeGroup? {
        switch self {
        case .idle, .manualFace, .auto, .liveStream: return .face
        case .textScroll, .syncedText, .observedTimeline: return .text
        // A stitch that is not scrolling shows whatever it was last sent,
        // which is a face unless something else says otherwise.
        case .stitched(_, let phase): return phase.locksOutput ? .text : .face
        case .lipSync: return .lipSync
        case .performance: return .performance
        case .video: return .video
        case .debug: return .debug
        case .unknown, .offline: return nil
        }
    }
}

extension OutputArbitration.Content {
    public var modeGroup: ModeGroup {
        switch self {
        case .face, .faceStep, .auto, .liveStream: return .face
        case .text: return .text
        case .lipSync: return .lipSync
        case .performance: return .performance
        case .video: return .video
        case .debug: return .debug
        }
    }
}

/// How the boards in scope stand to the page that is showing them. It
/// decides what the page displays and which of its controls work. It is
/// computed from what the boards report, never from what a page's model
/// remembers having started, and it sends nothing.
public enum PageRelation {
    public enum Board: Equatable, Sendable {
        /// The board is in the page's mode group.
        case own
        case other(OutputArbitration.BoardMode)
        case offline
        /// Connected, first status not in yet.
        case unknown
    }

    /// What the page's main action is for one board.
    public enum Access: Equatable, Sendable {
        /// Controlled directly, nothing is asked.
        case direct
        /// An explicitly labelled switch, then the mode-switch confirmation.
        case modeSwitch
        /// An explicitly labelled switch, then the stitch confirmation
        /// (never a mode-switch confirmation on top).
        case stitchConfirm
        case unavailable
    }

    public enum Summary: Equatable, Sendable {
        case allOwn, allOther, mixed
        /// No board in scope is connected (or the scope is empty).
        case allOffline
        /// A connected board has not reported yet; nothing is decided
        /// about the scope until it has.
        case reading
    }

    public struct Resolution: Equatable, Sendable {
        public var page: ContentPage
        /// In scope order.
        public var boards: [(id: String, relation: Board)]
        public var summary: Summary

        public var own: [String] { boards.filter { $0.relation == .own }.map(\.id) }

        /// The boards the page's main action would take out of another mode.
        public var switching: [(id: String, mode: OutputArbitration.BoardMode)] {
            boards.compactMap { board in
                if case .other(let mode) = board.relation { return (board.id, mode) }
                return nil
            }
        }

        public static func == (lhs: Resolution, rhs: Resolution) -> Bool {
            lhs.page == rhs.page && lhs.summary == rhs.summary
                && lhs.boards.map(\.id) == rhs.boards.map(\.id)
                && lhs.boards.map(\.relation) == rhs.boards.map(\.relation)
        }
    }

    public static func relation(of mode: OutputArbitration.BoardMode, to page: ContentPage) -> Board {
        switch mode {
        case .offline: return .offline
        case .unknown: return .unknown
        default: return mode.modeGroup == page.modeGroup ? .own : .other(mode)
        }
    }

    public static func access(to mode: OutputArbitration.BoardMode, from page: ContentPage) -> Access {
        switch relation(of: mode, to: page) {
        case .own: return .direct
        case .offline, .unknown: return .unavailable
        case .other(let mode): return mode.tier == .t3 ? .stitchConfirm : .modeSwitch
        }
    }

    public static func resolve(page: ContentPage,
                               boards: [(id: String, mode: OutputArbitration.BoardMode)]) -> Resolution {
        let relations = boards.map { (id: $0.id, relation: relation(of: $0.mode, to: page)) }
        let connected = relations.map(\.relation).filter { $0 != .offline }
        let summary: Summary
        if connected.isEmpty {
            summary = .allOffline
        } else if connected.contains(.unknown) {
            summary = .reading
        } else if connected.allSatisfy({ $0 == .own }) {
            summary = .allOwn
        } else if connected.contains(.own) {
            summary = .mixed
        } else {
            summary = .allOther
        }
        return Resolution(page: page, boards: relations, summary: summary)
    }
}
