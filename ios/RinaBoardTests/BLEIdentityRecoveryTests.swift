import CoreBluetooth
import XCTest
import RinaCore
@testable import RinaBoard

/// R15 B1/B2: Bluetooth readiness before a scan or connect, and finding a
/// saved board by its UUID when its saved identifier no longer reaches it.
/// CoreBluetooth itself is replaced by `RecoveryRadio`; the probe link and the
/// adopted connection are checked on real boards.
@MainActor
final class BLEIdentityRecoveryTests: XCTestCase {
    private let wanted = FakeBoardIdentity.uuid("8E09")
    private let other = FakeBoardIdentity.uuid("4801")

    // MARK: B1 readiness

    func testReadinessFailsAtOnceOnlyForTerminalStates() {
        XCTAssertEqual(BLETransport.readiness(state: .poweredOn, authorization: .allowedAlways, waited: 0), .ready)
        for state: CBManagerState in [.poweredOff, .unauthorized, .unsupported] {
            XCTAssertEqual(BLETransport.readiness(state: state, authorization: .allowedAlways, waited: 0),
                           .unavailable(BLETransport.bluetoothUnavailableMessage(state)), "\(state.rawValue)")
        }
        // Denied while the manager still reports `.unknown`: not allowed, not "unavailable".
        XCTAssertEqual(BLETransport.readiness(state: .unknown, authorization: .denied, waited: 0),
                       .unavailable(BLETransport.bluetoothUnavailableMessage(.unauthorized)))
        XCTAssertNotEqual(BLETransport.bluetoothUnavailableMessage(.poweredOff),
                          BLETransport.bluetoothUnavailableMessage(.unauthorized))
        XCTAssertNotEqual(BLETransport.bluetoothUnavailableMessage(.unauthorized),
                          BLETransport.bluetoothUnavailableMessage(.unsupported))
    }

    func testReadinessWaitsWhileStartingOrResettingThenGivesUpWithBluetoothsOwnReason() {
        let limit = BLETransport.startupWaitSeconds
        XCTAssertEqual(BLETransport.readiness(state: .unknown, authorization: .allowedAlways, waited: 0), .wait(limit))
        XCTAssertEqual(BLETransport.readiness(state: .resetting, authorization: .allowedAlways, waited: 2), .wait(limit - 2))
        XCTAssertEqual(BLETransport.readiness(state: .resetting, authorization: .allowedAlways, waited: limit),
                       .unavailable(BLETransport.bluetoothUnavailableMessage(.resetting)))
        // The spent wait never reads as a board that did not answer.
        XCTAssertNotEqual(BLETransport.readiness(state: .unknown, authorization: .allowedAlways, waited: limit),
                          .unavailable(RinaTransportError.timeout.localizedDescription))
    }

    func testReadinessWaitsForThePermissionPromptLongerThanForStartup() {
        let limit = BLETransport.permissionWaitSeconds
        XCTAssertGreaterThan(limit, BLETransport.startupWaitSeconds)
        // R15: the prompt was answered 12 s after the scan was pressed.
        XCTAssertEqual(BLETransport.readiness(state: .unknown, authorization: .notDetermined, waited: 12), .wait(limit - 12))
        guard case .unavailable(let message) = BLETransport.readiness(
            state: .unknown, authorization: .notDetermined, waited: limit) else {
            return XCTFail("a prompt left open past the limit should end the wait")
        }
        XCTAssertNotEqual(message, BLETransport.bluetoothUnavailableMessage(.unknown))
    }

    // MARK: B1 scan outcome on the page

    func testScanWaitingForBluetoothShowsNoErrorUntilATerminalState() {
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let scanner = WaitingScanner()
        model.toggleBLEScan(ble: scanner)
        XCTAssertTrue(scanner.isScanning)
        XCTAssertNil(model.lastErrorMessage)

        scanner.fail("not allowed")
        model.scanStateChanged(scanner: scanner)
        XCTAssertEqual(model.lastErrorMessage, "not allowed")
    }

    func testStoppingAWaitingScanOrItsTimeoutShowsNothing() {
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let scanner = WaitingScanner()
        model.toggleBLEScan(ble: scanner)
        model.toggleBLEScan(ble: scanner) // Stop while waiting
        scanner.fail("late")
        model.scanStateChanged(scanner: scanner)
        XCTAssertNil(model.lastErrorMessage)

        model.toggleBLEScan(ble: scanner)
        scanner.stopScan() // a row tap or the 30 s timeout: no error
        model.scanStateChanged(scanner: scanner)
        scanner.fail("after the scan ended")
        model.scanStateChanged(scanner: scanner)
        XCTAssertNil(model.lastErrorMessage)
    }

    // MARK: B2 policy

    func testCandidatesAreFreshUnexcludedSightingsStrongestFirstAtMostFour() {
        let now = Date()
        let stale = UUID(), excluded = UUID(), old = UUID()
        let ids = (0..<6).map { _ in UUID() }
        var sightings = ids.enumerated().map { BLERecoverySighting(id: $1, rssi: -40 - $0 * 5, lastSeen: now) }
        sightings.append(BLERecoverySighting(id: stale, rssi: -10, lastSeen: now))
        sightings.append(BLERecoverySighting(id: excluded, rssi: -11, lastSeen: now))
        sightings.append(BLERecoverySighting(id: old, rssi: -12, lastSeen: now.addingTimeInterval(-10)))
        let picked = BLEIdentityRecoveryPolicy.candidates(
            from: sightings.shuffled(), staleID: stale, excluded: [excluded], reported: [:],
            boardUUID: wanted, now: now)
        XCTAssertEqual(picked, Array(ids.prefix(BLEIdentityRecoveryPolicy.maxCandidates)))
    }

    func testAKnownMatchGoesFirstAndOnlyAnotherBoardsPeripheralIsSkipped() {
        let now = Date()
        let strong = UUID(), knownMine = UUID(), knownOther = UUID()
        let sightings = [BLERecoverySighting(id: strong, rssi: -30, lastSeen: now),
                         BLERecoverySighting(id: knownMine, rssi: -80, lastSeen: now),
                         BLERecoverySighting(id: knownOther, rssi: -20, lastSeen: now)]
        let picked = BLEIdentityRecoveryPolicy.candidates(
            from: sightings, staleID: UUID(), excluded: [],
            reported: [knownMine: wanted, knownOther: other], boardUUID: wanted, now: now)
        XCTAssertEqual(picked, [knownMine, strong])
    }

    func testOneRecoveryPerBoardPerCooldown() {
        let start = Date()
        XCTAssertTrue(BLEIdentityRecoveryPolicy.mayAttempt(lastAttempt: nil, now: start))
        XCTAssertFalse(BLEIdentityRecoveryPolicy.mayAttempt(lastAttempt: start, now: start.addingTimeInterval(59)))
        XCTAssertTrue(BLEIdentityRecoveryPolicy.mayAttempt(
            lastAttempt: start, now: start.addingTimeInterval(BLEIdentityRecoveryPolicy.cooldown)))
    }

    func testRecoveryIsOfferedOnlyForABluetoothRecordWithAVerifiedUUID() {
        let store = makeStore()
        let id = UUID().uuidString
        XCTAssertNotNil(ConnectionViewModel.identityRecovery(
            for: KnownBoard(id: id, name: "a", physicalBoardID: wanted), boardStore: store))
        XCTAssertNil(ConnectionViewModel.identityRecovery(
            for: KnownBoard(id: id, name: "a"), boardStore: store), "no uuid")
        XCTAssertNil(ConnectionViewModel.identityRecovery(
            for: KnownBoard(id: id, name: "a", physicalBoardID: "A1B2C3D4E5F6"), boardStore: store), "pre-UUID id")
        XCTAssertNil(ConnectionViewModel.identityRecovery(
            for: KnownBoard(id: "10.0.0.2", name: "a", preferredTransport: "wifi", lastHost: "10.0.0.2",
                            physicalBoardID: wanted), boardStore: store), "Wi-Fi")
        XCTAssertNil(ConnectionViewModel.identityRecovery(
            for: KnownBoard(id: "hotspot:X", name: "a", preferredTransport: "hotspot", hotspotSSID: "X",
                            physicalBoardID: wanted), boardStore: store), "hotspot")
    }

    func testOtherSavedBoardsIdentifiersAreExcluded() {
        let store = makeStore()
        let mine = UUID(), theirs = UUID(), unverified = UUID()
        store.upsert(KnownBoard(id: mine.uuidString, name: "Rina-8E09", physicalBoardID: wanted))
        store.upsert(KnownBoard(id: theirs.uuidString, name: "Rina-8E09", physicalBoardID: other))
        store.upsert(KnownBoard(id: unverified.uuidString, name: "Rina-8E09"))
        let recovery = ConnectionViewModel.identityRecovery(for: store.boards[0], boardStore: store)
        XCTAssertEqual(recovery?.excludedPeripheralIDs(), [theirs, unverified])
    }

    // MARK: B2 search

    func testStaleIdentifierFindsTheBoardAmongTwoCandidates() async throws {
        let stale = UUID(), near = UUID(), far = UUID()
        let radio = RecoveryRadio(boards: [near: other, far: wanted])
        radio.sightings = [sighting(near, rssi: -40), sighting(far, rssi: -70), sighting(stale, rssi: -30)]
        let found = try await recoverer(radio).recover(staleID: stale, recovery: recovery(), isCurrent: { true })

        XCTAssertEqual(found, far)
        XCTAssertEqual(radio.probed, [near, far], "strongest first; the stale identifier is not a candidate")
        XCTAssertEqual(radio.released, [near], "the other board is released at once; the match stays open")
        XCTAssertFalse(radio.gathered)
    }

    func testNoMatchStopsAfterTheBoundAndReportsNotFoundNearby() async {
        let ids = (0..<6).map { _ in UUID() }
        let radio = RecoveryRadio(boards: Dictionary(uniqueKeysWithValues: ids.map { ($0, other) }))
        radio.sightings = ids.map { sighting($0, rssi: -50) }
        let ledger = BLEIdentityRecoveryLedger()
        do {
            _ = try await recoverer(radio, ledger).recover(staleID: UUID(), recovery: recovery(), isCurrent: { true })
            XCTFail("expected not found")
        } catch {
            XCTAssertEqual(RinaErrorText.message(for: error), BLEIdentityRecoverer.notFoundMessage)
        }
        XCTAssertEqual(radio.probed.count, BLEIdentityRecoveryPolicy.maxCandidates)
        XCTAssertEqual(Set(radio.released), Set(radio.probed))
        XCTAssertEqual(ledger.reportedUUIDs, Dictionary(uniqueKeysWithValues: radio.probed.map { ($0, other) }))

        // The next automatic retry inside the cooldown probes nobody.
        radio.probed = []
        do {
            let again = try await recoverer(radio, ledger).recover(staleID: UUID(), recovery: recovery(), isCurrent: { true })
            XCTAssertNil(again)
        } catch {
            XCTFail("a recovery inside the cooldown should not run: \(error)")
        }
        XCTAssertEqual(radio.probed, [])
    }

    func testOneBoardsProbeOfAnotherHelpsThatBoardsOwnRecovery() async throws {
        // A reset Bluetooth database: both saved boards have stale ids.
        let boardA = wanted, boardB = other
        let newA = UUID(), newB = UUID()
        let radio = RecoveryRadio(boards: [newA: boardA, newB: boardB])
        radio.sightings = [sighting(newB, rssi: -30), sighting(newA, rssi: -60)]
        let ledger = BLEIdentityRecoveryLedger()

        let foundA = try await recoverer(radio, ledger).recover(
            staleID: UUID(), recovery: recovery(for: boardA), isCurrent: { true })
        XCTAssertEqual(foundA, newA)
        XCTAssertEqual(radio.probed, [newB, newA])

        // A now holds newA; B's recovery must still reach newB, and first.
        radio.probed = []
        radio.inUseElsewhere = [newA]
        let foundB = try await recoverer(radio, ledger).recover(
            staleID: UUID(), recovery: recovery(for: boardB), isCurrent: { true })
        XCTAssertEqual(foundB, newB)
        XCTAssertEqual(radio.probed, [newB])
    }

    func testABoardTakenByAnotherSessionDuringTheSearchIsNotProbed() async throws {
        let first = UUID(), second = UUID(), mine = UUID()
        let radio = RecoveryRadio(boards: [first: other, second: other, mine: wanted])
        radio.sightings = [sighting(first, rssi: -30), sighting(second, rssi: -40), sighting(mine, rssi: -50)]
        radio.onProbe = { _ in radio.inUseElsewhere = [second] }
        let found = try await recoverer(radio).recover(staleID: UUID(), recovery: recovery(), isCurrent: { true })
        XCTAssertEqual(found, mine)
        XCTAssertEqual(radio.probed, [first, mine])
    }

    func testNoProbeStartsThatCouldEndAfterTheDeadline() async {
        var now = Date()
        let ledger = BLEIdentityRecoveryLedger(now: { now })
        let ids = (0..<3).map { _ in UUID() }
        let radio = RecoveryRadio(boards: Dictionary(uniqueKeysWithValues: ids.map { ($0, other) }))
        radio.sightings = ids.enumerated().map { BLERecoverySighting(id: $1, rssi: -40 - $0, lastSeen: now) }
        radio.onProbe = { _ in now = now.addingTimeInterval(BLEIdentityRecoveryPolicy.probeCost) }
        let deadline = now.addingTimeInterval(BLEIdentityRecoveryPolicy.probeCost * 2)
        do {
            _ = try await BLEIdentityRecoverer(radio: radio, ledger: ledger, deadline: deadline)
                .recover(staleID: UUID(), recovery: recovery(), isCurrent: { true })
            XCTFail("expected not found")
        } catch {
            XCTAssertEqual(RinaErrorText.message(for: error), BLEIdentityRecoverer.notFoundMessage)
        }
        XCTAssertEqual(radio.probed, Array(ids.prefix(2)))
    }

    func testARecoveryOutOfTimeBeforeAnyProbeLeavesNoCooldown() async throws {
        let near = UUID()
        let radio = RecoveryRadio(boards: [near: wanted])
        radio.sightings = [sighting(near, rssi: -40)]
        let ledger = BLEIdentityRecoveryLedger()
        let late = try await BLEIdentityRecoverer(radio: radio, ledger: ledger, deadline: Date())
            .recover(staleID: UUID(), recovery: recovery(), isCurrent: { true })
        XCTAssertNil(late)
        XCTAssertEqual(radio.probed, [])
        let found = try await recoverer(radio, ledger).recover(staleID: UUID(), recovery: recovery(), isCurrent: { true })
        XCTAssertEqual(found, near)
    }

    func testUserDisconnectMeansNoFallback() async {
        let near = UUID()
        let radio = RecoveryRadio(boards: [near: wanted])
        radio.sightings = [sighting(near, rssi: -40)]
        do {
            _ = try await recoverer(radio).recover(staleID: UUID(), recovery: recovery(), isCurrent: { false })
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(isCancelled(error), "\(error)")
        }
        XCTAssertEqual(radio.probed, [])
    }

    func testDisconnectDuringAProbeReleasesItAndProbesNoMore() async {
        let first = UUID(), second = UUID()
        let radio = RecoveryRadio(boards: [first: wanted, second: wanted])
        radio.sightings = [sighting(first, rssi: -40), sighting(second, rssi: -50)]
        var current = true
        radio.onProbe = { _ in current = false }
        do {
            _ = try await recoverer(radio).recover(staleID: UUID(), recovery: recovery(), isCurrent: { current })
            XCTFail("expected cancellation")
        } catch {
            XCTAssertTrue(isCancelled(error), "\(error)")
        }
        XCTAssertEqual(radio.probed, [first])
        XCTAssertEqual(radio.released, [first])
    }

    func testBoardsInUseOrSavedForOthersAreNeverProbed() async throws {
        let held = UUID(), savedOther = UUID(), mine = UUID()
        let radio = RecoveryRadio(boards: [held: wanted, savedOther: wanted, mine: wanted])
        radio.sightings = [sighting(held, rssi: -30), sighting(savedOther, rssi: -35), sighting(mine, rssi: -60)]
        radio.inUseElsewhere = [held]
        let found = try await recoverer(radio).recover(
            staleID: UUID(), recovery: recovery(excluding: [savedOther]), isCurrent: { true })
        XCTAssertEqual(found, mine)
        XCTAssertEqual(radio.probed, [mine])
    }

    func testWithoutFreshSightingsItScansBrieflyFirst() async throws {
        let near = UUID()
        let radio = RecoveryRadio(boards: [near: wanted])
        radio.onGather = { radio.sightings = [self.sighting(near, rssi: -40)] }
        let found = try await recoverer(radio).recover(staleID: UUID(), recovery: recovery(), isCurrent: { true })
        XCTAssertTrue(radio.gathered)
        XCTAssertEqual(found, near)
    }

    func testNoRecoveryWhileBluetoothIsNotReady() async throws {
        let near = UUID()
        let radio = RecoveryRadio(boards: [near: wanted])
        radio.sightings = [sighting(near, rssi: -40)]
        radio.isReadyForRecovery = false
        let found = try await recoverer(radio).recover(staleID: UUID(), recovery: recovery(), isCurrent: { true })
        XCTAssertNil(found)
        XCTAssertEqual(radio.probed, [])
    }

    // MARK: B2 saved record

    func testRecoveredBoardMovesItsSavedRecordWithoutADuplicate() async {
        let store = makeStore()
        let oldID = UUID(), newID = UUID(), otherID = UUID()
        let board = KnownBoard(id: oldID.uuidString, name: "Rina-8E09", physicalBoardID: wanted,
                               lastSeen: Date(timeIntervalSince1970: 1))
        store.upsert(board)
        store.upsert(KnownBoard(id: otherID.uuidString, name: "Rina-4801", physicalBoardID: other))
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let ble = ConfigBoardBLE()

        await model.connectSavedBoard(
            board, ble: ble, connection: BoardConnection(), boardStore: store,
            joinBoardHotspot: { $0 },
            connectTransport: { transport in
                // What `BLETransport` does when the UUID search finds the board.
                let ble = transport as! ConfigBoardBLE
                guard let recovery = ble.identityRecovery else { return false }
                ble.peripheralIdentifier = newID
                recovery.onRecovered(oldID, newID)
                return true
            })

        XCTAssertEqual(store.boards.map(\.id).sorted(), [newID.uuidString, otherID.uuidString].sorted())
        let moved = store.boards.first { $0.id == newID.uuidString }
        XCTAssertEqual(moved?.physicalBoardID, wanted)
        XCTAssertNotEqual(moved?.lastSeen, board.lastSeen, "the connect's own update reached the moved record")
        XCTAssertNil(model.lastErrorMessage)
    }

    func testABoardForgottenDuringRecoveryIsNotRecreated() {
        let store = makeStore()
        let oldID = UUID()
        let board = KnownBoard(id: oldID.uuidString, name: "Rina-8E09", physicalBoardID: wanted)
        store.upsert(board)
        let recovery = ConnectionViewModel.identityRecovery(for: board, boardStore: store)
        store.remove(id: board.id)
        recovery?.onRecovered(oldID, UUID())
        XCTAssertTrue(store.boards.isEmpty)
    }

    func testAScanRowConnectNeverCarriesARecovery() async {
        let store = makeStore()
        let ble = ConfigBoardBLE()
        ble.identityRecovery = recovery()
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        var carried: BLEIdentityRecovery?
        await model.connectBLE(DiscoveredPeripheral(id: UUID(), advertisedName: "Rina-8E09", rssi: -40),
                               ble: ble, connection: BoardConnection(), boardStore: store) { ble in
            carried = ble.identityRecovery
            return false
        }
        XCTAssertNil(carried)
    }

    // MARK: Helpers

    private func isCancelled(_ error: Error) -> Bool {
        if case .cancelled? = error as? RinaTransportError { return true }
        return false
    }

    private func sighting(_ id: UUID, rssi: Int) -> BLERecoverySighting {
        BLERecoverySighting(id: id, rssi: rssi, lastSeen: Date())
    }

    private func recovery(for boardUUID: String? = nil, excluding: Set<UUID> = []) -> BLEIdentityRecovery {
        BLEIdentityRecovery(boardUUID: boardUUID ?? wanted, excludedPeripheralIDs: { excluding },
                            onRecovered: { _, _ in })
    }

    private func recoverer(_ radio: RecoveryRadio,
                           _ ledger: BLEIdentityRecoveryLedger? = nil) -> BLEIdentityRecoverer {
        BLEIdentityRecoverer(radio: radio, ledger: ledger ?? BLEIdentityRecoveryLedger(), deadline: .distantFuture)
    }

    private func makeStore() -> BoardStore {
        let suite = "BLEIdentityRecoveryTests.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        return BoardStore(defaults: UserDefaults(suiteName: suite)!)
    }
}

/// Nearby boards by identifier, each reporting its UUID when probed.
@MainActor
private final class RecoveryRadio: BLEIdentityRecoveryRadio {
    let boards: [UUID: String]
    var sightings: [BLERecoverySighting] = []
    var inUseElsewhere: Set<UUID> = []
    var isReadyForRecovery = true
    var probed: [UUID] = []
    var released: [UUID] = []
    var gathered = false
    var onProbe: (UUID) -> Void = { _ in }
    var onGather: () -> Void = {}

    init(boards: [UUID: String]) { self.boards = boards }

    func recoverySightings() -> [BLERecoverySighting] { sightings }
    func gatherRecoverySightings(for duration: Duration) async throws {
        gathered = true
        onGather()
    }
    func probeBoardUUID(_ id: UUID) async throws -> String? {
        probed.append(id)
        onProbe(id)
        return boards[id]
    }
    func releaseProbe(_ id: UUID) { released.append(id) }
    func peripheralIDsInUseElsewhere() -> Set<UUID> { inUseElsewhere }
}

/// A scanner whose scan waits for Bluetooth, then can fail.
@MainActor
private final class WaitingScanner: BoardScanning {
    private(set) var discoveredPeripherals: [DiscoveredPeripheral] = []
    private(set) var isScanning = false
    private(set) var scanDidTimeOut = false
    private(set) var lastError: String?
    func startScan() { lastError = nil; isScanning = true }
    func stopScan() { isScanning = false }
    func fail(_ message: String) { isScanning = false; lastError = message }
}
