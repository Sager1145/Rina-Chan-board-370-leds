import Foundation
import Observation
import RinaCore

/// "Show numbers" on the boards. The rules live in `GroupNumberDirector`
/// (RinaCore); this only tells it what happened (a switch, a reorder, a link,
/// another output taking a board, time passing) and makes each board show
/// what it decided.
///
/// The board enforces the three seconds itself: every number is sent with the
/// time it has left as `ttlMs`, and one that should end early is cancelled
/// with `ttlMs` 0, which makes the board draw what it showed before.
@Observable
@MainActor
final class GroupNumberPresenter {
    private let store: BoardGroupStore
    private let sessions: BoardSessionStore
    @ObservationIgnored private let nowMs: () -> Int64

    /// The group's stitch is on its boards: no numbers over it.
    @ObservationIgnored var isPlaybackLocked: (BoardGroup) -> Bool = { _ in false }
    /// The member is playing in another group's stitch.
    @ObservationIgnored var isHeldByAnotherGroup: (BoardGroup.Member, UUID) -> Bool = { _, _ in false }

    /// The group the control target is, where the app has one. Numbers asked
    /// for the target end when it is no longer the target.
    @ObservationIgnored var targetedGroupID: (() -> UUID?)?

    /// The groups whose switch is on.
    private(set) var groupsOn: Set<UUID> = []

    @ObservationIgnored private var director = GroupNumberDirector()
    /// By board: the number it was last sent and still shows.
    @ObservationIgnored private var sent: [String: GroupNumberDirector.Shown] = [:]
    /// Boards with a send in flight. One at a time per board, so that a
    /// number and its cancel arrive in the order they were decided.
    @ObservationIgnored private var sending: Set<String> = []
    /// By board, for the members of the groups that are on: the output lease
    /// it held when the switch was turned on (or when it joined), and the
    /// activities that were running then. Kept while the board is offline.
    /// A lease of an activity started since means another output took the
    /// board; one of an activity that was running already is the board
    /// rejoining what its group plays.
    @ObservationIgnored private var leases: [String: Lease] = [:]
    private struct Lease {
        var session: UUID?
        let activities: Set<UUID>
    }
    /// Groups whose numbers were asked for as the control target.
    @ObservationIgnored private var targetScoped: Set<UUID> = []
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var watch = 0

    init(store: BoardGroupStore, sessions: BoardSessionStore,
         nowMs: @escaping () -> Int64 = { Int64(DispatchTime.now().uptimeNanoseconds / 1_000_000) }) {
        self.store = store
        self.sessions = sessions
        self.nowMs = nowMs
    }

    // MARK: The switch

    func isOn(_ groupID: UUID) -> Bool { groupsOn.contains(groupID) }

    /// Why the switch cannot be turned on now, if it cannot.
    func refusal(for group: BoardGroup) -> GroupNumberDirector.Refusal? {
        let scene = scene(for: group)
        if scene.isPlaybackLocked { return .playing }
        return scene.reachable.isEmpty ? .noBoards : nil
    }

    /// - Parameter whileTargeted: The numbers end when the group stops being
    ///   the control target.
    @discardableResult
    func show(_ group: BoardGroup, whileTargeted: Bool = false) -> GroupNumberDirector.Refusal? {
        // What happened to the groups that are on is settled first: a board
        // another output just took must not get this request's baseline.
        if !director.groupsOn.isEmpty { refresh() }
        // The saved group, not the caller's copy: its order may be newer.
        let live = store.groups.first { $0.id == group.id } ?? group
        let refusal = director.turnOn(live.id, scene: scene(for: live), nowMs: nowMs())
        if refusal == nil {
            // A new request: what each board holds now is what it is shown over.
            for member in live.members { leases[member.physicalBoardID] = lease(of: member.physicalBoardID) }
            if whileTargeted { targetScoped.insert(live.id) } else { targetScoped.remove(live.id) }
        }
        apply()
        return refusal
    }

    func hide(_ groupID: UUID) {
        guard director.isOn(groupID) else { return }
        director.turnOff(groupID)
        apply()
    }

    func hideAll() {
        guard !director.groupsOn.isEmpty else { return }
        director.turnOffAll()
        apply()
    }

    // MARK: Following changes

    /// Something the numbers depend on changed, or their time is up.
    func refresh() {
        if let target = targetedGroupID?() {
            for group in targetScoped where group != target { director.turnOff(group) }
        } else if targetedGroupID != nil {
            for group in targetScoped { director.turnOff(group) }
        }
        var scenes: [UUID: GroupNumberScene] = [:]
        for group in store.groups where director.isOn(group.id) { scenes[group.id] = scene(for: group) }
        director.refresh(scenes: scenes, nowMs: nowMs())
        // After the refresh, so that a board which comes back under an output
        // started meanwhile is never sent a number first.
        for board in director.shown.keys {
            guard let held = leases[board], let connection = connection(board),
                  let now = connection.output.session, now != held.session else { continue }
            if let activity = connection.arbiter.activity(on: connection)?.id, held.activities.contains(activity) {
                leases[board]?.session = now
            } else {
                director.boardTaken(board)
            }
        }
        apply()
    }

    private func lease(of board: String) -> Lease {
        let connection = connection(board)
        return Lease(session: connection?.output.session,
                     activities: Set((connection?.arbiter ?? sessions.arbiter).activities.map(\.id)))
    }

    private func scene(for group: BoardGroup) -> GroupNumberScene {
        let reachable = group.members.filter { member in
            guard let connection = connection(member.physicalBoardID) else { return false }
            return !isHeldByAnotherGroup(member, group.id) && canShow(connection)
        }
        let connected = group.members.filter { connection($0.physicalBoardID)?.connectionState == .connected }
        return GroupNumberScene(order: group.members.map(\.physicalBoardID),
                                reachable: Set(reachable.map(\.physicalBoardID)),
                                connected: Set(connected.map(\.physicalBoardID)),
                                isPlaybackLocked: isPlaybackLocked(group))
    }

    private func connection(_ board: String) -> BoardConnection? {
        sessions.session(matchingGroupMember: board)?.connection
    }

    private func canShow(_ connection: BoardConnection) -> Bool {
        connection.connectionState == .connected && connection.supports(.identify)
    }

    /// Makes the switches, the boards and the timers match the director.
    private func apply() {
        let shown = director.shown
        var members = Set(shown.keys)
        for group in store.groups where director.isOn(group.id) {
            members.formUnion(group.members.map(\.physicalBoardID))
        }
        leases = leases.filter { members.contains($0.key) }
        // Members too, so that one added while offline has a baseline when it returns.
        for board in members where leases[board] == nil { leases[board] = lease(of: board) }
        targetScoped.formIntersection(director.groupsOn)
        if groupsOn != director.groupsOn { groupsOn = director.groupsOn }
        for board in Set(shown.keys).union(sent.keys) where !sending.contains(board) {
            sending.insert(board)
            // Not under the output lease of whatever code led here: a number
            // is no part of that output, and would be refused with its lease.
            BoardOutputContext.$session.withValue(nil) {
                _ = Task { await self.deliver(to: board) }
            }
        }
        follow()
        scheduleExpiry()
    }

    /// Sends `board` whatever it should show until it shows it. Reads the
    /// decision again after every reply, so presses made meanwhile end in
    /// the last one.
    private func deliver(to board: String) async {
        defer { sending.remove(board) }
        while true {
            let now = nowMs()
            // A number whose time is up is gone from the board by itself.
            if let have = sent[board], have.untilMs <= now { sent[board] = nil }
            let want = director.shown[board].flatMap { $0.untilMs > now ? $0 : nil }
            guard want != sent[board] else { return }
            guard let connection = connection(board), canShow(connection) else {
                // Nothing reaches it; whatever it shows ends with its own timer.
                sent[board] = nil
                if let want { failed(board, in: want.group) }
                continue
            }
            if let want {
                let ttlMs = Int(min(want.untilMs - now, Int64(GroupNumberRules.durationMs)))
                // Counted as shown either way: a request that failed may have
                // arrived, and is then cancelled below.
                sent[board] = want
                do {
                    try await connection.requestReliable(.identify(number: want.number, ttlMs: ttlMs),
                                                         timeout: Self.replyTimeout)
                } catch {
                    failed(board, in: want.group)
                }
            } else {
                sent[board] = nil
                _ = try? await connection.requestReliable(.identify(number: 1, ttlMs: 0), timeout: Self.replyTimeout)
            }
        }
    }

    /// No longer than the numbers themselves.
    private static let replyTimeout = TimeInterval(GroupNumberRules.durationMs) / 1000

    private func failed(_ board: String, in group: UUID) {
        director.sendFailed(board: board, group: group)
        if groupsOn != director.groupsOn { groupsOn = director.groupsOn }
    }

    /// Watches everything the numbers depend on while a switch is on: the
    /// groups, their boards' links, their playback and each showing board's
    /// output lease.
    private func follow() {
        watch += 1
        guard !director.groupsOn.isEmpty else { return }
        let armed = watch
        withObservationTracking {
            for group in store.groups where director.isOn(group.id) { _ = scene(for: group) }
            for board in director.shown.keys { _ = connection(board)?.output.session }
            if !targetScoped.isEmpty { _ = targetedGroupID?() }
        } onChange: { [weak self] in
            BoardOutputContext.$session.withValue(nil) {
                _ = Task { @MainActor in
                    guard let self, self.watch == armed else { return }
                    self.refresh()
                }
            }
        }
    }

    private func scheduleExpiry() {
        expiry?.cancel()
        expiry = nil
        guard let next = director.nextExpiryMs else { return }
        let wait = max(next - nowMs(), 0)
        expiry = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(wait))
            guard !Task.isCancelled else { return }
            self?.refresh()
        }
    }
}
