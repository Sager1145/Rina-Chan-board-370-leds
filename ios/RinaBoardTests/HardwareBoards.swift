#if targetEnvironment(macCatalyst)
import Foundation
import RinaCore
@testable import RinaBoard

/// The two physical boards the hardware tests run on, by board UUID, and the
/// one way a test finds them: connect each RinaLink peripheral the scan finds
/// and read the uuid it reports. Never by name or advertisement.
@MainActor
enum HardwareBoards {
    /// UUIDv5 of the boards' hardware ids 80B54EF74801 and 80B54EF48E09
    /// (`docs/CONNECTION_API.md`), canonical spelling.
    static let uuids = ["5C56F1C7-F2FA-52E4-B174-EEAE7FAF4069", "BD22B5CE-6CCD-5BE6-9A7F-9AFEFD322F78"]

    struct Missing: LocalizedError {
        let uuids: [String]
        var errorDescription: String? { "Boards not found by uuid: \(uuids)" }
    }

    /// Scans with `scanner` and connects each discovered peripheral until it
    /// reports a uuid (at most `maxAttempts` tries, so a busy link or a board
    /// not yet advertising again is retried), until every uuid in `wanted` is
    /// found. Returns uuid → the
    /// CoreBluetooth identifier to dial. Leaves the scan stopped and every
    /// probe link closed.
    static func peripherals(_ wanted: [String], scanner: BLETransport,
                            until deadline: Date) async throws -> [String: UUID] {
        var found: [String: UUID] = [:]
        // A peripheral is settled once it reported a uuid or used up its tries.
        var settled: Set<UUID> = []
        var attempts: [UUID: Int] = [:]
        let maxAttempts = 3
        defer { scanner.stopScan() }
        while found.count < wanted.count {
            try Task.checkCancellation()
            if !scanner.isScanning { scanner.startScan() }
            let fresh = scanner.discoveredPeripherals.map(\.id).filter { !settled.contains($0) }
            if !fresh.isEmpty {
                // One central link at a time: scanning stops while probing.
                scanner.stopScan()
                for id in fresh {
                    attempts[id, default: 0] += 1
                    let probe = BLETransport()
                    probe.peripheralIdentifier = id
                    let connection = BoardConnection()
                    if await connection.connect(using: probe), let uuid = connection.boardIdentity {
                        settled.insert(id)
                        if wanted.contains(uuid) { found[uuid] = id }
                    } else if attempts[id, default: 0] >= maxAttempts {
                        settled.insert(id)
                    }
                    connection.disconnect(userInitiated: true)
                    // The board advertises again once the link is gone.
                    try await Task.sleep(for: .milliseconds(500))
                }
                continue
            }
            guard Date() < deadline else { throw Missing(uuids: wanted.filter { found[$0] == nil }) }
            try await Task.sleep(for: .milliseconds(100))
        }
        return found
    }
}
#endif
