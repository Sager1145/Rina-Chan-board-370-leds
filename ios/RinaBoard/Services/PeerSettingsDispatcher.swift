import Foundation
import RinaCore

/// Gives brightness, colour and auto interval to every selected board, each
/// over its own link and none through another board: a board that is slow,
/// fails or is away neither delays the others nor decides what they get.
///
/// It keeps what was asked of each unit (the intent, persisted) apart from
/// what each board reports, so a control can show "多个值" and a board row
/// can show where a board differs. Changing the selection writes nothing.
@Observable
@MainActor
final class PeerSettingsDispatcher {
    static let intentKey = "sync.intent.v1"
    /// What was changed while a board was away and is still to be written,
    /// per board, so a relaunch does not forget it.
    static let pendingKey = "sync.pending.v1"

    private struct StoredPending: Codable, Equatable {
        let unitKey: String
        let fields: [PeerSettings.Field]
    }

    /// One selected board.
    struct Member: Equatable, Sendable {
        let boardID: String
        /// What its intent is stored under: the board itself, or the stitch
        /// it is part of, whose boards share one.
        let unitKey: String

        /// A board of its own takes a value changed on the board as its new
        /// one. A stitch keeps its intent and shows the difference instead.
        var ownsIntent: Bool { unitKey == boardID }
    }

    /// The one selected board when it has not said who it is. Its intent is
    /// not kept across launches: there is nothing to find it by.
    private static let unidentifiedBoardID = ""

    /// What was asked, by unit key.
    private(set) var intents: [String: PeerSettings.Values]
    /// The last write a board refused, by `physicalBoardID`.
    private(set) var failures: [String: [PeerSettings.Field: String]] = [:]
    /// Called with the message of a write a board refused for good.
    @ObservationIgnored var onFailure: ((String) -> Void)?

    /// One board's link as the writes see it.
    private final class Link {
        /// The connection the rest of this belongs to.
        var generation: UUID?
        var lastReported = PeerSettings.Values()
        /// A value the board accepted, and what its status said then. It
        /// stands for the board's value until the status moves on, so a
        /// board that has not reported again does not look out of step.
        var accepted: [PeerSettings.Field: (value: PeerSettings.Value, over: PeerSettings.Value?)] = [:]
        /// The newest value still to write, per setting.
        var wanted: [PeerSettings.Field: PeerSettings.Value] = [:]
        var inFlight: PeerSettings.Field?
        /// Settings changed while the board was away.
        var pending: Set<PeerSettings.Field> = []
        /// The unit `pending` was asked of.
        var unitKey: String
        var worker: Task<Void, Never>?

        init(unitKey: String) { self.unitKey = unitKey }

        func isWriting(_ field: PeerSettings.Field) -> Bool {
            wanted[field] != nil || inFlight == field || pending.contains(field)
        }
    }

    @ObservationIgnored private var links: [String: Link] = [:]
    /// The pending settings as the last launch left them, by `physicalBoardID`.
    @ObservationIgnored private var storedPending: [String: StoredPending]
    /// Stands in for `links`, which views cannot observe.
    private var linkRevision = 0

    @ObservationIgnored private let groups: BoardGroupStore
    @ObservationIgnored private let selection: BoardSelectionStore
    @ObservationIgnored private let defaults: UserDefaults

    init(groups: BoardGroupStore, selection: BoardSelectionStore,
         defaults: UserDefaults = .standard) {
        self.groups = groups
        self.selection = selection
        self.defaults = defaults
        intents = defaults.data(forKey: Self.intentKey)
            .flatMap { try? JSONDecoder().decode([String: PeerSettings.Values].self, from: $0) } ?? [:]
        storedPending = defaults.data(forKey: Self.pendingKey)
            .flatMap { try? JSONDecoder().decode([String: StoredPending].self, from: $0) } ?? [:]
        track()
    }

    // MARK: Scope

    /// The selected boards, in selection order.
    var members: [Member] {
        if selection.resolvedTarget == .single {
            // The one board in scope is the current one, also before it has
            // said who it is.
            if case .board(let id)? = selection.selection.units.first {
                return [Member(boardID: id, unitKey: id)]
            }
            return [Member(boardID: Self.unidentifiedBoardID, unitKey: Self.unidentifiedBoardID)]
        }
        return selection.selection.units.flatMap { unit -> [Member] in
            switch unit {
            case .board(let id):
                return [Member(boardID: id, unitKey: id)]
            case .stitch(let groupID):
                let group = groups.groups.first { $0.id == groupID }
                return group?.members.map {
                    Member(boardID: $0.physicalBoardID, unitKey: groupID.uuidString)
                } ?? []
            }
        }
    }

    private func connection(for member: Member) -> BoardConnection? {
        selection.connection(forBoard: member.boardID)
    }

    private func isOnline(_ member: Member) -> Bool {
        connection(for: member)?.connectionState == .connected
    }

    /// The controls work while at least one selected board is connected.
    var isAvailable: Bool { members.contains(where: isOnline) }

    // MARK: Reading

    /// What a connected board has: its report, or a value it has accepted
    /// since.
    private func reported(_ member: Member) -> PeerSettings.Values {
        _ = linkRevision
        guard let connection = connection(for: member), connection.connectionState == .connected else {
            return PeerSettings.Values()
        }
        var values = PeerSettings.Values(reported: connection.status?.renderer)
        if let link = links[member.boardID], link.generation == connection.connectionGeneration {
            for (field, accepted) in link.accepted where values[field] == accepted.over {
                values[field] = accepted.value
            }
        }
        return values
    }

    private func effective(_ member: Member) -> PeerSettings.Values {
        PeerSettings.effective(desired: intents[member.unitKey] ?? .init(), reported: reported(member))
    }

    func summary(of field: PeerSettings.Field) -> PeerSettings.Summary {
        PeerSettings.summary(of: field, boards: members.map(effective))
    }

    /// The value of each setting the selected boards agree on.
    var sharedValues: PeerSettings.Values {
        var values = PeerSettings.Values()
        for field in PeerSettings.Field.allCases {
            values[field] = summary(of: field).uniformValue
        }
        return values
    }

    /// Where a connected board does not have what was asked of it. A
    /// setting still being written is not a difference yet.
    func differences(for boardID: String) -> [PeerSettings.Difference] {
        guard let member = members.first(where: { $0.boardID == boardID }), isOnline(member) else { return [] }
        let link = links[boardID]
        return PeerSettings.differences(desired: intents[member.unitKey] ?? .init(), reported: reported(member))
            .filter { link?.isWriting($0.field) != true }
    }

    // MARK: Writing

    /// Makes `value` the intent of every selected unit and writes it to
    /// each selected board: now if it is connected, when it comes back
    /// otherwise.
    func set(_ value: PeerSettings.Value, onlyUnit unitKey: String? = nil) {
        write([(unitKey, value)])
    }

    /// Every assignment in one pass: one reconcile and one save however many
    /// units a drag of the master slider moves.
    private func write(_ assignments: [(unitKey: String?, value: PeerSettings.Value)]) {
        reconcile()
        let members = self.members
        guard members.contains(where: isOnline) else { return }
        for (unitKey, value) in assignments {
            for member in members where unitKey == nil || member.unitKey == unitKey {
                intents[member.unitKey, default: .init()][value.field] = value
                failures[member.boardID]?[value.field] = nil
                let link = link(for: member)
                if isOnline(member) {
                    link.wanted[value.field] = value
                    startWorker(for: member)
                } else {
                    link.pending.insert(value.field)
                }
            }
        }
        linkRevision += 1
        persist()
        persistPending()
    }

    // MARK: Brightness of several units (F1)

    /// One unit of the scope as the brightness control sees it: a board of
    /// its own, or a stitch, whose boards share one value.
    struct BrightnessUnit: Equatable {
        let key: String
        let name: String
        /// What the unit has or was asked to have; nil when nothing is known.
        let value: Int?
        /// What its board accepts.
        let range: ClosedRange<Int>
    }

    /// The units of the scope, in selection order.
    var brightnessUnits: [BrightnessUnit] {
        var keys: [String] = []
        for member in members where !keys.contains(member.unitKey) { keys.append(member.unitKey) }
        return keys.map { key in
            let unit = members.filter { $0.unitKey == key }
            let value = unit.compactMap { effective($0).brightness }.first
            let renderer = unit.compactMap { connection(for: $0)?.status?.renderer }.first
            let low = renderer?.brightnessMin ?? RinaLinkConstants.brightnessMin
            let high = renderer?.brightnessMax ?? RinaLinkConstants.brightnessMax
            let name = groups.groups.first { $0.id.uuidString == key }?.name
                ?? unit.first.flatMap { connection(for: $0)?.deviceName }
                ?? unit.first.flatMap { selection.savedName(forBoard: $0.boardID) } ?? key
            return BrightnessUnit(key: key, name: name, value: value, range: low...max(low, high))
        }
    }

    /// Where the master slider stands: the mean of the units' values.
    var brightnessMean: Int? {
        RelativeBrightness.mean(brightnessUnits.compactMap(\.value))
    }

    /// The units as a drag of the master slider began, and where it began.
    private struct BrightnessGesture {
        let masterStart: Int
        let starts: [(key: String, start: RelativeBrightness.Start)]
        var usedAt: Date
    }

    @ObservationIgnored private var brightnessGesture: BrightnessGesture?

    private func snapshotBrightness() -> BrightnessGesture? {
        let units = brightnessUnits
        guard let mean = RelativeBrightness.mean(units.compactMap(\.value)) else { return nil }
        // A unit with no known value starts where the master does.
        return BrightnessGesture(
            masterStart: mean,
            starts: units.map { ($0.key, RelativeBrightness.Start(value: $0.value ?? mean, range: $0.range)) },
            usedAt: Date())
    }

    /// How long a gesture outlives its last use: as long as the slider keeps
    /// the dragged value in `BoardControlCenterModel.brightnessDraft`.
    private static let brightnessGestureLifetime: TimeInterval = 2

    /// The gesture a move now belongs to, unless it lapsed.
    private func liveBrightnessGesture() -> BrightnessGesture? {
        guard let gesture = brightnessGesture,
              Date().timeIntervalSince(gesture.usedAt) <= Self.brightnessGestureLifetime else {
            brightnessGesture = nil
            return nil
        }
        return gesture
    }

    /// A drag of the master slider begins: the values to move from are fixed
    /// while the drag goes on, so dragging back restores the differences. A
    /// release does not end it: the last value still waits in the throttled
    /// sender and must be applied to the same starting values, and a drag
    /// that follows at once starts from the thumb where it stands. The
    /// gesture lapses after the draft goes back to the mean.
    func beginBrightnessGesture() {
        if var gesture = liveBrightnessGesture() {
            gesture.usedAt = Date()
            brightnessGesture = gesture
        } else {
            brightnessGesture = snapshotBrightness()
        }
    }

    /// The master slider is at `masterValue`. With several units every one
    /// moves by the same step from where it was when the drag began; with
    /// one it takes the value. A change that arrives with no drag (the
    /// watch's crown) starts one, which lapses a moment after the last.
    func setBrightness(masterValue: Int) {
        guard brightnessUnits.count > 1 else { return set(.brightness(masterValue)) }
        if liveBrightnessGesture() == nil { brightnessGesture = snapshotBrightness() }
        guard var gesture = brightnessGesture else { return }
        gesture.usedAt = Date()
        brightnessGesture = gesture
        let delta = masterValue - gesture.masterStart
        write(gesture.starts.map { key, start in
            (key, PeerSettings.Value.brightness(RelativeBrightness.moved([start], by: delta)[0]))
        })
    }

    /// One unit's own slider: only that unit changes.
    func setBrightness(_ value: Int, forUnit key: String) {
        set(.brightness(value), onlyUnit: key)
    }

    /// 全部同步: every unit takes `value`, the one explicit way to make
    /// them equal.
    func syncAllBrightness(to value: Int) {
        set(.brightness(value))
    }

    /// Writes again what `boardID` differs on.
    func align(boardID: String) {
        reconcile()
        guard let member = members.first(where: { $0.boardID == boardID }) else { return }
        let link = link(for: member)
        for difference in differences(for: boardID) {
            failures[boardID]?[difference.field] = nil
            link.wanted[difference.field] = difference.desired
        }
        linkRevision += 1
        startWorker(for: member)
    }

    private func link(for member: Member) -> Link {
        if let link = links[member.boardID] { return link }
        let link = Link(unitKey: member.unitKey)
        // What was left to write before the app was closed, if it was asked
        // of the unit the board belongs to now.
        if let stored = storedPending[member.boardID], stored.unitKey == member.unitKey {
            link.pending = Set(stored.fields)
        }
        links[member.boardID] = link
        return link
    }

    private func startWorker(for member: Member) {
        guard let link = links[member.boardID], link.worker == nil, !link.wanted.isEmpty else { return }
        link.worker = Task { [weak self] in
            await self?.drain(link, boardID: member.boardID)
            link.worker = nil
            // Picks up what was parked if the board is already back.
            self?.reconcile()
        }
    }

    /// Writes one board's wanted values, newest value per setting.
    private func drain(_ link: Link, boardID: String) async {
        while let field = PeerSettings.Field.allCases.first(where: { link.wanted[$0] != nil }),
              let value = link.wanted[field] {
            guard links[boardID] === link,
                  let member = members.first(where: { $0.boardID == boardID }),
                  let connection = connection(for: member),
                  connection.connectionState == .connected else {
                park(link)
                return
            }
            let generation = connection.connectionGeneration
            link.wanted[field] = nil
            link.inFlight = field
            let over = PeerSettings.Values(reported: connection.status?.renderer)[field]
            let error = await write(value, to: connection, link: link)
            link.inFlight = nil
            // The board left the scope meanwhile: its outcome is no one's.
            guard links[boardID] === link else { return }
            if let error {
                if connection.connectionState != .connected || connection.connectionGeneration != generation {
                    link.pending.insert(field)
                    park(link)
                    linkRevision += 1
                    persistPending()
                    return
                }
                if link.wanted[field] == nil {
                    let message = RinaErrorText.message(for: error)
                    failures[boardID, default: [:]][field] = message
                    onFailure?(message)
                }
            } else {
                link.accepted[field] = (value, over)
                failures[boardID]?[field] = nil
            }
            linkRevision += 1
        }
    }

    /// One write, tried again a few times while the link stays up and no
    /// newer value has replaced it. Returns the last error, nil on success.
    /// A board that left the scope has its worker cancelled, and a
    /// cancelled task's command is never sent.
    private func write(_ value: PeerSettings.Value, to connection: BoardConnection, link: Link) async -> Error? {
        let generation = connection.connectionGeneration
        var lastError: Error?
        for attempt in 1...3 {
            if attempt > 1 {
                try? await Task.sleep(for: .milliseconds(100 * (attempt - 1)))
            }
            guard lastError == nil || (link.wanted[value.field] == nil
                && connection.connectionState == .connected && connection.connectionGeneration == generation)
            else { break }
            do {
                // A setting needs no output grant, whatever task asked for it.
                _ = try await BoardOutputContext.$session.withValue(nil) {
                    try await connection.command(value.command)
                }
                return nil
            } catch {
                lastError = error
            }
        }
        return lastError
    }

    /// The link went away under a write: what was still to write waits for
    /// the board to come back.
    private func park(_ link: Link) {
        link.pending.formUnion(link.wanted.keys)
        link.wanted = [:]
        persistPending()
    }

    // MARK: Following the boards

    /// Follows the selection and each selected board's link and report.
    private func track() {
        withObservationTracking {
            reconcile()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.track() }
        }
    }

    private func reconcile() {
        let members = self.members
        let inScope = Set(members.map(\.boardID))
        // A board that left the scope is written no more, not even what was
        // waiting for it to come back.
        for (boardID, link) in links where !inScope.contains(boardID) {
            link.worker?.cancel()
            links[boardID] = nil
            storedPending[boardID] = nil
        }
        var intentsChanged = false
        var linksChanged = false
        for member in members {
            if let link = links[member.boardID], link.unitKey != member.unitKey {
                // What waited for the board was asked of another unit; this
                // one's intent is not written just because it is selected.
                if !link.pending.isEmpty { linksChanged = true }
                link.pending = []
                link.unitKey = member.unitKey
            }
            guard let connection = connection(for: member) else { continue }
            let generation = connection.connectionGeneration
            let report = PeerSettings.Values(reported: connection.status?.renderer)
            guard connection.connectionState == .connected else { continue }
            let link = link(for: member)
            if link.generation != generation {
                link.generation = generation
                link.lastReported = .init()
                link.accepted = [:]
            }
            if !link.pending.isEmpty {
                // It is back: write what was changed while it was away.
                let desired = intents[member.unitKey] ?? .init()
                for field in link.pending {
                    link.wanted[field] = desired[field]
                }
                link.pending = []
                linksChanged = true
            }
            for field in PeerSettings.Field.allCases where report[field] != link.lastReported[field] {
                if member.ownsIntent, PeerSettings.reportReplacesRequest(
                    desired: intents[member.unitKey]?[field], reported: report[field],
                    previous: link.lastReported[field], isWriting: link.isWriting(field)
                ) {
                    intents[member.unitKey]?[field] = nil
                    failures[member.boardID]?[field] = nil
                    intentsChanged = true
                }
                link.lastReported[field] = report[field]
                // The status has moved on from what the write was over.
                if link.accepted.removeValue(forKey: field) != nil { linksChanged = true }
            }
            startWorker(for: member)
        }
        if linksChanged { linkRevision += 1 }
        if intentsChanged { persist() }
        persistPending()
    }

    /// Keeps what each live link still has to write. A board without a link
    /// yet keeps the record of the last launch until its link is made.
    private func persistPending() {
        for (boardID, link) in links {
            storedPending[boardID] = link.pending.isEmpty ? nil
                : StoredPending(unitKey: link.unitKey, fields: link.pending.sorted { $0.rawValue < $1.rawValue })
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let stored = storedPending.filter { $0.key != Self.unidentifiedBoardID }
        if stored.isEmpty {
            if defaults.data(forKey: Self.pendingKey) != nil { defaults.removeObject(forKey: Self.pendingKey) }
        } else if let data = try? encoder.encode(stored), defaults.data(forKey: Self.pendingKey) != data {
            defaults.set(data, forKey: Self.pendingKey)
        }
    }

    private(set) var persistCount = 0

    private func persist() {
        persistCount += 1
        let kept = intents.filter { $0.key != Self.unidentifiedBoardID && !$0.value.isEmpty }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(kept), defaults.data(forKey: Self.intentKey) != data else { return }
        defaults.set(data, forKey: Self.intentKey)
    }
}
