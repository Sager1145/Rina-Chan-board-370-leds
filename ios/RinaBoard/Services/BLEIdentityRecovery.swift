import Foundation
import RinaCore

/// Lets a saved-board connect look for its board under another CoreBluetooth
/// identifier when the saved one no longer reaches it (another Mac, a reset
/// Bluetooth database). The board's UUID, read from the INFO characteristic,
/// is the only thing compared; advertised names never are.
///
/// Set by `ConnectionViewModel.connectSavedBoard` for a Bluetooth record that
/// has a verified UUID, and cleared by every other way of connecting (a scan
/// row, a carrier switch, a Wi-Fi-to-BLE alternate).
public struct BLEIdentityRecovery {
    /// The canonical board UUID the saved record verified.
    public let boardUUID: String
    /// Identifiers saved for other boards: never probed.
    public let excludedPeripheralIDs: @MainActor () -> Set<UUID>
    /// The board answered under `new` instead of `old`, and its link is ready.
    public let onRecovered: @MainActor (_ old: UUID, _ new: UUID) -> Void

    public init(boardUUID: String,
                excludedPeripheralIDs: @escaping @MainActor () -> Set<UUID>,
                onRecovered: @escaping @MainActor (_ old: UUID, _ new: UUID) -> Void) {
        self.boardUUID = boardUUID
        self.excludedPeripheralIDs = excludedPeripheralIDs
        self.onRecovered = onRecovered
    }
}

/// One RinaLink peripheral seen by a scan.
struct BLERecoverySighting: Equatable, Sendable {
    let id: UUID
    let rssi: Int
    let lastSeen: Date
}

/// The CoreBluetooth side of a recovery, so the search itself runs against a
/// stand-in in tests. `BLETransport` is the only real one.
@MainActor
protocol BLEIdentityRecoveryRadio: AnyObject {
    /// Bluetooth is powered on and this app may use it.
    var isReadyForRecovery: Bool { get }
    /// RinaLink peripherals the last scan of this radio saw.
    func recoverySightings() -> [BLERecoverySighting]
    /// Scans for RinaLink peripherals for up to `duration`.
    func gatherRecoverySightings(for duration: Duration) async throws
    /// Connects to `id` and reads its INFO characteristic, nothing else: no
    /// notification subscription and no write. Returns the canonical board
    /// UUID it reports, or nil when it could not be read in time. The link
    /// stays open until `releaseProbe` (or, for the match, the connect adopts it).
    func probeBoardUUID(_ id: UUID) async throws -> String?
    /// Drops the probe link to `id` at once.
    func releaseProbe(_ id: UUID)
    /// Identifiers another transport of this app holds, is connecting to or
    /// targets.
    func peripheralIDsInUseElsewhere() -> Set<UUID>
}

/// What this app run remembers across recoveries: when each board was last
/// looked for, and which peripherals turned out to be another board.
@MainActor
final class BLEIdentityRecoveryLedger {
    static let shared = BLEIdentityRecoveryLedger()

    private var lastAttempt: [String: Date] = [:]
    private(set) var mismatched: Set<UUID> = []
    let now: () -> Date

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    func mayAttempt(_ boardUUID: String) -> Bool {
        BLEIdentityRecoveryPolicy.mayAttempt(lastAttempt: lastAttempt[boardUUID], now: now())
    }

    func noteAttempt(_ boardUUID: String) { lastAttempt[boardUUID] = now() }
    func noteMismatch(_ id: UUID) { mismatched.insert(id) }
}

enum BLEIdentityRecoveryPolicy {
    /// At most this many boards are probed per recovery.
    static let maxCandidates = 4
    /// A sighting older than this is not a board that is advertising now.
    static let sightingFreshness: TimeInterval = 3
    /// One recovery per board UUID per this many seconds, so automatic
    /// retries do not keep connecting to nearby boards.
    static let cooldown: TimeInterval = 60
    /// Scan length when no fresh sighting is at hand.
    static let gatherDuration: Duration = .seconds(3)

    static func mayAttempt(lastAttempt: Date?, now: Date) -> Bool {
        guard let lastAttempt else { return true }
        return now.timeIntervalSince(lastAttempt) >= cooldown
    }

    /// Fresh sightings other than the stale identifier and the excluded ones,
    /// strongest signal first, at most `maxCandidates`.
    static func candidates(from sightings: [BLERecoverySighting], staleID: UUID,
                           excluded: Set<UUID>, now: Date) -> [UUID] {
        sightings
            .filter { $0.id != staleID && !excluded.contains($0.id)
                && now.timeIntervalSince($0.lastSeen) <= sightingFreshness }
            .sorted { $0.rssi == $1.rssi ? $0.id.uuidString < $1.id.uuidString : $0.rssi > $1.rssi }
            .prefix(maxCandidates)
            .map(\.id)
    }
}

@MainActor
struct BLEIdentityRecoverer {
    let radio: any BLEIdentityRecoveryRadio
    let ledger: BLEIdentityRecoveryLedger

    /// Probes nearby boards one at a time for `recovery.boardUUID`.
    /// - Returns: the matching identifier with its probe link still open, or
    ///   nil when no recovery may run now (Bluetooth not ready, cooldown).
    /// - Throws: `notFoundMessage` when every candidate was another board or
    ///   unreadable; `RinaTransportError.cancelled` once `isCurrent` is false.
    func recover(staleID: UUID, recovery: BLEIdentityRecovery,
                 isCurrent: () -> Bool) async throws -> UUID? {
        guard isCurrent() else { throw RinaTransportError.cancelled }
        guard let uuid = BoardUUID.canonical(recovery.boardUUID), radio.isReadyForRecovery,
              ledger.mayAttempt(uuid) else { return nil }
        ledger.noteAttempt(uuid)
        let excluded = recovery.excludedPeripheralIDs()
            .union(radio.peripheralIDsInUseElsewhere())
        var candidates = candidateIDs(staleID: staleID, excluded: excluded)
        if candidates.isEmpty {
            try await radio.gatherRecoverySightings(for: BLEIdentityRecoveryPolicy.gatherDuration)
            guard isCurrent() else { throw RinaTransportError.cancelled }
            candidates = candidateIDs(staleID: staleID, excluded: excluded)
        }
        for id in candidates {
            guard isCurrent() else { throw RinaTransportError.cancelled }
            guard radio.isReadyForRecovery else { break }
            let reported: String?
            do {
                reported = try await radio.probeBoardUUID(id)
            } catch {
                radio.releaseProbe(id)
                throw error
            }
            if reported == uuid {
                guard isCurrent() else {
                    radio.releaseProbe(id)
                    throw RinaTransportError.cancelled
                }
                return id
            }
            radio.releaseProbe(id)
            // An unreadable board may still be this one; only a board that
            // reported another UUID is skipped for the rest of the run.
            if reported != nil { ledger.noteMismatch(id) }
        }
        throw RinaTransportError.underlying(Self.notFoundMessage)
    }

    private func candidateIDs(staleID: UUID, excluded: Set<UUID>) -> [UUID] {
        BLEIdentityRecoveryPolicy.candidates(
            from: radio.recoverySightings(), staleID: staleID,
            excluded: excluded.union(ledger.mismatched), now: ledger.now())
    }

    static var notFoundMessage: String {
        NSLocalizedString("未找到已保存的璃奈板，请确认板子已开机并在附近", comment: "Bluetooth connection status or error")
    }
}
