import Foundation

/// What one board is doing, in the owner's eleven words (plus the three
/// states the wording table also has to cover). Built from the board's
/// mode and two facts the mode does not carry: whether its face cycle is
/// the app's device-clock one, and how many boards its stitch has.
public enum BoardActivity: Equatable, Sendable {
    case idle, manualFace
    /// The firmware's own auto cycle.
    case firmwareAuto(intervalMs: Int?)
    /// The cycle this app runs on every board's clock.
    case syncedCycle(intervalMs: Int?)
    case textScroll
    /// The same text on several boards, each its own scroll.
    case syncedText
    case stitched(slot: Int, size: Int?, phase: OutputArbitration.StitchPhase)
    case lipSync, performance, video
    /// Group timing this device did not start.
    case otherDeviceTimeline
    case offline
    /// Connected, first status not in yet.
    case reading
    case liveStream, debug

    public init(mode: OutputArbitration.BoardMode, isSyncedCycle: Bool, stitchSize: Int?, autoIntervalMs: Int?) {
        switch mode {
        case .idle: self = .idle
        case .manualFace: self = .manualFace
        case .auto: self = isSyncedCycle ? .syncedCycle(intervalMs: autoIntervalMs) : .firmwareAuto(intervalMs: autoIntervalMs)
        case .liveStream: self = .liveStream
        case .textScroll: self = .textScroll
        case .syncedText: self = .syncedText
        case .performance: self = .performance
        case .video: self = .video
        case .lipSync: self = .lipSync
        case .debug: self = .debug
        case .stitched(let slot, let phase): self = .stitched(slot: slot, size: stitchSize, phase: phase)
        case .observedTimeline: self = .otherDeviceTimeline
        case .unknown: self = .reading
        case .offline: self = .offline
        }
    }

    /// The state without its numbers (interval, slot, size, phase), to tell
    /// whether two boards are doing the same thing.
    public enum Kind: Hashable, Sendable {
        case idle, manualFace, firmwareAuto, syncedCycle, textScroll, syncedText, stitched
        case lipSync, performance, video, otherDeviceTimeline, offline, reading, liveStream, debug
    }

    public var kind: Kind {
        switch self {
        case .idle: return .idle
        case .manualFace: return .manualFace
        case .firmwareAuto: return .firmwareAuto
        case .syncedCycle: return .syncedCycle
        case .textScroll: return .textScroll
        case .syncedText: return .syncedText
        case .stitched: return .stitched
        case .lipSync: return .lipSync
        case .performance: return .performance
        case .video: return .video
        case .otherDeviceTimeline: return .otherDeviceTimeline
        case .offline: return .offline
        case .reading: return .reading
        case .liveStream: return .liveStream
        case .debug: return .debug
        }
    }
}

/// The banner every page shows at the top of its controls (A1): which tone
/// it has and what each board is doing. Wording is the app's; this is the
/// decision, from what the boards report. It sends nothing.
public struct ModeBanner: Equatable, Sendable {
    public enum Tone: String, Equatable, Sendable {
        /// What the boards do is what this page shows. No button.
        case neutral
        /// In another mode: the page's action would switch it.
        case switchNeeded
        /// Several boards in different modes.
        case mixed
        /// Driven by another device: taking it over is the button.
        case lockedByOtherDevice
        case notConnected
        /// A connected board has not said what it is doing yet.
        case reading
    }

    /// How a board stands to the page.
    public enum Relation: Equatable, Sendable {
        case own, other, offline, reading
    }

    /// One board of the scope. A per-board action ("加入拼接", "重新加入",
    /// "上传中 %") is attached to a line by the view, by this id.
    public struct Line: Equatable, Sendable, Identifiable {
        public var id: String
        public var name: String
        public var activity: BoardActivity
        public var relation: Relation
    }

    public var page: ContentPage
    public var tone: Tone
    /// The one activity every connected board shares; nil when mixed (also
    /// within the page's own mode group), not connected or still reading.
    public var activity: BoardActivity?
    public var lines: [Line]

    /// The boards the page's action would take out of another mode.
    public var switching: [Line] { lines.filter { $0.relation == .other } }
    /// Switching would take a board out of a stitch (A5).
    public var leavesStitch: Bool { switching.contains { $0.activity.kind == .stitched } }
    /// Switching would take over another device's run (the blue state).
    public var takesOver: Bool { switching.contains { $0.activity == .otherDeviceTimeline } }

    /// Whether the banner names each board on a line of its own: whenever
    /// several boards are in scope, whatever their modes. Decided from how
    /// many boards there are, never from what they do, so the rows of a
    /// target do not come and go when a board changes mode (N1 result (b)).
    public var listsEachBoard: Bool {
        lines.count > 1 && tone != .notConnected
    }

    public static func resolve(page: ContentPage, boards: [PageModeStatus.Board]) -> ModeBanner {
        let lines = boards.map { board -> Line in
            let relation: Relation
            switch PageRelation.relation(of: board.mode, to: page) {
            case .own: relation = .own
            case .other: relation = .other
            case .offline: relation = .offline
            case .unknown: relation = .reading
            }
            return Line(id: board.id, name: board.name, activity: board.activity, relation: relation)
        }
        let connected = lines.filter { $0.relation != .offline }
        func make(_ tone: Tone, _ activity: BoardActivity? = nil) -> ModeBanner {
            ModeBanner(page: page, tone: tone, activity: activity, lines: lines)
        }
        guard !connected.isEmpty else { return make(.notConnected) }
        guard !connected.contains(where: { $0.relation == .reading }) else { return make(.reading) }
        // Another device's run is always shown as locked, on the text page
        // too, where the page's own takeover button is the way in.
        if connected.allSatisfy({ $0.activity == .otherDeviceTimeline }) {
            return make(.lockedByOtherDevice, .otherDeviceTimeline)
        }
        let kinds = Set(connected.map { $0.activity.kind })
        guard connected.contains(where: { $0.relation == .other }) else {
            // Boards that agree with the page can still differ from each
            // other (a manual face and a firmware cycle): no activity then,
            // and each board gets its line.
            return make(.neutral, kinds.count == 1 ? connected[0].activity : nil)
        }
        guard kinds.count == 1 else { return make(.mixed) }
        let activity = connected[0].activity
        return make(activity == .otherDeviceTimeline ? .lockedByOtherDevice : .switchNeeded, activity)
    }
}

/// How a page draws the boards it looks at (A9): one board, or the boards
/// of a stitched set side by side as one wide display. Only the text page
/// draws a stitch that way (each board scrolls its part); a mirror group, and
/// every other page, show the same content on every board, so one board
/// stands for all and the per-board lines carry each board's state.
public enum PagePreviewKind: Equatable, Sendable {
    case single, sideBySide

    public static func resolve(page: ContentPage, targetIsStitched: Bool) -> PagePreviewKind {
        page == .text && targetIsStitched ? .sideBySide : .single
    }
}

/// What the line under a preview says about it (C7, A10): whether the
/// picture is what the board shows, from what the app last read of it.
/// "Synced" is never assumed: it needs a send this connection made and a
/// board frame equal to the draft.
public struct PreviewSyncStatus: Equatable, Sendable {
    public enum State: Equatable, Sendable {
        /// The draft has changes the board has not been sent.
        case unsent
        case notConnected
        case synced
        case notSynced
        /// The draft is the picture the app read from the board, not one it
        /// sent: "来自面板".
        case fromBoard
        /// The board stopped showing a face since the draft was sent or read
        /// (another device or feature took it): "面板已改变".
        case boardChanged
    }

    public var state: State
    /// When the app last read the board's frame, for "上次读取".
    public var readAt: Date?

    /// The draft picture. `isFromBoard`: the draft is a picture read from the
    /// board and never sent. `boardShowsFace`: the board is in a face mode now,
    /// so a sent or read picture can still be what it shows; once it is not,
    /// that picture is stale (D-i).
    public static func forDraft(hasUnsentChanges: Bool, isConnected: Bool, wasSent: Bool,
                                isFromBoard: Bool, boardShowsFace: Bool,
                                draft: PackedFrame, boardFrame: PackedFrame?, readAt: Date?) -> PreviewSyncStatus {
        let state: State
        if hasUnsentChanges {
            state = .unsent
        } else if !isConnected {
            state = .notConnected
        } else if (wasSent || isFromBoard), !boardShowsFace {
            state = .boardChanged
        } else if isFromBoard, !wasSent {
            state = .fromBoard
        } else if wasSent, draft.litCount > 0, boardFrame == draft {
            state = .synced
        } else {
            state = .notSynced
        }
        return PreviewSyncStatus(state: state, readAt: readAt)
    }

    /// The board's own picture: current while the board has not reported a
    /// change since the frame was read.
    public static func forBoard(isConnected: Bool, readVersion: Int?, currentVersion: Int?,
                                readAt: Date?) -> PreviewSyncStatus {
        let state: State
        if !isConnected {
            state = .notConnected
        } else if readAt != nil, let readVersion, readVersion == currentVersion {
            // A board that reports no version cannot be shown to be unchanged.
            state = .synced
        } else {
            state = .notSynced
        }
        return PreviewSyncStatus(state: state, readAt: readAt)
    }
}
