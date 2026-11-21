import Foundation
import XCTest
import RinaCore
@testable import RinaBoard

/// The Settings "config board" (settings revamp step 2b): Settings' own
/// choice of which board its per-board pages are about. It and the board the
/// other pages control never write to each other.
@MainActor
final class SettingsBoardStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""
    private var sessions: BoardSessionStore!
    private var boards: BoardStore!

    override func setUp() async throws {
        suite = "SettingsBoardStoreTests.\(UUID().uuidString)"
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        sessions = BoardSessionStore(scanner: ConfigBoardScanner(), makeBLETransport: { ConfigBoardBLE() })
        boards = BoardStore(defaults: defaults)
    }

    override func tearDown() async throws {
        sessions.sessions.forEach { $0.connection.disconnect() }
        defaults.removePersistentDomain(forName: suite)
    }

    private func makeStore() -> SettingsBoardStore {
        SettingsBoardStore(sessions: sessions, boardStore: boards, defaults: defaults)
    }

    /// A saved board with a connected session of its own.
    @discardableResult
    private func connectBoard(_ host: String, name: String) async -> (session: BoardSession, wire: ConfigBoardWire) {
        boards.upsert(KnownBoard(id: host, name: name, preferredTransport: "wifi", lastHost: host))
        let session = sessions.session(for: host, name: name)
        let wire = ConfigBoardWire(host: host)
        let connected = await session.connection.connect(using: wire)
        XCTAssertTrue(connected)
        return (session, wire)
    }

    // MARK: Settings → control

    func testChoosingAConfigBoardNeitherSelectsItNorSendsAnything() async throws {
        let a = await connectBoard("a.local", name: "A")
        let b = await connectBoard("b.local", name: "B")
        XCTAssertTrue(sessions.active === a.session)
        // What `select()` would cancel: the controlled board's running output.
        let lease = a.session.connection.output.begin(.manual)
        let sentA = a.wire.sendCount
        let sentB = b.wire.sendCount
        let store = makeStore()

        let boardB = try XCTUnwrap(store.boards.first { $0.id == "b.local" })
        store.choose(boardB)

        XCTAssertEqual(store.current?.id, "b.local")
        XCTAssertTrue(store.connection === b.session.connection)
        XCTAssertTrue(sessions.active === a.session, "choosing a config board changed the controlled board")
        XCTAssertTrue(a.session.connection.output.isCurrent(lease), "choosing a config board ended a running output")
        XCTAssertEqual(a.wire.sendCount, sentA, "choosing a config board wrote to the controlled board")
        XCTAssertEqual(b.wire.sendCount, sentB, "choosing a config board wrote to the chosen board")
        XCTAssertNil(defaults.string(forKey: BoardSelectionStore.targetGroupKey), "choosing a config board changed the scope")
        XCTAssertNil(defaults.data(forKey: BoardSelectionStore.selectionKey))
    }

    // MARK: Board page

    func testBoardPageRowsAreValuesWithTheCurrentOneChecked() async throws {
        let a = await connectBoard("a.local", name: "A")
        boards.upsert(KnownBoard(id: "b.local", name: "B", preferredTransport: "wifi", lastHost: "b.local"))
        let group = BoardGroupStore(defaults: defaults)
        let made = group.create(name: "Stage")
        try group.addMember(groupID: made.id, member: .init(physicalBoardID: "a.local", displayName: "A"))
        let store = makeStore()

        let rows = store.rowSnapshots(groups: group.groups)

        XCTAssertEqual(rows.map(\.id), ["a.local", "b.local"])
        XCTAssertEqual(rows.map(\.name), ["A", "B"])
        XCTAssertEqual(rows.map(\.link), [.online, .offline])
        XCTAssertEqual(rows.map(\.isCurrent), [true, false])
        XCTAssertEqual(rows[0].kind, a.session.connection.transportKind?.linkLabel)
        XCTAssertNil(rows[1].kind)
        XCTAssertNil(rows[1].group)
        XCTAssertTrue(rows[0].detail.contains(String(localized: "已连接")))
        XCTAssertTrue(rows[1].detail.contains(String(localized: "未连接")))
        // Equal values: the page can be rebuilt without redrawing unchanged rows.
        XCTAssertEqual(rows, store.rowSnapshots(groups: group.groups))
    }

    func testChoosingFromTheBoardPageChangesOnlyTheSettingsBoardAndSendsNothing() async throws {
        let a = await connectBoard("a.local", name: "A")
        let b = await connectBoard("b.local", name: "B")
        let store = makeStore()
        let sentA = a.wire.sendCount
        let sentB = b.wire.sendCount
        let target = BoardSelectionStore(groups: BoardGroupStore(defaults: defaults), sessions: sessions,
                                         boards: boards, defaults: defaults, lastBoardID: nil).target

        XCTAssertTrue(store.choose(id: "b.local"))

        XCTAssertEqual(store.rowSnapshots(groups: []).map(\.isCurrent), [false, true])
        XCTAssertTrue(sessions.active === a.session, "the control target moved")
        XCTAssertEqual(a.wire.sendCount, sentA)
        XCTAssertEqual(b.wire.sendCount, sentB)
        XCTAssertNil(defaults.string(forKey: BoardSelectionStore.targetGroupKey))
        XCTAssertEqual(BoardSelectionStore(groups: BoardGroupStore(defaults: defaults), sessions: sessions,
                                           boards: boards, defaults: defaults, lastBoardID: nil).target, target)
        XCTAssertFalse(store.choose(id: "gone.local"))
        XCTAssertEqual(store.current?.id, "b.local")
    }

    func testBoardPageFromAPageHeaderPushesOnTopOfIt() {
        let workspace = SettingsWorkspace(initialSelection: .board)
        XCTAssertEqual(workspace.stackPath, [.board])
        workspace.boardPickerOrigin = .board
        workspace.selection = .configBoard
        XCTAssertEqual(workspace.stackPath, [.board, .configBoard])
        workspace.setStackPath([.board])   // Back
        XCTAssertEqual(workspace.selection, .board)
        workspace.boardPickerOrigin = .board
        workspace.selection = .configBoard
        workspace.returnFromBoardPage()    // a board chosen
        XCTAssertEqual(workspace.stackPath, [.board])
        workspace.selection = .configBoard // from the category list
        XCTAssertEqual(workspace.stackPath, [.configBoard])
    }

    func testReturningFromTheBoardPageGoesBackToThePageThatOpenedIt() {
        let workspace = SettingsWorkspace(initialSelection: .board)
        workspace.boardPickerOrigin = .board
        workspace.selection = .configBoard
        XCTAssertEqual(workspace.boardPickerOrigin, .board)
        workspace.returnFromBoardPage()
        XCTAssertEqual(workspace.selection, .board)
        XCTAssertNil(workspace.boardPickerOrigin)

        workspace.selection = .configBoard   // opened from the category list
        workspace.returnFromBoardPage()
        XCTAssertNil(workspace.selection)
    }

    func testAnOfflineSavedBoardCanBeChosenWithoutMakingASession() throws {
        boards.upsert(KnownBoard(id: "a.local", name: "A", preferredTransport: "wifi", lastHost: "a.local"))
        boards.upsert(KnownBoard(id: "b.local", name: "B", preferredTransport: "wifi", lastHost: "b.local"))
        let placeholder = sessions.active
        let store = makeStore()

        store.choose(try XCTUnwrap(store.boards.last))

        XCTAssertEqual(store.current?.id, "b.local")
        XCTAssertNil(store.current?.session)
        // Its pages get an ordinary disconnected board, read-only as such.
        XCTAssertEqual(store.connection.connectionState, .disconnected)
        // Nothing claimed the app's empty first session.
        XCTAssertTrue(sessions.active === placeholder)
        XCTAssertNil(sessions.active.boardID)
        XCTAssertTrue(sessions.sessions.isEmpty)
    }

    func testConnectingFromSettingsLeavesTheControlledBoard() async throws {
        let a = await connectBoard("a.local", name: "A")
        let saved = KnownBoard(id: "b.local", name: "B", preferredTransport: "wifi", lastHost: "b.local")
        boards.upsert(saved)
        let wire = ConfigBoardWire(host: "b.local")

        await ConnectionViewModel(startBonjourBrowsing: false).connectSavedBoard(
            saved, sessions: sessions, boardStore: boards, selects: false,
            joinBoardHotspot: { _ in XCTFail("a Wi-Fi board joins no hotspot"); return "" },
            connectTransport: { target, _ in await target.connection.connect(using: wire) })

        let b = try XCTUnwrap(sessions.existingSession(for: "b.local"))
        XCTAssertEqual(b.connection.connectionState, .connected)
        XCTAssertTrue(sessions.active === a.session)
    }

    /// Settings never claims the app's empty first session either (owner:
    /// Settings manages links, the Control Center decides what is
    /// controlled), so the launch reconnect still gets its last-used board.
    func testConnectingFromSettingsLeavesTheEmptyFirstSessionUnclaimed() async throws {
        boards.upsert(KnownBoard(id: "a.local", name: "A", preferredTransport: "wifi", lastHost: "a.local"))
        let saved = KnownBoard(id: "b.local", name: "B", preferredTransport: "wifi", lastHost: "b.local")
        boards.upsert(saved)
        let placeholder = sessions.active
        let wire = ConfigBoardWire(host: "b.local")

        await ConnectionViewModel(startBonjourBrowsing: false).connectSavedBoard(
            saved, sessions: sessions, boardStore: boards, selects: false,
            joinBoardHotspot: { _ in XCTFail("a Wi-Fi board joins no hotspot"); return "" },
            connectTransport: { target, _ in await target.connection.connect(using: wire) })

        let b = try XCTUnwrap(sessions.existingSession(for: "b.local"))
        XCTAssertEqual(b.connection.connectionState, .connected)
        XCTAssertTrue(sessions.active === placeholder)
        XCTAssertNil(sessions.active.boardID)

        let reconnect = try XCTUnwrap(sessions.sessionForAutomaticReconnect(
            id: "a.local", name: "A", ifCurrent: placeholder, withBoardID: nil))
        XCTAssertTrue(sessions.active === reconnect)
        XCTAssertEqual(reconnect.boardID, "a.local")
        XCTAssertEqual(b.connection.connectionState, .connected)
    }

    // MARK: Control → Settings

    func testChangingTheControlledBoardLeavesTheConfigBoard() async throws {
        let a = await connectBoard("a.local", name: "A")
        let b = await connectBoard("b.local", name: "B")
        let store = makeStore()
        store.choose(try XCTUnwrap(store.boards.first { $0.id == "b.local" }))

        sessions.select(a.session)
        XCTAssertEqual(store.current?.id, "b.local")
        sessions.select(b.session)
        XCTAssertEqual(store.current?.id, "b.local")
        defaults.set(UUID().uuidString, forKey: BoardSelectionStore.targetGroupKey)
        XCTAssertEqual(store.current?.id, "b.local")
        XCTAssertEqual(defaults.string(forKey: SettingsBoardStore.defaultsKey), "b.local")
    }

    /// H1/H3 on the real selection store: the scope is a group, the config
    /// board is chosen, and neither moves the other.
    func testChoosingAConfigBoardLeavesARealScopeUntouchedAndTheScopeLeavesTheConfigBoard() async throws {
        let a = await connectBoard("a.local", name: "A")
        let b = await connectBoard("b.local", name: "B")
        let groups = BoardGroupStore(defaults: defaults)
        let selection = BoardSelectionStore(groups: groups, sessions: sessions, boards: boards,
                                            defaults: defaults, lastBoardID: nil)
        let group = groups.create(name: "组")
        try groups.addMember(groupID: group.id, member: .init(physicalBoardID: "a.local", displayName: "A"))
        try groups.addMember(groupID: group.id, member: .init(physicalBoardID: "b.local", displayName: "B"))
        selection.target = .group(group.id)
        let target = selection.target
        let stored = defaults.data(forKey: BoardSelectionStore.selectionKey)
        let storedGroup = defaults.string(forKey: BoardSelectionStore.targetGroupKey)
        XCTAssertNotNil(storedGroup)
        let store = makeStore()

        store.choose(try XCTUnwrap(store.boards.first { $0.id == "b.local" }))

        XCTAssertEqual(selection.target, target, "choosing a config board changed the scope")
        XCTAssertEqual(defaults.data(forKey: BoardSelectionStore.selectionKey), stored)
        XCTAssertEqual(defaults.string(forKey: BoardSelectionStore.targetGroupKey), storedGroup)
        XCTAssertTrue(sessions.active === a.session)

        // The other way round: the scope changes, the config board stays.
        selection.target = .single
        XCTAssertEqual(store.current?.id, "b.local")
        selection.target = .group(group.id)
        XCTAssertEqual(store.current?.id, "b.local")
        XCTAssertEqual(defaults.string(forKey: SettingsBoardStore.defaultsKey), "b.local")
        _ = b
    }

    func testFirstRunTakesTheControlledBoardOnceThenStopsFollowingIt() async {
        let a = await connectBoard("a.local", name: "A")
        let b = await connectBoard("b.local", name: "B")
        sessions.select(b.session)
        let store = makeStore()

        XCTAssertEqual(store.current?.id, "b.local")
        store.settle()
        XCTAssertEqual(defaults.string(forKey: SettingsBoardStore.defaultsKey), "b.local")

        sessions.select(a.session)
        XCTAssertEqual(store.current?.id, "b.local")
    }

    /// Settings can mount before the launch reconnect claims a session.
    func testFirstRunWaitsForTheLaunchReconnectBeforeStoringItsDefault() throws {
        boards.upsert(KnownBoard(id: "a.local", name: "A", preferredTransport: "wifi", lastHost: "a.local"))
        boards.upsert(KnownBoard(id: "b.local", name: "B", preferredTransport: "wifi", lastHost: "b.local"))
        let placeholder = sessions.active
        let store = makeStore()

        store.settle()
        XCTAssertEqual(store.current?.id, "a.local")
        XCTAssertNil(defaults.string(forKey: SettingsBoardStore.defaultsKey))

        let reconnect = try XCTUnwrap(sessions.sessionForAutomaticReconnect(
            id: "b.local", name: "B", ifCurrent: placeholder, withBoardID: nil))
        XCTAssertEqual(store.controlledBoardID, "b.local")
        store.settle()

        XCTAssertEqual(store.current?.id, "b.local")
        XCTAssertEqual(defaults.string(forKey: SettingsBoardStore.defaultsKey), "b.local")
        // Adopted once: it stops following the controlled board.
        sessions.select(sessions.backgroundSession(for: "a.local", name: "A"))
        XCTAssertFalse(sessions.active === reconnect)
        store.settle()
        XCTAssertEqual(store.current?.id, "b.local")
    }

    func testFirstRunWithNoControlledBoardTakesTheFirstKnownBoard() {
        boards.upsert(KnownBoard(id: "a.local", name: "A", preferredTransport: "wifi", lastHost: "a.local"))
        boards.upsert(KnownBoard(id: "b.local", name: "B", preferredTransport: "wifi", lastHost: "b.local"))
        XCTAssertEqual(makeStore().current?.id, "a.local")
    }

    // MARK: Lifetime of the choice

    func testTheChoiceIsRememberedAcrossLaunches() throws {
        boards.upsert(KnownBoard(id: "a.local", name: "A", preferredTransport: "wifi", lastHost: "a.local"))
        boards.upsert(KnownBoard(id: "b.local", name: "B", preferredTransport: "wifi", lastHost: "b.local"))
        let store = makeStore()
        store.choose(try XCTUnwrap(store.boards.last))

        XCTAssertEqual(SettingsBoardStore.defaultsKey, "settings.configBoard.v1")
        XCTAssertEqual(makeStore().current?.id, "b.local")
    }

    func testTheConfigBoardStaysWhenItGoesOffline() async throws {
        await connectBoard("a.local", name: "A")
        let b = await connectBoard("b.local", name: "B")
        let store = makeStore()
        store.choose(try XCTUnwrap(store.boards.first { $0.id == "b.local" }))

        b.session.connection.disconnect()
        store.settle()

        XCTAssertEqual(store.current?.id, "b.local")
        XCTAssertEqual(store.current?.isConnected, false)
        XCTAssertEqual(store.connected.map(\.id), ["a.local"])
        XCTAssertEqual(store.offline.map(\.id), ["b.local"])
    }

    func testAForgottenConfigBoardFallsBackToTheFirstKnownBoard() async throws {
        let a = await connectBoard("a.local", name: "A")
        await connectBoard("b.local", name: "B")
        await connectBoard("c.local", name: "C")
        let store = makeStore()
        store.choose(try XCTUnwrap(store.boards.first { $0.id == "c.local" }))
        // The controlled board is not what the fallback follows.
        sessions.select(try XCTUnwrap(sessions.existingSession(for: "b.local")))

        sessions.remove(id: "c.local")
        boards.remove(id: "c.local")
        store.settle()

        XCTAssertEqual(store.current?.id, "a.local")
        XCTAssertTrue(store.connection === a.session.connection)
        XCTAssertEqual(defaults.string(forKey: SettingsBoardStore.defaultsKey), "a.local")
    }

    func testNoKnownBoardMeansNoConfigBoard() {
        let store = makeStore()
        store.settle()
        XCTAssertNil(store.current)
        XCTAssertTrue(store.boards.isEmpty)
        XCTAssertEqual(store.connection.connectionState, .disconnected)
        XCTAssertNil(defaults.string(forKey: SettingsBoardStore.defaultsKey))
    }

    // MARK: The read-only "控制中" hint

    func testControlledHintFollowsTheControlTargetWithoutChangingIt() async throws {
        let a = await connectBoard("a.local", name: "A")
        await connectBoard("b.local", name: "B")
        let store = makeStore()
        let boardA = try XCTUnwrap(store.boards.first { $0.id == "a.local" })
        let boardB = try XCTUnwrap(store.boards.first { $0.id == "b.local" })

        XCTAssertTrue(store.isControlled(boardA, target: .single, groups: []))
        XCTAssertFalse(store.isControlled(boardB, target: .single, groups: []))

        let group = BoardGroup(name: "Stage", members: [
            .init(physicalBoardID: FakeBoardIdentity.uuid("x.local"), displayName: "X"),
            .init(physicalBoardID: FakeBoardIdentity.uuid("b.local"), displayName: "B"),
        ])
        XCTAssertEqual(boardB.slot(in: group), 1)
        XCTAssertNil(boardA.slot(in: group))
        XCTAssertTrue(store.isControlled(boardB, target: .group(group.id), groups: [group]))
        XCTAssertFalse(store.isControlled(boardA, target: .group(group.id), groups: [group]))
        XCTAssertTrue(sessions.active === a.session)
    }
}

// MARK: - Stand-ins (shared with `SettingsConnectionRowTests`)

@MainActor
final class ConfigBoardScanner: BoardScanning {
    private(set) var discoveredPeripherals: [DiscoveredPeripheral] = []
    private(set) var isScanning = false
    private(set) var scanDidTimeOut = false
    var lastError: String?
    func startScan() { isScanning = true }
    func stopScan() { isScanning = false }
}

@MainActor
final class ConfigBoardBLE: BLEConnecting {
    let kind: TransportKind = .bluetooth
    let preferredChunkBytes = 180
    var peripheralIdentifier: UUID?
    var identityRecovery: BLEIdentityRecovery?
    private(set) var connectingPeripheralID: UUID?
    private(set) var connectedPeripheralID: UUID?
    private(set) var connectedPeripheralName: String?
    private(set) var connectedRSSI: Int?
    private(set) var discoveredPeripherals: [DiscoveredPeripheral] = []
    private(set) var isScanning = false
    private(set) var scanDidTimeOut = false
    var lastError: String?

    func updateConnectedPeripheralName(_ name: String) { connectedPeripheralName = name }
    func startScan() { isScanning = true }
    func stopScan() { isScanning = false }
    func stateStream() -> AsyncStream<TransportState> { AsyncStream { _ in } }
    func incomingStream() -> AsyncStream<Data> { AsyncStream { _ in } }
    func connect() async throws {}
    func disconnect() {}
    func send(_ data: Data) async throws {}
}

/// A link that answers every request and counts every write.
@MainActor
final class ConfigBoardWire: RinaTransport {
    let kind: TransportKind
    let preferredChunkBytes = 512
    private let decoder = RinaLinkDecoder()
    private var stateContinuation: AsyncStream<TransportState>.Continuation?
    private var incomingContinuation: AsyncStream<Data>.Continuation?
    private(set) var sendCount = 0
    /// The uuid this fake board reports: one per host.
    let uuid: String

    init(host: String) {
        kind = .wifi(host: host, port: RinaLinkConstants.tcpPort)
        uuid = FakeBoardIdentity.uuid(host)
    }

    func stateStream() -> AsyncStream<TransportState> { AsyncStream { stateContinuation = $0 } }
    func incomingStream() -> AsyncStream<Data> { AsyncStream { incomingContinuation = $0 } }
    func connect() async throws { stateContinuation?.yield(.connected) }
    func disconnect() { stateContinuation?.yield(.disconnected) }

    func send(_ data: Data) async throws {
        sendCount += 1
        for request in decoder.feed(data) {
            let payload = FakeBoardIdentity.okReply(uuid: uuid)
            incomingContinuation?.yield(try! RinaLinkEncoder.encode(
                RinaLinkFrame(type: request.type | 0x80, seq: request.seq, flags: 0, payload: payload)
            ))
        }
    }
}
