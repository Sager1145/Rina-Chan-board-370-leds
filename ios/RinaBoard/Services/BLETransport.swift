import Foundation
import CoreBluetooth
import OSLog
import RinaCore

@Observable
public final class DiscoveredPeripheral: Identifiable {
    public let id: UUID
    /// The board name from the scan-response manufacturer data
    /// (`BoardAdvertisedName`), or nil until a scan response arrives. Display
    /// only. Kept optional rather than defaulted so the UI can say "unnamed"
    /// instead of inventing a name that looks real.
    public var advertisedName: String?
    public var rssi: Int
    /// Refreshed on every advertisement so the list can drop boards that have
    /// gone away; BLE has no "disappeared" callback while scanning.
    public var lastSeen: Date

    public var name: String { advertisedName ?? NSLocalizedString("璃奈板（未命名）", comment: "Bluetooth connection status or error") }

    /// Last 4 hex characters of the CoreBluetooth identifier. The only thing
    /// that tells two anonymous boards apart in the list.
    public var shortID: String { String(id.uuidString.suffix(4)) }

    init(id: UUID, advertisedName: String?, rssi: Int, lastSeen: Date = Date()) {
        self.id = id
        self.advertisedName = advertisedName
        self.rssi = rssi
        self.lastSeen = lastSeen
    }
}

/// Parsed contents of the INFO characteristic
/// (`{"proto","device","name","fw","mtu","tcpPort","uuid"}`). `name` is the
/// board's display name; `uuid` is its identity.
public struct BLEInfo: Codable, Equatable, Sendable {
    public let proto: Int?
    public let device: String?
    public let name: String?
    public let fw: String?
    public let mtu: Int?
    public let tcpPort: Int?
    public let uuid: String?
}

/// CoreBluetooth transport: scans for the RinaLink service UUID, connects,
/// discovers RX (write)/TX (notify)/INFO (read) characteristics, and slices
/// outgoing writes to the negotiated MTU.
@Observable
@MainActor
public final class BLETransport: NSObject, @MainActor RinaTransport, @MainActor BLEConnecting, @unchecked Sendable {
    public let kind: TransportKind = .bluetooth

    /// Sorted strongest-signal-first, stale entries pruned. Only boards
    /// advertising the RinaLink service UUID ever land here.
    public private(set) var discoveredPeripherals: [DiscoveredPeripheral] = []
    public private(set) var isScanning = false
    /// The peripheral a `connect()` is currently in flight for, so the list can
    /// show progress on the row the user actually tapped.
    public private(set) var connectingPeripheralID: UUID?
    public private(set) var connectedPeripheralID: UUID?
    public private(set) var connectedPeripheralName: String?
    /// Signal strength sampled from the active BLE link. Advertisements stop
    /// after connection, so discovery RSSI cannot keep this value current.
    public private(set) var connectedRSSI: Int?
    public private(set) var infoJSON: Data?
    public private(set) var bleInfo: BLEInfo?
    /// Surfaced instead of silently no-oping when e.g. Bluetooth is off.
    public var lastError: String?

    private var centralManager: CBCentralManager!
    private var discoveredPeripheralObjects: [UUID: CBPeripheral] = [:]
    private var targetPeripheral: CBPeripheral?
    /// True after `didConnect` for the current target. A disconnect arriving
    /// before that point belongs to a cancellation from the previous attempt;
    /// CoreBluetooth reports a failure of the current attempt via
    /// `didFailToConnect` instead.
    private var hasConnectedLink = false
    private var rxCharacteristic: CBCharacteristic?
    private var txCharacteristic: CBCharacteristic?
    private var infoCharacteristic: CBCharacteristic?

    private let serviceCBUUID = CBUUID(string: RinaLinkConstants.serviceUUID)
    private let rxCBUUID = CBUUID(string: RinaLinkConstants.rxCharacteristicUUID)
    private let txCBUUID = CBUUID(string: RinaLinkConstants.txCharacteristicUUID)
    private let infoCBUUID = CBUUID(string: RinaLinkConstants.infoCharacteristicUUID)

    // MARK: Fan-out streams (C1)

    private var stateContinuations: [UUID: AsyncStream<TransportState>.Continuation] = [:]
    private var incomingContinuations: [UUID: AsyncStream<Data>.Continuation] = [:]

    /// A specific peripheral to connect to, set before calling `connect()`.
    public var peripheralIdentifier: UUID?
    /// Set for a saved board with a verified UUID: when `peripheralIdentifier`
    /// no longer reaches it, the connect looks for it by UUID among nearby
    /// boards (`BLEIdentityRecoverer`) and moves to the identifier it finds.
    public var identityRecovery: BLEIdentityRecovery?

    // MARK: identity recovery

    /// Every live transport, so a recovery never probes a board another
    /// session holds, is connecting to or targets.
    private static let liveTransports = NSHashTable<BLETransport>.weakObjects()
    private static let recoveryLedger = BLEIdentityRecoveryLedger.shared

    /// A short link opened only to read one board's INFO characteristic.
    private final class IdentityProbe {
        let peripheral: CBPeripheral
        var service: CBService?
        var continuation: CheckedContinuation<String?, Error>?
        var timeoutTask: Task<Void, Never>?
        init(_ peripheral: CBPeripheral) { self.peripheral = peripheral }
    }
    private var identityProbe: IdentityProbe?
    /// A recovery whose link has not reported ready yet: the saved record moves
    /// to `new` once this transport is connected to `new`.
    private var pendingRecoveryReport: (old: UUID, new: UUID, onRecovered: @MainActor (UUID, UUID) -> Void)?

    public var preferredChunkBytes: Int {
        let mtu = targetPeripheral?.maximumWriteValueLength(for: .withoutResponse) ?? 20
        return max(20, mtu)
    }

    // MARK: connect() continuation state (C2)

    private var poweredOnContinuation: CheckedContinuation<Void, Error>?
    private var poweredOnTimeoutTask: Task<Void, Never>?
    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var connectTimeoutTask: Task<Void, Never>?
    private var connectAttemptID = UUID()
    /// The connect attempt whose saved-board fallback scan is running, if any.
    private var resolverScanAttempt: UUID?
    private var connectSlot = BLEConnectAttemptSlot()
    private let disconnectGate = BLEDisconnectGate()
    /// Retains the `CBPeripheral` for a cancel that is still pending a
    /// terminal CoreBluetooth callback. Without this, callers clear
    /// `targetPeripheral` right after starting the cancel and CoreBluetooth
    /// may never deliver `didDisconnect`/`didFailToConnect` for a peripheral
    /// object nobody holds anymore, leaving the disconnect gate entry stuck.
    private var cancellingPeripherals: [UUID: CBPeripheral] = [:]
    /// Extra time given to a stuck cancel before giving up and reusing the
    /// peripheral anyway.
    private static let forceCancelGraceSeconds: TimeInterval = 2
    /// See `GateRecoveryBookkeeping`.
    private var gateRecovery = GateRecoveryBookkeeping()

    // MARK: write back-pressure (H3)

    private let writePump = RatePump(minInterval: 0, depth: 255)
    private var writeReadyContinuation: CheckedContinuation<Void, Error>?
    private var writeReadyWaitID: UUID?
    private var writeReadyTimeoutTask: Task<Void, Never>?

    // MARK: discovery housekeeping

    /// An advertising board is seen every ~100-1000 ms; 6 s of silence means it
    /// is genuinely gone rather than momentarily missed.
    private static let staleAfterSeconds: TimeInterval = 6
    private var pruneTask: Task<Void, Never>?

    /// Scanning is an action the user starts, not a mode the app sits in:
    /// `allowDuplicates` keeps the radio busy for as long as it runs, so a scan
    /// nobody stops drains the battery and leaves the spinner up forever when
    /// no board is nearby. Stop on our own once a board that is powered on
    /// would certainly have been seen (it advertises every ~100-1000 ms).
    public static let scanTimeoutSeconds: TimeInterval = 30
    private var scanTimeoutTask: Task<Void, Never>?
    private var rssiPollTask: Task<Void, Never>?
    /// True when the last scan ended on `scanTimeoutSeconds` rather than
    /// because the user stopped it or a connect took over, so the UI can say
    /// why the spinner went away.
    public private(set) var scanDidTimeOut = false
    private let logger = Logger(subsystem: "com.rinachan.board", category: "Bluetooth")

    override public init() {
        super.init()
        centralManager = CBCentralManager(delegate: self, queue: .main)
        Self.liveTransports.add(self)
    }

    public func stateStream() -> AsyncStream<TransportState> {
        let id = UUID()
        return AsyncStream { continuation in
            self.stateContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.stateContinuations.removeValue(forKey: id)
                }
            }
        }
    }

    public func incomingStream() -> AsyncStream<Data> {
        let id = UUID()
        return AsyncStream { continuation in
            self.incomingContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.incomingContinuations.removeValue(forKey: id)
                }
            }
        }
    }

    private func emitState(_ state: TransportState) {
        for continuation in stateContinuations.values { continuation.yield(state) }
    }

    private func emitIncoming(_ data: Data) {
        for continuation in incomingContinuations.values { continuation.yield(data) }
    }

    /// A scan requested while the manager is still starting (or asking for
    /// permission) waits here; `isScanning` is already true so the spinner
    /// shows and Stop cancels it.
    private var isWaitingToScan = false
    private var scanWaitTask: Task<Void, Never>?

    public func startScan() {
        guard !isScanning else { return }
        lastError = nil
        scanDidTimeOut = false
        discoveredPeripherals.removeAll()
        discoveredPeripheralObjects.removeAll()
        isScanning = true
        waitToScan(since: Date())
    }

    /// Starts the scan once Bluetooth is ready, keeps waiting while it is
    /// starting, and fails only for a terminal state or a spent wait.
    private func waitToScan(since started: Date) {
        switch Self.readiness(state: centralManager.state, authorization: CBManager.authorization,
                              waited: Date().timeIntervalSince(started)) {
        case .ready:
            beginScan()
        case .unavailable(let message):
            stopScan()
            lastError = message
            logger.error("BLE scan rejected: \(message, privacy: .public), state=\(self.centralManager.state.rawValue), authorization=\(CBManager.authorization.rawValue)")
        case .wait(let seconds):
            if !isWaitingToScan {
                logger.notice("BLE scan waiting for Bluetooth: state=\(self.centralManager.state.rawValue), authorization=\(CBManager.authorization.rawValue)")
            }
            isWaitingToScan = true
            scanWaitTask?.cancel()
            scanWaitTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, !Task.isCancelled, self.isWaitingToScan else { return }
                self.waitToScan(since: started)
            }
        }
    }

    private func beginScan() {
        isWaitingToScan = false
        scanWaitTask?.cancel()
        scanWaitTask = nil
        // allowDuplicates keeps RSSI live and gives `lastSeen` something to
        // advance, which is what makes stale pruning work.
        centralManager.scanForPeripherals(
            withServices: [serviceCBUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        startPruneLoop()
        startScanTimeout()
        logger.info("BLE scan started for RinaLink service \(self.serviceCBUUID.uuidString, privacy: .public)")
    }

    public func stopScan() {
        // CoreBluetooth only accepts the command while powered on.
        if centralManager.state == .poweredOn { centralManager.stopScan() }
        if isScanning {
            logger.info("BLE scan stopped; \(self.discoveredPeripherals.count) board(s) visible")
        }
        isScanning = false
        isWaitingToScan = false
        scanWaitTask?.cancel()
        scanWaitTask = nil
        pruneTask?.cancel()
        pruneTask = nil
        scanTimeoutTask?.cancel()
        scanTimeoutTask = nil
    }

    /// Ends a scan the user never stopped. Already-discovered rows stay on
    /// screen: they keep working because a board that answered a scan is still
    /// connectable, and dropping them would punish the user for waiting.
    private func startScanTimeout() {
        scanTimeoutTask?.cancel()
        scanTimeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.scanTimeoutSeconds * 1_000_000_000))
            guard let self, !Task.isCancelled, self.isScanning else { return }
            self.stopScan()
            self.scanDidTimeOut = true
            self.logger.info("BLE scan auto-stopped after \(Self.scanTimeoutSeconds, privacy: .public) s")
        }
    }

    /// Drops boards that have stopped advertising (powered off, out of range,
    /// or connected to someone else). Without this the list only ever grows and
    /// tapping a dead row costs the user a 15-second connect timeout.
    private func startPruneLoop() {
        pruneTask?.cancel()
        pruneTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.pruneStalePeripherals()
            }
        }
    }

    private func pruneStalePeripherals() {
        let cutoff = Date().addingTimeInterval(-Self.staleAfterSeconds)
        let staleIDs = Set(discoveredPeripherals.lazy.filter {
            $0.lastSeen < cutoff && $0.id != self.connectingPeripheralID && $0.id != self.connectedPeripheralID
        }.map(\.id))
        discoveredPeripherals.removeAll {
            // Never prune the board we are connecting to or connected to: it
            // stops advertising the moment the link is up (single-central
            // firmware), which would otherwise make the row vanish mid-tap.
            $0.lastSeen < cutoff && $0.id != connectingPeripheralID && $0.id != connectedPeripheralID
        }
        for id in staleIDs {
            discoveredPeripheralObjects.removeValue(forKey: id)
        }
    }

    enum BluetoothReadiness: Equatable {
        case ready
        /// Still starting or asking for permission: check again after this many seconds.
        case wait(TimeInterval)
        case unavailable(String)
    }

    /// How long a scan or connect waits for a manager that is starting or
    /// resetting once permission is decided.
    nonisolated static let startupWaitSeconds: TimeInterval = 5
    /// How long it waits while the system is still asking for permission.
    nonisolated static let permissionWaitSeconds: TimeInterval = 60

    /// The one decision for a scan or connect requested before Bluetooth is
    /// powered on. Only off, not allowed and unsupported fail at once.
    nonisolated static func readiness(state: CBManagerState, authorization: CBManagerAuthorization,
                                      waited: TimeInterval) -> BluetoothReadiness {
        switch state {
        case .poweredOn:
            return .ready
        case .poweredOff, .unauthorized, .unsupported:
            return .unavailable(bluetoothUnavailableMessage(state))
        default:
            break
        }
        let limit: TimeInterval
        switch authorization {
        case .denied, .restricted:
            return .unavailable(bluetoothUnavailableMessage(.unauthorized))
        case .notDetermined:
            limit = permissionWaitSeconds
        default:
            limit = startupWaitSeconds
        }
        if waited < limit { return .wait(limit - waited) }
        return .unavailable(authorization == .notDetermined
            ? NSLocalizedString("仍在等待蓝牙权限，请在系统提示中允许使用蓝牙后重试", comment: "Bluetooth permission prompt still unanswered")
            : bluetoothUnavailableMessage(state))
    }

    nonisolated static func bluetoothUnavailableMessage(_ state: CBManagerState) -> String {
        switch state {
        case .poweredOff: return NSLocalizedString("蓝牙已关闭，请在控制中心或设置中打开", comment: "Bluetooth connection status or error")
        case .unauthorized: return NSLocalizedString("未获得蓝牙权限，请在 设置 › 隐私与安全性 › 蓝牙 中允许", comment: "Bluetooth connection status or error")
        case .unsupported: return NSLocalizedString("此设备不支持蓝牙", comment: "Bluetooth connection status or error")
        case .resetting: return NSLocalizedString("蓝牙正在重置，请稍后重试", comment: "Bluetooth connection status or error")
        default: return NSLocalizedString("蓝牙不可用", comment: "Bluetooth connection status or error")
        }
    }

    public func connect() async throws {
        guard let attempt = connectSlot.enter() else {
            throw RinaTransportError.cancelled
        }
        // Only clear the slot if it is still this attempt's: `disconnect()`
        // (e.g. a board switch racing this same unwind) may have already
        // handed the slot to a newer attempt, and this `defer` must not steal
        // it back out from under that newer attempt.
        defer { connectSlot.exit(attempt) }
        connectAttemptID = attempt
        do {
            try await withTaskCancellationHandler {
                try Task.checkCancellation()
                try await connectSelectedPeripheral(attempt: attempt)
                try Task.checkCancellation()
            } onCancel: {
                Task { @MainActor [weak self] in
                    guard let self, self.connectAttemptID == attempt else { return }
                    self.disconnect()
                }
            }
        } catch {
            if connectAttemptID == attempt {
                // A recovery that did not end in a link must not be reported by a later connect.
                pendingRecoveryReport = nil
                let peripheral = targetPeripheral
                clearConnectionTarget()
                if let peripheral { cancelLink(peripheral) }
                lastError = RinaErrorText.message(for: error)
            }
            throw error
        }
    }

    private func connectSelectedPeripheral(attempt: UUID) async throws {
        let recoveryDeadline = Date().addingTimeInterval(BLEIdentityRecoveryPolicy.recoveryWindow)
        guard connectContinuation == nil else {
            logger.error("BLE connect rejected because another connection attempt is active")
            throw RinaTransportError.cancelled
        }
        guard let identifier = peripheralIdentifier else {
            clearConnectionTarget()
            let message = NSLocalizedString("未选择要连接的璃奈板", comment: "Bluetooth connection status or error")
            lastError = message
            logger.error("BLE connect rejected: no peripheral identifier")
            emitState(.failed(message))
            throw RinaTransportError.notConnected
        }

        try await waitForPoweredOn()
        guard connectAttemptID == attempt, peripheralIdentifier == identifier else {
            logger.notice("BLE connect selection changed while waiting for Bluetooth power")
            throw RinaTransportError.cancelled
        }
        // Never retain the previous target while resolving a new row. If Core
        // Bluetooth cannot retrieve the requested identifier, connecting must
        // fail rather than silently reconnecting to the last board.
        clearConnectionTarget()
        connectingPeripheralID = identifier
        emitState(.connecting)
        guard let (peripheral, source) = try await resolvePeripheral(identifier, attempt: attempt) else {
            // The saved identifier did not advertise during a full scan.
            if let link = try await recoverIdentity(from: identifier, attempt: attempt, deadline: recoveryDeadline) {
                try await openLink(link.peripheral, adopting: link.service, attempt: attempt)
                return
            }
            logger.notice("BLE saved board \(identifier.uuidString, privacy: .public) not found by identifier")
            throw RinaTransportError.underlying(BLEIdentityRecoverer.notFoundMessage)
        }
        let waitResult = try await disconnectGate.wait(for: peripheral.identifier)
        try Task.checkCancellation()
        // Explicit even though the attempt-ID guard right below would also
        // catch this in practice (disconnect() rotates connectAttemptID
        // before waking): a superseded wait must never be treated as license
        // to continue this attempt.
        if waitResult == .superseded { throw RinaTransportError.cancelled }
        // Bluetooth becoming unavailable is included here (not just attempt/
        // identifier staleness) so a wait that only resolved because
        // `handleBluetoothUnavailable` tore everything down cannot go on to
        // arm the ignore-marker or reuse the peripheral below.
        guard connectAttemptID == attempt, peripheralIdentifier == identifier, centralManager.state == .poweredOn else {
            throw RinaTransportError.cancelled
        }
        if waitResult == .timedOut {
            switch Self.gateTimeoutAction(state: peripheral.state) {
            case .forceCompleteNow:
                // Already disconnected, so there is no cancel left in flight
                // to race with reusing this peripheral.
                disconnectGate.forceComplete(peripheral.identifier)
                gateRecovery.onGraceWaitResult(.timedOut, id: peripheral.identifier)
                cancellingPeripherals.removeValue(forKey: peripheral.identifier)
                logger.notice("BLE force-cleared already-disconnected gate entry for \(peripheral.identifier.uuidString, privacy: .public)")
            case .recancelThenForce:
                // The previous cancel never got a terminal callback (the old
                // peripheral object was likely deallocated before CoreBluetooth
                // could deliver one). Retain this object, try the cancel once
                // more, then give up on waiting and reuse the peripheral rather
                // than getting stuck retrying forever.
                cancellingPeripherals[peripheral.identifier] = peripheral
                centralManager.cancelPeripheralConnection(peripheral)
                let graceResult: GateWaitResult
                do {
                    graceResult = try await disconnectGate.wait(for: peripheral.identifier, timeout: Self.forceCancelGraceSeconds)
                } catch is CancellationError {
                    // The re-cancel is still genuinely in flight; do not
                    // force-complete or drop the retained peripheral out from
                    // under it.
                    throw CancellationError()
                }
                try Task.checkCancellation()
                if graceResult == .superseded { throw RinaTransportError.cancelled }
                guard connectAttemptID == attempt, peripheralIdentifier == identifier, centralManager.state == .poweredOn else {
                    throw RinaTransportError.cancelled
                }
                // Only a genuine timeout arms the ignore-marker/force-completes
                // the gate: `.drained` here means the retained re-cancel got
                // its own terminal callback (which already did this cleanup),
                // so treating it as a stuck entry would swallow a real
                // `didFailToConnect` for the new attempt.
                if gateRecovery.onGraceWaitResult(graceResult, id: peripheral.identifier) {
                    disconnectGate.forceComplete(peripheral.identifier)
                    logger.notice("BLE force-cleared stuck disconnect gate entry for \(peripheral.identifier.uuidString, privacy: .public)")
                }
                cancellingPeripherals.removeValue(forKey: peripheral.identifier)
            }
        }
        guard centralManager.state == .poweredOn else {
            throw RinaTransportError.underlying(Self.bluetoothUnavailableMessage(centralManager.state))
        }
        do {
            try await openLink(peripheral, adopting: nil, attempt: attempt)
        } catch RinaTransportError.timeout where source == .retrieved {
            // CoreBluetooth still knew the identifier, but nothing answered it.
            guard let link = try await recoverIdentity(from: identifier, attempt: attempt, deadline: recoveryDeadline) else {
                throw RinaTransportError.timeout
            }
            try await openLink(link.peripheral, adopting: link.service, attempt: attempt)
        }
    }

    /// Connects `peripheral` and sets up RX/TX/INFO. With `service`, the link
    /// is a recovery probe that is already up: only the characteristics are
    /// left to discover.
    private func openLink(_ peripheral: CBPeripheral, adopting service: CBService?, attempt: UUID) async throws {
        guard connectAttemptID == attempt else { throw RinaTransportError.cancelled }
        targetPeripheral = peripheral
        peripheral.delegate = self
        connectingPeripheralID = peripheral.identifier
        lastError = nil
        stopScan()
        emitState(.connecting)
        if service != nil {
            gateRecovery.onDidConnect(id: peripheral.identifier)
            hasConnectedLink = true
        }
        logger.info("BLE connecting to \(peripheral.identifier.uuidString, privacy: .public) name=\(self.displayName(for: peripheral.identifier), privacy: .public) adopted=\(service != nil)")

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.connectContinuation = continuation
            self.connectTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard let self, !Task.isCancelled else { return }
                self.cancelLink(peripheral)
                self.resumeConnect(.failure(RinaTransportError.timeout))
            }
            if let service {
                peripheral.discoverCharacteristics([rxCBUUID, txCBUUID, infoCBUUID], for: service)
            } else {
                centralManager.connect(peripheral, options: nil)
            }
        }
    }

    private enum PeripheralSource: String { case discovered, retrieved, scanned }

    /// A new app process has no discovery objects, and CoreBluetooth may no
    /// longer have the saved peripheral cached. Retry by discovering that
    /// exact UUID; never pick a similarly named board or the first result.
    /// - Returns: nil when the identifier did not advertise during the scan.
    private func resolvePeripheral(_ identifier: UUID, attempt: UUID) async throws -> (CBPeripheral, PeripheralSource)? {
        if let peripheral = discoveredPeripheralObjects[identifier] {
            logger.notice("BLE saved board \(identifier.uuidString, privacy: .public) resolved from this scan")
            return (peripheral, .discovered)
        }
        if let peripheral = centralManager.retrievePeripherals(withIdentifiers: [identifier]).first
            ?? centralManager.retrieveConnectedPeripherals(withServices: [serviceCBUUID])
                .first(where: { $0.identifier == identifier }) {
            logger.notice("BLE saved board \(identifier.uuidString, privacy: .public) resolved by CoreBluetooth retrieve")
            return (peripheral, .retrieved)
        }

        logger.notice("Saved BLE peripheral is not cached; scanning for \(identifier.uuidString, privacy: .public)")
        // The fallback scan belongs to this attempt. `disconnect()` stops it
        // when it supersedes the attempt, so the replacement starts its own
        // and this attempt's unwind cannot stop a scan it no longer owns.
        if !isScanning {
            startScan()
            resolverScanAttempt = attempt
        }
        defer {
            if resolverScanAttempt == attempt {
                resolverScanAttempt = nil
                stopScan()
            }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard connectAttemptID == attempt, peripheralIdentifier == identifier else {
                throw RinaTransportError.cancelled
            }
            guard centralManager.state == .poweredOn else {
                throw RinaTransportError.underlying(Self.bluetoothUnavailableMessage(centralManager.state))
            }
            if let peripheral = discoveredPeripheralObjects[identifier] {
                logger.notice("BLE saved board \(identifier.uuidString, privacy: .public) resolved by scan")
                return (peripheral, .scanned)
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    /// Looks for the saved board by its UUID among nearby boards. nil when
    /// this attempt has no recovery or may not run one now. No probe starts
    /// that could end after `deadline`.
    private func recoverIdentity(from staleID: UUID, attempt: UUID,
                                 deadline: Date) async throws -> (peripheral: CBPeripheral, service: CBService)? {
        guard let recovery = identityRecovery else { return nil }
        let recoverer = BLEIdentityRecoverer(radio: self, ledger: Self.recoveryLedger, deadline: deadline)
        logger.notice("BLE identity recovery considered for saved \(staleID.uuidString, privacy: .public)")
        let found: UUID
        do {
            guard let match = try await recoverer.recover(staleID: staleID, recovery: recovery, isCurrent: {
                self.connectAttemptID == attempt && self.peripheralIdentifier == staleID
            }) else {
                logger.notice("BLE identity recovery not run for \(staleID.uuidString, privacy: .public) (Bluetooth not ready, cooldown or no time left)")
                return nil
            }
            found = match
        } catch {
            logger.notice("BLE identity recovery for \(staleID.uuidString, privacy: .public) ended: \(error.localizedDescription, privacy: .public)")
            throw error
        }
        guard let probe = identityProbe, probe.peripheral.identifier == found, let service = probe.service,
              probe.peripheral.state == .connected else {
            releaseProbe(found)
            throw RinaTransportError.underlying(BLEIdentityRecoverer.notFoundMessage)
        }
        identityProbe = nil
        peripheralIdentifier = found
        pendingRecoveryReport = (staleID, found, recovery.onRecovered)
        logger.notice("BLE identity recovery: saved \(staleID.uuidString, privacy: .public) answers as \(found.uuidString, privacy: .public)")
        return (probe.peripheral, service)
    }

    /// A3: never overwrite a still-pending `poweredOnContinuation` — resume
    /// the stale one with `.cancelled` first so it can't be leaked/silently
    /// dropped (e.g. two overlapping `connect()` calls).
    private func resumePoweredOn(_ result: Result<Void, Error>) {
        poweredOnTimeoutTask?.cancel()
        poweredOnTimeoutTask = nil
        guard let continuation = poweredOnContinuation else { return }
        poweredOnContinuation = nil
        switch result {
        case .success: continuation.resume()
        case .failure(let error): continuation.resume(throwing: error)
        }
    }

    /// Waits while the manager is starting, resetting or asking for
    /// permission (`readiness`). A spent wait reports Bluetooth's own state,
    /// never "the board did not respond": no board was contacted.
    private func waitForPoweredOn() async throws {
        let started = Date()
        while true {
            switch Self.readiness(state: centralManager.state, authorization: CBManager.authorization,
                                  waited: Date().timeIntervalSince(started)) {
            case .ready:
                return
            case .unavailable(let message):
                throw RinaTransportError.underlying(message)
            case .wait(let seconds):
                try await waitForStateChange(upTo: seconds)
            }
        }
    }

    /// Returns on the next state update or after `seconds`, whichever is first.
    private func waitForStateChange(upTo seconds: TimeInterval) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            if poweredOnContinuation != nil {
                resumePoweredOn(.failure(RinaTransportError.cancelled))
            }
            self.poweredOnContinuation = continuation
            self.poweredOnTimeoutTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(seconds))
                guard let self, !Task.isCancelled else { return }
                self.resumePoweredOn(.success(()))
            }
        }
    }

    private func resumeConnect(_ result: Result<Void, Error>) {
        guard let continuation = connectContinuation else { return }
        connectContinuation = nil
        connectTimeoutTask?.cancel()
        connectTimeoutTask = nil
        switch result {
        case .success:
            connectingPeripheralID = nil
            connectedPeripheralID = targetPeripheral?.identifier
            connectedPeripheralName = bleInfo?.name ?? targetPeripheral.map { displayName(for: $0.identifier) }
            if let targetPeripheral { startRSSIPolling(targetPeripheral) }
            lastError = nil
            emitState(.connected)
            if let id = connectedPeripheralID {
                logger.info("BLE ready: \(id.uuidString, privacy: .public) name=\(self.connectedPeripheralName ?? "unknown", privacy: .public) writeMTU=\(self.preferredChunkBytes)")
            }
            if let report = pendingRecoveryReport, report.new == connectedPeripheralID {
                pendingRecoveryReport = nil
                report.onRecovered(report.old, report.new)
            }
            continuation.resume()
        case .failure(let error):
            // Service/characteristic/CCCD failure still leaves a physical BLE
            // link. Release it so the single-central board advertises again.
            let peripheral = targetPeripheral
            clearConnectionTarget()
            if let peripheral {
                gateRecovery.onAbandon(id: peripheral.identifier)
                cancelLink(peripheral)
            }
            resumeWriteReady(.failure(error))
            lastError = RinaErrorText.message(for: error)
            logger.error("BLE connection failed: \(error.localizedDescription, privacy: .public)")
            continuation.resume(throwing: error)
        }
    }

    private func displayName(for identifier: UUID) -> String {
        discoveredPeripherals.first(where: { $0.id == identifier })?.name
            ?? String(format: NSLocalizedString("璃奈板（%@）", comment: "unnamed board with short identifier"), String(identifier.uuidString.suffix(4)))
    }

    private func clearConnectionTarget() {
        rssiPollTask?.cancel()
        rssiPollTask = nil
        targetPeripheral?.delegate = nil
        targetPeripheral = nil
        hasConnectedLink = false
        connectingPeripheralID = nil
        connectedPeripheralID = nil
        connectedPeripheralName = nil
        connectedRSSI = nil
        rxCharacteristic = nil
        txCharacteristic = nil
        infoCharacteristic = nil
        infoJSON = nil
        bleInfo = nil
    }

    private func isCurrent(_ peripheral: CBPeripheral) -> Bool {
        peripheral === targetPeripheral
    }

    private func startRSSIPolling(_ peripheral: CBPeripheral) {
        rssiPollTask?.cancel()
        connectedRSSI = nil
        peripheral.readRSSI()
        rssiPollTask = Task { [weak self, weak peripheral] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(2)) }
                catch { return }
                guard let self, let peripheral, !Task.isCancelled,
                      self.isCurrent(peripheral), peripheral.state == .connected else { return }
                peripheral.readRSSI()
            }
        }
    }

    /// CoreBluetooth uses 127 when an RSSI sample is unavailable.
    static func normalizedRSSI(_ value: NSNumber) -> Int? {
        let rssi = value.intValue
        return rssi == 127 ? nil : rssi
    }

    /// Pure decision for what to do after `BLEDisconnectGate.wait` reports
    /// `.timedOut`, split out of `connectSelectedPeripheral` so it is testable
    /// without a real `CBCentralManager`/`CBPeripheral`.
    static func gateTimeoutAction(state: CBPeripheralState) -> GateTimeoutAction {
        state == .disconnected ? .forceCompleteNow : .recancelThenForce
    }

    /// Keeps the connected label and saved discovery row current after a
    /// successful `set_device_name` command.
    public func updateConnectedPeripheralName(_ name: String) {
        guard let id = connectedPeripheralID else { return }
        connectedPeripheralName = name
        discoveredPeripherals.first(where: { $0.id == id })?.advertisedName = name
        logger.info("BLE connected board renamed to \(name, privacy: .public)")
    }

    private func resumeWriteReady(_ result: Result<Void, Error> = .success(())) {
        writeReadyTimeoutTask?.cancel()
        writeReadyTimeoutTask = nil
        writeReadyWaitID = nil
        guard let continuation = writeReadyContinuation else { return }
        writeReadyContinuation = nil
        continuation.resume(with: result)
    }

    private func cancelLink(_ peripheral: CBPeripheral) {
        guard peripheral.state != .disconnected else { return }
        guard disconnectGate.begin(peripheral.identifier) else { return }
        // A fresh cancel is starting; any stale ignore-marker from a previous
        // force-complete of this identifier no longer applies.
        gateRecovery.onCancelBegin(id: peripheral.identifier)
        cancellingPeripherals[peripheral.identifier] = peripheral
        logger.notice("BLE cancel pending for \(peripheral.identifier.uuidString, privacy: .public)")
        centralManager.cancelPeripheralConnection(peripheral)
    }

    /// Teardown for `.unauthorized`/`.unsupported`/`.poweredOff`, which stay
    /// until the user acts: resume every pending waiter so nothing hangs
    /// forever while the radio is unavailable.
    private func handleBluetoothUnavailable(_ state: CBManagerState) {
        let message = Self.bluetoothUnavailableMessage(state)
        resumePoweredOn(.failure(RinaTransportError.underlying(message)))
        lastError = message
        stopScan()
        tearDownLinks(message: message)
        logger.error("Bluetooth state became unavailable: \(message, privacy: .public)")
    }

    /// `.resetting`/`.unknown` pass on their own: the links are gone, but a
    /// connect or scan waiting for power keeps waiting (`readiness`), and a
    /// running scan resumes once the manager is back.
    private func handleBluetoothInterrupted(_ state: CBManagerState) {
        let message = Self.bluetoothUnavailableMessage(state)
        if isScanning && !isWaitingToScan {
            pruneTask?.cancel()
            pruneTask = nil
            scanTimeoutTask?.cancel()
            scanTimeoutTask = nil
            waitToScan(since: Date())
        }
        // Wakes a power-on waiter so it decides again for the new state.
        resumePoweredOn(.success(()))
        guard targetPeripheral != nil || connectContinuation != nil || identityProbe != nil else { return }
        lastError = message
        tearDownLinks(message: message)
        logger.error("Bluetooth interrupted: \(message, privacy: .public)")
    }

    private func tearDownLinks(message: String) {
        if let peripheral = targetPeripheral {
            centralManager.cancelPeripheralConnection(peripheral)
        }
        if let probe = identityProbe {
            identityProbe = nil
            probe.peripheral.delegate = nil
            finishProbe(probe, .failure(RinaTransportError.underlying(message)))
        }
        clearConnectionTarget()
        disconnectGate.completeAll()
        cancellingPeripherals.removeAll()
        gateRecovery.onReset()
        resumeConnect(.failure(RinaTransportError.underlying(message)))
        emitState(.failed(message))
    }

    public func disconnect() {
        connectAttemptID = UUID()
        pendingRecoveryReport = nil
        // Free the single-flight slot immediately so a `connect()` called
        // right after this (e.g. `BoardConnection` switching boards in the
        // same main-actor turn) can start its new attempt without waiting for
        // the superseded attempt's own suspended call stack to unwind. That
        // unwind's `defer` in `connect()` is keyed on its own attempt token,
        // so it cannot clobber the new attempt's claim on this slot.
        connectSlot.disconnect()
        let peripheral = targetPeripheral
        let identifier = peripheral?.identifier
        // Wake a connect attempt that might be parked inside
        // `disconnectGate.wait`, for whichever peripheral it is actually
        // waiting on — which is not necessarily `peripheralIdentifier`: when
        // switching boards, that public property may already have been
        // updated to the *new* board before this `disconnect()` runs, and the
        // wait is also not necessarily for `targetPeripheral` either (that is
        // only assigned after the gate wait/timeout dance completes).
        // `connect()` is single-flight, so waking every parked waiter is
        // always correct. Without this, `disconnect()` rotates
        // `connectAttemptID` but the superseded attempt only re-checks it
        // once the gate's own timeout elapses (up to 5 s, or a further 2 s
        // grace period), keeping the connect slot taken and rejecting a
        // new `connect()` for that whole window. The pending gate entry
        // itself is left untouched: the underlying cancel may still be
        // genuinely in flight.
        disconnectGate.wakeAllWaiters()
        if resolverScanAttempt != nil {
            // The superseded attempt's saved-board fallback scan ends with it.
            resolverScanAttempt = nil
            stopScan()
        }
        if let probe = identityProbe {
            releaseProbe(probe.peripheral.identifier)
        }
        clearConnectionTarget()
        if let peripheral {
            gateRecovery.onAbandon(id: peripheral.identifier)
            cancelLink(peripheral)
        }
        resumeConnect(.failure(RinaTransportError.cancelled))
        resumePoweredOn(.failure(RinaTransportError.cancelled))
        resumeWriteReady(.failure(RinaTransportError.notConnected))
        emitState(.disconnected)
        if let identifier {
            logger.info("BLE disconnected by app from \(identifier.uuidString, privacy: .public)")
        }
    }

    /// Cancels only this transport's links and retains their peripheral objects
    /// until CoreBluetooth confirms disconnection. UI state is cleared earlier
    /// by `disconnect()`, so it cannot serve as terminal cleanup evidence.
    func disconnectAndWait(timeout: TimeInterval = 5) async throws -> Bool {
        var peripherals = cancellingPeripherals
        if let peripheral = targetPeripheral {
            peripherals[peripheral.identifier] = peripheral
        }
        disconnect()
        stopScan()
        var disconnected = true
        for (identifier, peripheral) in peripherals {
            let confirmed = try await Self.waitForTerminalDisconnection(
                gate: disconnectGate, identifier: identifier, timeout: timeout,
                state: { peripheral.state })
            disconnected = confirmed && disconnected
        }
        return disconnected
    }

    /// The gate can also be force-cleared during recovery. Require independent
    /// peripheral state evidence so that bookkeeping never proves link teardown.
    static func waitForTerminalDisconnection(
        gate: BLEDisconnectGate, identifier: UUID, timeout: TimeInterval,
        state: @MainActor () -> CBPeripheralState
    ) async throws -> Bool {
        let result = try await gate.wait(for: identifier, timeout: timeout)
        return result == .drained && state() == .disconnected
    }

    public func send(_ data: Data) async throws {
        let attempt = connectAttemptID
        guard let peripheral = targetPeripheral, let rx = rxCharacteristic else {
            throw RinaTransportError.notConnected
        }
        try await writePump.run { @MainActor [weak self] in
            guard let self, self.connectAttemptID == attempt,
                  self.targetPeripheral === peripheral, self.rxCharacteristic === rx else {
                throw CancellationError()
            }
            try await self.sendSerial(data)
        }
    }

    private func sendSerial(_ data: Data) async throws {
        try Task.checkCancellation()
        guard let peripheral = targetPeripheral, let rx = rxCharacteristic else {
            throw RinaTransportError.notConnected
        }
        let writeType: CBCharacteristicWriteType = rx.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        let chunkSize = max(20, peripheral.maximumWriteValueLength(for: writeType))
        var offset = 0
        while offset < data.count {
            // Cancellation is safe before the first byte. Once a framed packet
            // has started, finish it so the next packet cannot be parsed as the
            // missing tail of this one.
            if offset == 0 { try Task.checkCancellation() }
            guard peripheral === targetPeripheral, rx === rxCharacteristic else {
                throw RinaTransportError.notConnected
            }
            let end = min(offset + chunkSize, data.count)
            let slice = data.subdata(in: offset..<end)
            if writeType == .withoutResponse, !peripheral.canSendWriteWithoutResponse {
                do {
                    try await waitForWriteReady(cancellable: offset == 0)
                } catch {
                    // A timed-out partial packet poisons the byte stream. Reset
                    // that exact link before allowing a later request to send.
                    if offset > 0, peripheral === targetPeripheral {
                        disconnect()
                    }
                    throw error
                }
                guard peripheral === targetPeripheral, rx === rxCharacteristic else {
                    throw RinaTransportError.notConnected
                }
            }
            peripheral.writeValue(slice, for: rx, type: writeType)
            offset = end
        }
        try Task.checkCancellation()
    }

    private func waitForWriteReady(cancellable: Bool) async throws {
        let waitID = UUID()
        if cancellable {
            try Task.checkCancellation()
            try await withTaskCancellationHandler {
                try await suspendUntilWriteReady(waitID: waitID)
            } onCancel: {
                Task { @MainActor [weak self] in
                    guard let self, self.writeReadyWaitID == waitID else { return }
                    self.resumeWriteReady(.failure(CancellationError()))
                }
            }
        } else {
            try await suspendUntilWriteReady(waitID: waitID)
        }
    }

    private func suspendUntilWriteReady(waitID: UUID) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            self.writeReadyWaitID = waitID
            self.writeReadyContinuation = continuation
            self.writeReadyTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self, !Task.isCancelled, self.writeReadyWaitID == waitID else { return }
                self.resumeWriteReady(.failure(RinaTransportError.timeout))
            }
        }
    }
}

// MARK: - CBCentralManagerDelegate / CBPeripheralDelegate
//
// The class is `@MainActor`, but CoreBluetooth requires these delegate
// methods to be `nonisolated`. Since the central manager is created with
// `queue: .main`, all of these callbacks are already dispatched on the main
// queue/thread, so `MainActor.assumeIsolated` is safe here and preserves
// callback ordering (a `Task { @MainActor in }` hop would not).
extension BLETransport: CBCentralManagerDelegate {
    public nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        MainActor.assumeIsolated {
            switch central.state {
            case .poweredOn:
                resumePoweredOn(.success(()))
                if isWaitingToScan { beginScan() }
            case .unauthorized, .unsupported, .poweredOff:
                // A3: resume any waiter instead of leaving `connect()` hung
                // forever when Bluetooth is off/unauthorized/unsupported.
                handleBluetoothUnavailable(central.state)
            case .resetting, .unknown:
                // Transient: the radio is torn down and rebuilt (or still
                // starting), so live links and pending gate entries are gone,
                // but a request waiting for power is not failed for it.
                handleBluetoothInterrupted(central.state)
            @unknown default:
                handleBluetoothInterrupted(central.state)
            }
        }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral, advertisementData: [String: Any], rssi RSSI: NSNumber) {
        // CoreBluetooth merges the scan response into this callback while
        // actively scanning, so the manufacturer data carrying the name
        // arrives here. The GAP name (`peripheral.name`) is a constant
        // "RinaBoard" and may be a cached old name, so it is never read.
        // Read here, outside the isolated closure: `Data` is Sendable, the
        // `[String: Any]` dictionary is not.
        let manufacturerData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        MainActor.assumeIsolated {
            let resolved = BoardAdvertisedName.parse(manufacturerData: manufacturerData)
            discoveredPeripheralObjects[peripheral.identifier] = peripheral

            // A packet without an RSSI sample keeps the row's last value; a
            // board first seen that way gets its row from the next packet.
            let rssi = Self.normalizedRSSI(RSSI)
            if let existing = discoveredPeripherals.first(where: { $0.id == peripheral.identifier }) {
                if let rssi { existing.rssi = rssi }
                existing.lastSeen = Date()
                // Keep the last good name: some advertisement packets carry the
                // service UUID only, and blanking the row would make it flicker.
                if let resolved { existing.advertisedName = resolved }
            } else if let rssi {
                discoveredPeripherals.append(
                    DiscoveredPeripheral(id: peripheral.identifier, advertisedName: resolved, rssi: rssi))
                logger.info("Discovered Rina board \(peripheral.identifier.uuidString, privacy: .public) name=\(resolved ?? "unnamed", privacy: .public) RSSI=\(rssi)")
            }
            sortDiscovered()

        }
    }

    /// Strongest signal first — the board in the user's hand should be the top
    /// row. Ties break on a stable key so rows never swap while being tapped.
    private func sortDiscovered() {
        discoveredPeripherals.sort {
            $0.rssi == $1.rssi ? $0.id.uuidString < $1.id.uuidString : $0.rssi > $1.rssi
        }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            if disconnectGate.contains(peripheral.identifier) {
                central.cancelPeripheralConnection(peripheral)
                return
            }
            if let probe = identityProbe, probe.peripheral === peripheral {
                armProbeTimeout(probe, BLEIdentityRecoveryPolicy.probeReadTimeout)
                peripheral.discoverServices([serviceCBUUID])
                return
            }
            guard isCurrent(peripheral) else {
                logger.notice("Ignoring stale didConnect for \(peripheral.identifier.uuidString, privacy: .public)")
                central.cancelPeripheralConnection(peripheral)
                return
            }
            // The new link is confirmed live: a terminal callback from here
            // on can only belong to it, not to a previously force-cleared
            // cancel.
            gateRecovery.onDidConnect(id: peripheral.identifier)
            hasConnectedLink = true
            logger.info("BLE link connected; discovering RinaLink service on \(peripheral.identifier.uuidString, privacy: .public)")
            peripheral.discoverServices([serviceCBUUID])
        }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            if disconnectGate.complete(peripheral.identifier) {
                cancellingPeripherals.removeValue(forKey: peripheral.identifier)
                logger.notice("BLE cancel confirmed via didFailToConnect for \(peripheral.identifier.uuidString, privacy: .public)")
                return
            }
            if gateRecovery.onTerminal(id: peripheral.identifier) {
                logger.notice("Ignoring late didFailToConnect for previously force-cleared cancel \(peripheral.identifier.uuidString, privacy: .public)")
                return
            }
            if let probe = identityProbe, probe.peripheral === peripheral {
                finishProbe(probe, .success(nil))
                return
            }
            guard isCurrent(peripheral) else {
                logger.notice("Ignoring stale didFailToConnect for \(peripheral.identifier.uuidString, privacy: .public)")
                return
            }
            let message = error.map { RinaErrorText.message(for: $0) }
                ?? NSLocalizedString("蓝牙连接失败", comment: "Bluetooth connection failed without a system error")
            emitState(.failed(message))
            resumeConnect(.failure(RinaTransportError.underlying(message)))
        }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        MainActor.assumeIsolated {
            if disconnectGate.complete(peripheral.identifier) {
                cancellingPeripherals.removeValue(forKey: peripheral.identifier)
                logger.notice("BLE cancel confirmed via didDisconnect for \(peripheral.identifier.uuidString, privacy: .public)")
                return
            }
            if gateRecovery.onTerminal(id: peripheral.identifier) {
                logger.notice("Ignoring late didDisconnect for previously force-cleared cancel \(peripheral.identifier.uuidString, privacy: .public)")
                return
            }
            if let probe = identityProbe, probe.peripheral === peripheral {
                finishProbe(probe, .success(nil))
                return
            }
            guard isCurrent(peripheral) else {
                logger.notice("Ignoring stale didDisconnect for \(peripheral.identifier.uuidString, privacy: .public)")
                return
            }
            let identifier = peripheral.identifier
            let errorDescription = error?.localizedDescription
            clearConnectionTarget()
            if let errorDescription {
                logger.error("BLE disconnected from \(identifier.uuidString, privacy: .public): \(errorDescription, privacy: .public)")
            } else {
                logger.info("BLE disconnected from \(identifier.uuidString, privacy: .public)")
            }
            emitState(.disconnected)
            resumeConnect(.failure(error.map { RinaTransportError.underlying(RinaErrorText.message(for: $0)) } ?? RinaTransportError.notConnected))
            resumeWriteReady(.failure(error.map { RinaTransportError.underlying(RinaErrorText.message(for: $0)) } ?? RinaTransportError.notConnected))
        }
    }
}

extension BLETransport: CBPeripheralDelegate {
    public nonisolated func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral), connectedPeripheralID == peripheral.identifier else { return }
            if let error {
                logger.debug("BLE RSSI read failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            guard let rssi = Self.normalizedRSSI(RSSI) else { return }
            connectedRSSI = rssi
            if let discovered = discoveredPeripherals.first(where: { $0.id == peripheral.identifier }) {
                discovered.rssi = rssi
                discovered.lastSeen = Date()
                sortDiscovered()
            }
        }
    }

    public nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        MainActor.assumeIsolated {
            if let probe = identityProbe, probe.peripheral === peripheral {
                guard error == nil, let service = peripheral.services?.first(where: { $0.uuid == serviceCBUUID }) else {
                    finishProbe(probe, .success(nil))
                    return
                }
                probe.service = service
                peripheral.discoverCharacteristics([infoCBUUID], for: service)
                return
            }
            guard isCurrent(peripheral) else {
                logger.notice("Ignoring stale service discovery for \(peripheral.identifier.uuidString, privacy: .public)")
                return
            }
            guard hasConnectedLink else {
                logger.notice("Ignoring service discovery before current link confirmation for \(peripheral.identifier.uuidString, privacy: .public)")
                return
            }
            if let error {
                resumeConnect(.failure(RinaTransportError.underlying(RinaErrorText.message(for: error))))
                return
            }
            guard let service = peripheral.services?.first(where: { $0.uuid == serviceCBUUID }) else {
                resumeConnect(.failure(RinaTransportError.underlying(NSLocalizedString("这台设备没有提供璃奈板的蓝牙服务", comment: "Bluetooth connection error: RinaLink GATT service not found"))))
                return
            }
            logger.debug("RinaLink service discovered; requesting characteristics")
            peripheral.discoverCharacteristics([rxCBUUID, txCBUUID, infoCBUUID], for: service)
        }
    }

    public nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        MainActor.assumeIsolated {
            if let probe = identityProbe, probe.peripheral === peripheral {
                guard error == nil, let info = service.characteristics?.first(where: { $0.uuid == infoCBUUID }) else {
                    finishProbe(probe, .success(nil))
                    return
                }
                peripheral.readValue(for: info)
                return
            }
            guard isCurrent(peripheral) else {
                logger.notice("Ignoring stale characteristic discovery for \(peripheral.identifier.uuidString, privacy: .public)")
                return
            }
            guard hasConnectedLink else {
                logger.notice("Ignoring characteristic discovery before current link confirmation for \(peripheral.identifier.uuidString, privacy: .public)")
                return
            }
            if let error {
                resumeConnect(.failure(RinaTransportError.underlying(RinaErrorText.message(for: error))))
                return
            }
            guard let characteristics = service.characteristics else {
                resumeConnect(.failure(RinaTransportError.underlying(NSLocalizedString("璃奈板的蓝牙服务不完整，请重新连接", comment: "Bluetooth connection error: RinaLink GATT characteristics missing"))))
                return
            }
            for characteristic in characteristics {
                switch characteristic.uuid {
                case rxCBUUID:
                    rxCharacteristic = characteristic
                case txCBUUID:
                    txCharacteristic = characteristic
                    peripheral.setNotifyValue(true, for: characteristic)
                case infoCBUUID:
                    infoCharacteristic = characteristic
                    peripheral.readValue(for: characteristic)
                default:
                    break
                }
            }
            guard rxCharacteristic != nil, txCharacteristic != nil else {
                resumeConnect(.failure(RinaTransportError.underlying(NSLocalizedString("璃奈板的蓝牙服务不完整，请重新连接", comment: "Bluetooth connection error: RinaLink GATT characteristics missing"))))
                return
            }
        }
    }

    public nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral), characteristic === txCharacteristic else {
                logger.notice("Ignoring stale notification-state callback for \(peripheral.identifier.uuidString, privacy: .public)")
                return
            }
            if let error {
                resumeConnect(.failure(RinaTransportError.underlying(RinaErrorText.message(for: error))))
                return
            }
            guard characteristic.isNotifying else {
                resumeConnect(.failure(RinaTransportError.underlying(NSLocalizedString("璃奈板未能启用蓝牙通知，请重新连接", comment: "Bluetooth connection status or error"))))
                return
            }
            guard rxCharacteristic != nil else { return }
            resumeConnect(.success(()))
        }
    }

    public nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        MainActor.assumeIsolated {
            if let probe = identityProbe, probe.peripheral === peripheral {
                guard characteristic.uuid == infoCBUUID else { return }
                let info = error == nil ? characteristic.value.flatMap { try? JSONDecoder().decode(BLEInfo.self, from: $0) } : nil
                finishProbe(probe, .success(BoardUUID.canonical(info?.uuid)))
                return
            }
            guard isCurrent(peripheral) else {
                logger.notice("Ignoring stale value callback for \(peripheral.identifier.uuidString, privacy: .public)")
                return
            }
            if let error {
                logger.error("BLE characteristic read/notify failed: \(error.localizedDescription, privacy: .public)")
                return
            }
            guard let value = characteristic.value else { return }
            if characteristic === txCharacteristic {
                emitIncoming(value)
            } else if characteristic === infoCharacteristic {
                infoJSON = value
                bleInfo = try? JSONDecoder().decode(BLEInfo.self, from: value)
                if let name = bleInfo?.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    connectedPeripheralName = name
                }
                logger.info("BLE INFO received name=\(self.bleInfo?.name ?? "missing", privacy: .public) firmware=\(self.bleInfo?.fw ?? "missing", privacy: .public) mtu=\(self.bleInfo?.mtu ?? -1)")
            }
        }
    }

    public nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        MainActor.assumeIsolated {
            guard isCurrent(peripheral) else { return }
            resumeWriteReady()
        }
    }
}

// MARK: - Identity recovery radio

extension BLETransport: BLEIdentityRecoveryRadio {
    var isReadyForRecovery: Bool {
        centralManager.state == .poweredOn && CBManager.authorization == .allowedAlways
    }

    func recoverySightings() -> [BLERecoverySighting] {
        discoveredPeripherals.map { BLERecoverySighting(id: $0.id, rssi: $0.rssi, lastSeen: $0.lastSeen) }
    }

    func gatherRecoverySightings(for duration: Duration) async throws {
        guard centralManager.state == .poweredOn else { return }
        let attempt = connectAttemptID
        if !isScanning {
            startScan()
            resolverScanAttempt = attempt
        }
        defer {
            if resolverScanAttempt == attempt {
                resolverScanAttempt = nil
                stopScan()
            }
        }
        let deadline = ContinuousClock.now.advanced(by: duration)
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            guard connectAttemptID == attempt else { throw RinaTransportError.cancelled }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    func probeBoardUUID(_ id: UUID) async throws -> String? {
        guard identityProbe == nil, centralManager.state == .poweredOn,
              let peripheral = discoveredPeripheralObjects[id],
              !disconnectGate.contains(id) else { return nil }
        let probe = IdentityProbe(peripheral)
        identityProbe = probe
        peripheral.delegate = self
        logger.notice("BLE identity probe connecting to \(id.uuidString, privacy: .public)")
        // A cancelled connect reaches the probe through `disconnect()`, which
        // releases it and resumes this wait.
        let reported = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String?, Error>) in
            probe.continuation = continuation
            armProbeTimeout(probe, BLEIdentityRecoveryPolicy.probeConnectTimeout)
            centralManager.connect(peripheral, options: nil)
        }
        logger.notice("BLE identity probe of \(id.uuidString, privacy: .public) read uuid=\(reported ?? "none", privacy: .public)")
        return reported
    }

    func releaseProbe(_ id: UUID) {
        guard let probe = identityProbe, probe.peripheral.identifier == id else { return }
        identityProbe = nil
        finishProbe(probe, .failure(RinaTransportError.cancelled))
        probe.peripheral.delegate = nil
        cancelLink(probe.peripheral)
    }

    func peripheralIDsInUseElsewhere() -> Set<UUID> {
        var ids = Set<UUID>()
        for transport in Self.liveTransports.allObjects where transport !== self {
            let held = [transport.peripheralIdentifier, transport.connectingPeripheralID,
                        transport.connectedPeripheralID, transport.targetPeripheral?.identifier,
                        transport.identityProbe?.peripheral.identifier]
            ids.formUnion(held.compactMap { $0 })
        }
        return ids
    }

    private func armProbeTimeout(_ probe: IdentityProbe, _ timeout: Duration) {
        probe.timeoutTask?.cancel()
        probe.timeoutTask = Task { [weak self] in
            try? await Task.sleep(for: timeout)
            guard let self, !Task.isCancelled else { return }
            self.finishProbe(probe, .success(nil))
        }
    }

    /// Resumes the probe's waiter once; the link itself stays until released or adopted.
    private func finishProbe(_ probe: IdentityProbe, _ result: Result<String?, Error>) {
        probe.timeoutTask?.cancel()
        probe.timeoutTask = nil
        guard let continuation = probe.continuation else { return }
        probe.continuation = nil
        continuation.resume(with: result)
    }
}

/// The actual single-flight slot used by BLETransport.connect/disconnect.
/// An old attempt's deferred unwind cannot release a newer owner's token.
struct BLEConnectAttemptSlot {
    private(set) var inProgressAttempt: UUID?

    mutating func enter() -> UUID? {
        guard inProgressAttempt == nil else { return nil }
        let attempt = UUID()
        inProgressAttempt = attempt
        return attempt
    }

    mutating func exit(_ attempt: UUID) {
        if inProgressAttempt == attempt { inProgressAttempt = nil }
    }

    mutating func disconnect() {
        inProgressAttempt = nil
    }
}
