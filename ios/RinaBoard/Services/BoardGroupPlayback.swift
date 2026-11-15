import Foundation
import RinaCore

/// Every group's own playback, side by side. A `BoardGroupCoordinator` drives
/// exactly one group (its timeline, anchor, participants and re-anchor loop),
/// so two stitched sets play at the same time without sharing any of it: the
/// pool creates one engine per group, only when an action needs it.
///
/// Reads never create an engine (a view body must not mutate observed state):
/// a group without an engine answers like an idle one.
@Observable
@MainActor
public final class BoardGroupPlayback {
    private let store: BoardGroupStore
    private let sessions: BoardSessionStore
    private let nowUs: @Sendable () -> Int64
    private let loadFont: () async throws -> ArkPixelFont

    /// The engines created so far, by group id.
    public private(set) var engines: [UUID: BoardGroupCoordinator] = [:]
    /// Answers every read for a group that has no engine, and owns the identify overlay.
    private let idle: BoardGroupCoordinator

    /// Called with the group and its rate once a scroll is taken over by itself.
    @ObservationIgnored var onScrollAdopted: ((UUID, Int) -> Void)?

    /// Whether re-anchoring should keep running (the app is in the foreground).
    public var isAppActive = true {
        didSet {
            idle.isAppActive = isAppActive
            for engine in engines.values { engine.isAppActive = isAppActive }
        }
    }

    public init(
        store: BoardGroupStore,
        sessions: BoardSessionStore,
        nowUs: @escaping @Sendable () -> Int64 = { BoardGroupCoordinator.continuousNowUs() },
        loadFont: @escaping () async throws -> ArkPixelFont = BoardGroupCoordinator.loadDefaultFont
    ) {
        self.store = store
        self.sessions = sessions
        self.nowUs = nowUs
        self.loadFont = loadFont
        idle = BoardGroupCoordinator(store: store, sessions: sessions, nowUs: nowUs, loadFont: loadFont)
        idle.peers = { [weak self] in self?.allEngines ?? [] }
    }

    private var allEngines: [BoardGroupCoordinator] { Array(engines.values) + [idle] }

    // MARK: Engines

    /// The engine playing `groupID`, or the idle one: for reads.
    public func engine(for groupID: UUID) -> BoardGroupCoordinator { engines[groupID] ?? idle }

    /// The engine playing `groupID`, created when missing: for actions only.
    func engineForAction(_ groupID: UUID) -> BoardGroupCoordinator {
        if let existing = engines[groupID] { return existing }
        let engine = BoardGroupCoordinator(store: store, sessions: sessions, nowUs: nowUs, loadFont: loadFont)
        engine.ownGroupID = groupID
        engine.isAppActive = isAppActive
        engine.peers = { [weak self] in self?.allEngines ?? [] }
        engine.onScrollAdopted = { [weak self] fps in self?.onScrollAdopted?(groupID, fps) }
        engines[groupID] = engine
        return engine
    }

    /// Groups being prepared (`play()` in flight), in the order the groups are saved.
    public var startingGroupIDs: [UUID] {
        ordered(engines.compactMap { $0.value.isStarting ? ($0.value.startingGroupID ?? $0.key) : nil })
    }

    /// Groups playing or held paused, in the order the groups are saved.
    public var activeGroupIDs: [UUID] {
        ordered(engines.compactMap { ($0.value.isPlaying || $0.value.isPaused) ? ($0.value.activeGroupID ?? $0.key) : nil })
    }

    private func ordered(_ ids: [UUID]) -> [UUID] {
        let order = store.groups.map(\.id)
        return ids.sorted { (order.firstIndex(of: $0) ?? .max) < (order.firstIndex(of: $1) ?? .max) }
    }

    /// The group being prepared, played or held paused on `connection`: the one
    /// whose playback holds the board's lease.
    public func engagedGroupID(holding connection: BoardConnection) -> UUID? {
        (startingGroupIDs + activeGroupIDs).first { engine(for: $0).holdsLease(on: connection) }
    }

    /// The group is playing or held paused.
    public func isActive(_ groupID: UUID) -> Bool {
        let engine = engine(for: groupID)
        return engine.activeGroupID == groupID && (engine.isPlaying || engine.isPaused)
    }

    public func isStarting(_ groupID: UUID) -> Bool {
        let engine = engine(for: groupID)
        return engine.isStarting && engine.startingGroupID == groupID
    }

    /// Playing, held paused or being prepared: Stop has something to end.
    public func isEngaged(_ groupID: UUID) -> Bool { isActive(groupID) || isStarting(groupID) }

    // MARK: Members

    public func session(for member: BoardGroup.Member) -> BoardSession? { idle.session(for: member) }

    public func status(for member: BoardGroup.Member) -> BoardGroupCoordinator.MemberStatus {
        let key = member.physicalBoardID
        if let connection = session(for: member)?.connection, connection.connectionState == .connected {
            // The engine that holds the board's lease speaks for it.
            for engine in engines.values where engine.holdsLease(on: connection) {
                if let status = engine.memberStatus[key] { return status }
            }
            for engine in engines.values {
                if let status = engine.memberStatus[key] { return status }
            }
        }
        return idle.status(for: member)
    }

    // MARK: Identify overlay

    public func identifyAll(_ group: BoardGroup, ttlMs: Int = 5000) async { await idle.identifyAll(group, ttlMs: ttlMs) }
    public func startIdentifyLoop(for group: BoardGroup) { idle.startIdentifyLoop(for: group) }
    public func stopIdentifyLoop(for group: BoardGroup) { idle.stopIdentifyLoop(for: group) }
    public func stopIdentifyLoop() { idle.stopIdentifyLoop() }

    // MARK: Group actions

    public func play(group: BoardGroup, text: String, fps: Int, loop: Bool) async throws {
        try await engineForAction(group.id).play(group: group, text: text, fps: fps, loop: loop)
    }

    public func stop(group: BoardGroup) async { await engineForAction(group.id).stop(group: group) }
    public func pause(group: BoardGroup) async { await engineForAction(group.id).pause(group: group) }
    public func resume(group: BoardGroup) async { await engineForAction(group.id).resume(group: group) }
    public func step(group: BoardGroup, direction: Int) async {
        await engineForAction(group.id).step(group: group, direction: direction)
    }

    public func updatePlayback(group: BoardGroup, fps: Int?, loop: Bool?) async {
        await engineForAction(group.id).updatePlayback(group: group, fps: fps, loop: loop)
    }

    @discardableResult
    func adoptRunningScrollIfNeeded(group: BoardGroup, loop: Bool,
                                    by initiator: OutputArbitration.Initiator = .user) async -> Bool {
        await engineForAction(group.id).adoptRunningScrollIfNeeded(group: group, loop: loop, by: initiator)
    }

    public func maxFps(for group: BoardGroup) -> Int { engine(for: group.id).maxFps(for: group) }
    public func hasOrphanedScroll(group: BoardGroup) -> Bool { engine(for: group.id).hasOrphanedScroll(group: group) }
    public func uploadProgress(for group: BoardGroup) -> Double? { engine(for: group.id).uploadProgress(for: group) }

    /// Whether the layout of `group` is locked: its text scrolls, is being
    /// prepared, or a scroll nobody here drives still runs on its boards.
    public func isLayoutLocked(group: BoardGroup) -> Bool { engine(for: group.id).isLayoutLocked(group: group) }

    public func swapMembers(group: BoardGroup, _ boardA: String, _ boardB: String) throws {
        try engine(for: group.id).swapMembers(group: group, boardA, boardB)
    }

    public func moveMember(group: BoardGroup, from sourceID: String, to targetID: String) throws {
        try engine(for: group.id).moveMember(group: group, from: sourceID, to: targetID)
    }

    // MARK: Reports and joins

    /// A board reported its state: each group it belongs to may take its own
    /// orphaned scroll back.
    func boardReported(_ connection: BoardConnection) {
        guard let boardID = connection.boardIdentity else { return }
        for group in store.groups where group.members.contains(where: { $0.physicalBoardID == boardID }) {
            engineForAction(group.id).boardReported(connection)
        }
    }

    /// The stitch playing or paused now that `boardID` is a member of.
    public func engagedGroup(containing boardID: String) -> BoardGroup? {
        let candidates = engines.values.compactMap { $0.engagedGroup(containing: boardID) }
        if candidates.count > 1,
           let connection = sessions.session(matchingGroupMember: boardID)?.connection,
           let holder = candidates.first(where: { engines[$0.id]?.holdsLease(on: connection) == true }) {
            return holder
        }
        return candidates.first
    }

    public func joinOffer(boardID: String) -> BoardGroupCoordinator.JoinOffer? {
        engines.values.lazy.compactMap { $0.joinOffer(boardID: boardID) }.first
    }

    public func joinTakesOverAnotherDevice(boardID: String) -> Bool {
        guard let engine = engines.values.first(where: { $0.joinOffer(boardID: boardID) != nil }) else { return false }
        return engine.joinTakesOverAnotherDevice(boardID: boardID)
    }

    public func join(boardID: String) async {
        guard let engine = engines.values.first(where: { $0.joinOffer(boardID: boardID) != nil }) else { return }
        await engine.join(boardID: boardID)
    }
}
