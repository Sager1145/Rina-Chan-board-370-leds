import Foundation
import Network
import XCTest
import RinaCore
@testable import RinaBoard

@MainActor
final class SavedConnectionRecoveryTests: XCTestCase {
    func testLegacySavedBoardWithoutBonjourIdentityStillLoadsByHost() throws {
        let suiteName = "SavedConnectionRecoveryTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let legacy = [[
            "id": "192.168.1.42",
            "name": "璃奈板",
            "preferredTransport": "wifi",
            "lastHost": "192.168.1.42"
        ]]
        defaults.set(try JSONSerialization.data(withJSONObject: legacy),
                     forKey: "com.rinachan.board.knownBoards")

        let store = BoardStore(defaults: defaults)

        let board = try XCTUnwrap(store.boards.first)
        XCTAssertNil(board.bonjourService)
        XCTAssertEqual(board.connectionTarget, .host("192.168.1.42"))
    }

    func testBonjourIdentityWinsOverPreviouslyResolvedDHCPHost() {
        let identity = BonjourServiceIdentity(name: "Rina-1234", domain: "local.")
        let board = KnownBoard(id: identity.storageID, name: "璃奈板", preferredTransport: "wifi",
                               lastHost: "192.168.1.42", bonjourService: identity)

        XCTAssertEqual(board.connectionTarget, .bonjour(identity))
    }

    func testSavedBonjourIdentityRecreatesServiceEndpoint() {
        let browser = BonjourBrowser()
        let identity = BonjourServiceIdentity(name: "Rina-1234", type: "_rinalink._tcp",
                                               domain: "local.")

        let endpoint = browser.endpoint(for: identity)

        guard case let .service(name, type, domain, interface) = endpoint else {
            return XCTFail("Expected a Bonjour service endpoint")
        }
        XCTAssertEqual(name, identity.name)
        XCTAssertEqual(type, identity.type)
        XCTAssertEqual(domain, identity.domain)
        XCTAssertNil(interface)
    }

    func testHotspotRecordTargetsItsSavedGatewayElseTheFactoryAddressOfItsSSID() {
        var board = KnownBoard(id: "hotspot:RinaChanBoard-80B54EF48E09", name: "璃奈板", preferredTransport: "hotspot",
                               hotspotSSID: "RinaChanBoard-80B54EF48E09")
        XCTAssertEqual(board.connectionTarget, .boardHotspot(host: "10.244.142.9", ssid: "RinaChanBoard-80B54EF48E09"))
        board.hotspotIP = "10.20.30.40"
        XCTAssertEqual(board.connectionTarget, .boardHotspot(host: "10.20.30.40", ssid: "RinaChanBoard-80B54EF48E09"))
        // A renamed SSID has no factory address: only a saved gateway dials.
        board.hotspotSSID = "Stage"
        XCTAssertEqual(board.connectionTarget, .boardHotspot(host: "10.20.30.40", ssid: "Stage"))
        board.hotspotIP = nil
        XCTAssertNil(board.connectionTarget)
        // A hotspot record without an SSID has nothing to join.
        board.hotspotSSID = nil
        board.hotspotIP = "10.20.30.40"
        XCTAssertNil(board.connectionTarget)
    }

    func testVerifiedPhysicalIdentityRepairsDuplicateSavedCarriersAndRetainsBLEAddress() {
        let store = makeStore()
        defer { clear(store.defaultsSuiteName) }
        let ssid = "RinaChanBoard-80B54EF48E09"
        let bleID = "6F2161EE-AFE4-5C51-758C-B358FA08DDDE"
        let uuid = FakeBoardIdentity.uuid("80B54EF48E09")
        let sibling = KnownBoard(id: KnownBoard.hotspotStorageID(ssid: "RinaChanBoard-80B54EF74801"),
            name: "B", preferredTransport: "hotspot", hotspotSSID: "RinaChanBoard-80B54EF74801",
            physicalBoardID: FakeBoardIdentity.uuid("80B54EF74801"))
        // AP saved before BLE; repair must not depend on record order or
        // merge a sibling sharing the same address.
        store.value.upsert(KnownBoard(id: KnownBoard.hotspotStorageID(ssid: ssid), name: "A",
            preferredTransport: "hotspot", hotspotSSID: ssid, physicalBoardID: uuid))
        store.value.upsert(KnownBoard(id: bleID, name: "A"))
        store.value.upsert(sibling)
        store.value.upsert(KnownBoard(id: bleID, name: "A", preferredTransport: "hotspot",
            hotspotSSID: ssid, physicalBoardID: uuid))
        XCTAssertEqual(store.value.boards.count, 2)
        XCTAssertTrue(store.value.boards.contains(sibling))
        XCTAssertEqual(store.value.boards.first { $0.id == bleID }?.hotspotSSID, ssid)
        store.value.upsert(KnownBoard(id: bleID, name: "A", preferredTransport: "bluetooth",
            physicalBoardID: uuid))
        let saved = BoardStore(defaults: UserDefaults(suiteName: store.defaultsSuiteName)!).boards.first { $0.id == bleID }
        XCTAssertEqual(saved?.hotspotSSID, ssid)
        XCTAssertEqual(saved?.connectionTarget, .bluetooth(UUID(uuidString: bleID)!))
    }

    func testConnectSavedBoardPassesSavedHotspotSSIDToJoinBoardHotspot() async {
        let store = makeStore()
        defer { clear(store.defaultsSuiteName) }
        let ssid = "RinaChanBoard-AAAAAAAAAAAA"
        let board = KnownBoard(id: KnownBoard.hotspotStorageID(ssid: ssid), name: "璃奈板",
                               preferredTransport: "hotspot", hotspotSSID: ssid)
        store.value.upsert(board)
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let connection = BoardConnection()
        let ble = BLETransport()
        var joinedSSID: String?

        await model.connectSavedBoard(
            board,
            ble: ble,
            connection: connection,
            boardStore: store.value,
            joinBoardHotspot: { ssid in joinedSSID = ssid; return ssid },
            connectTransport: { _ in false }
        )

        XCTAssertEqual(joinedSSID, ssid)
    }

    /// `connection.expectedHotspotSSID` (the session's hotspot alias) must
    /// already reflect the SSID this join just landed the phone on when the
    /// TCP link comes up, not a value set only after `connectTransport`
    /// returns.
    func testConnectSavedBoardHotspotSetsExpectedHotspotSSIDBeforeConnectTransport() async {
        let store = makeStore()
        defer { clear(store.defaultsSuiteName) }
        let ssid = "RinaChanBoard-AAAAAAAAAAAA"
        let board = KnownBoard(id: KnownBoard.hotspotStorageID(ssid: ssid), name: "璃奈板",
                               preferredTransport: "hotspot", hotspotSSID: ssid)
        store.value.upsert(board)
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let connection = BoardConnection()
        let ble = BLETransport()
        var expectedAtConnectTime: String?

        await model.connectSavedBoard(
            board,
            ble: ble,
            connection: connection,
            boardStore: store.value,
            joinBoardHotspot: { _ in ssid },
            connectTransport: { _ in
                expectedAtConnectTime = connection.expectedHotspotSSID
                return false
            }
        )

        XCTAssertEqual(expectedAtConnectTime, ssid)
    }

    func testSavedBoardHotspotJoinsBeforeOpeningTCP() async {
        let store = makeStore()
        defer { clear(store.defaultsSuiteName) }
        let board = KnownBoard(id: "hotspot:RinaChanBoard-AAAAAAAAAAAA", name: "璃奈板",
                               preferredTransport: "hotspot", hotspotSSID: "RinaChanBoard-AAAAAAAAAAAA")
        store.value.upsert(board)
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let connection = BoardConnection()
        let ble = BLETransport()
        var events: [String] = []

        await model.connectSavedBoard(
            board,
            ble: ble,
            connection: connection,
            boardStore: store.value,
            joinBoardHotspot: { _ in events.append("join"); return "RinaChanBoard-AAAAAAAAAAAA" },
            connectTransport: { transport in
                events.append("connect")
                XCTAssertEqual(transport.kind, .hotspot)
                return false
            }
        )

        XCTAssertEqual(events, ["join", "connect"])
        XCTAssertNil(model.lastErrorMessage)
    }

    func testConnectingSavedHotspotBoardDisconnectsOtherHotspotSessionsBeforeJoining() async {
        let store = makeStore()
        defer { clear(store.defaultsSuiteName) }
        let ssid = "RinaChanBoard-BBBBBBBBBBBB"
        let board = KnownBoard(id: KnownBoard.hotspotStorageID(ssid: ssid), name: "璃奈板 B",
                               preferredTransport: "hotspot", hotspotSSID: ssid)
        store.value.upsert(board)
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let connection = BoardConnection()
        let ble = BLETransport()
        var events: [String] = []

        // Simulates board A's session still being on its own hotspot when
        // the user connects saved board B: the caller-supplied closure must
        // run, and must run before the join moves the phone's Wi-Fi.
        await model.connectSavedBoard(
            board,
            ble: ble,
            connection: connection,
            boardStore: store.value,
            joinBoardHotspot: { _ in events.append("join"); return ssid },
            connectTransport: { _ in events.append("connect"); return false },
            disconnectOtherHotspotSessions: { events.append("disconnectOtherSessionA") }
        )

        XCTAssertEqual(events, ["disconnectOtherSessionA", "join", "connect"])
    }

    func testForgettingHotspotWhileJoinIsInflightPreventsTCPAndResave() async throws {
        let store = makeStore()
        defer { clear(store.defaultsSuiteName) }
        let board = KnownBoard(id: "hotspot:RinaChanBoard-AAAAAAAAAAAA", name: "璃奈板",
                               preferredTransport: "hotspot", hotspotSSID: "RinaChanBoard-AAAAAAAAAAAA")
        store.value.upsert(board)
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let connection = BoardConnection()
        let ble = BLETransport()
        var joinContinuation: CheckedContinuation<Void, Never>?
        var didTryTCP = false

        let reconnect = Task { @MainActor in
            await model.connectSavedBoard(
                board,
                ble: ble,
                connection: connection,
                boardStore: store.value,
                joinBoardHotspot: { _ in
                    await withCheckedContinuation { joinContinuation = $0 }
                    throw SavedConnectionTestError.associationFailed
                },
                connectTransport: { _ in
                    didTryTCP = true
                    return true
                }
            )
        }
        await waitUntilTrue("Reconnect never reached the join step") { joinContinuation != nil }
        XCTAssertNotNil(joinContinuation)

        model.forgetBoard(board, ble: ble, connection: connection, boardStore: store.value)
        joinContinuation?.resume()
        await reconnect.value

        XCTAssertFalse(didTryTCP)
        XCTAssertTrue(store.value.boards.isEmpty)
        XCTAssertNil(model.connectingSavedBoardID)
        XCTAssertNil(model.lastErrorMessage)
    }

    func testSavedBoardWithoutAddressPublishesVisibleError() async {
        let store = makeStore()
        defer { clear(store.defaultsSuiteName) }
        let board = KnownBoard(id: "unsupported", name: "璃奈板", preferredTransport: "satellite")
        store.value.upsert(board)
        let model = ConnectionViewModel(startBonjourBrowsing: false)

        await model.connectSavedBoard(board, ble: BLETransport(), connection: BoardConnection(),
                                      boardStore: store.value)

        XCTAssertNotNil(model.lastErrorMessage)
    }

    func testSupersededSavedReconnectWithoutTransportErrorStaysQuiet() async {
        let store = makeStore()
        defer { clear(store.defaultsSuiteName) }
        let board = KnownBoard(id: "192.168.1.42", name: "璃奈板", preferredTransport: "wifi",
                               lastHost: "192.168.1.42")
        store.value.upsert(board)
        let model = ConnectionViewModel(startBonjourBrowsing: false)

        await model.connectSavedBoard(
            board,
            ble: BLETransport(),
            connection: BoardConnection(),
            boardStore: store.value,
            joinBoardHotspot: { _ in "" },
            connectTransport: { _ in false }
        )

        XCTAssertNil(model.lastErrorMessage)
    }

    func testSavedBLEReconnectUsesInjectedConnectionOperation() async throws {
        let store = makeStore()
        defer { clear(store.defaultsSuiteName) }
        let identifier = UUID()
        let board = KnownBoard(id: identifier.uuidString, name: "璃奈板",
                               preferredTransport: "bluetooth")
        store.value.upsert(board)
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let ble = BLETransport()
        var receivedTransport: RinaTransport?

        await model.connectSavedBoard(
            board,
            ble: ble,
            connection: BoardConnection(),
            boardStore: store.value,
            joinBoardHotspot: { _ in "" },
            connectTransport: { transport in
                receivedTransport = transport
                return false
            }
        )

        XCTAssertTrue(receivedTransport === ble)
        XCTAssertEqual(ble.peripheralIdentifier, identifier)
    }

    func testForgettingSavedBLEWhileConnectIsInflightDoesNotRestoreItOrShowError() async {
        let store = makeStore()
        defer { clear(store.defaultsSuiteName) }
        let identifier = UUID()
        let board = KnownBoard(id: identifier.uuidString, name: "璃奈板",
                               preferredTransport: "bluetooth")
        store.value.upsert(board)
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let connection = BoardConnection()
        let ble = BLETransport()
        var connectContinuation: CheckedContinuation<Bool, Never>?

        let reconnect = Task { @MainActor in
            await model.connectBLE(
                DiscoveredPeripheral(id: identifier, advertisedName: "璃奈板", rssi: -50),
                ble: ble,
                connection: connection,
                boardStore: store.value,
                connectTransport: { _ in
                    await withCheckedContinuation { connectContinuation = $0 }
                }
            )
        }
        await waitUntilTrue("Reconnect never reached the transport connect step") {
            connectContinuation != nil
        }
        XCTAssertNotNil(connectContinuation)

        model.forgetBoard(board, ble: ble, connection: connection, boardStore: store.value)
        connectContinuation?.resume(returning: false)
        await reconnect.value

        XCTAssertTrue(store.value.boards.isEmpty)
        XCTAssertNil(model.lastErrorMessage)
        XCTAssertFalse(model.isConnectingBLE)
    }

    /// The single re-key step: the first time a saved address reports a UUID
    /// while its record still holds a pre-UUID id, the store reports
    /// `(old, uuid)` once; groups wired to it re-key their members. Another
    /// record's pre-UUID id is untouched.
    func testFirstUUIDConnectOfASavedAddressRekeysGroupMembersExactlyOnce() throws {
        let store = makeStore()
        defer { clear(store.defaultsSuiteName) }
        let groups = BoardGroupStore(defaults: UserDefaults(suiteName: store.defaultsSuiteName)!)
        var rekeys: [[String]] = []
        store.value.onIdentityRekey = { old, uuid in
            rekeys.append([old, uuid])
            groups.rekeyMembers(from: old, to: uuid)
        }
        let group = groups.create(name: "舞台")
        try groups.addMember(groupID: group.id, member: .init(physicalBoardID: "80B54EF74801", displayName: "A"))
        try groups.addMember(groupID: group.id, member: .init(physicalBoardID: "80B54EF48E09", displayName: "B"))
        store.value.upsert(KnownBoard(id: "ble-a", name: "A", physicalBoardID: "80B54EF74801"))
        store.value.upsert(KnownBoard(id: "ble-b", name: "B", physicalBoardID: "80B54EF48E09"))
        XCTAssertTrue(rekeys.isEmpty)

        let uuid = "5C56F1C7-F2FA-52E4-B174-EEAE7FAF4069"
        store.value.upsert(KnownBoard(id: "ble-a", name: "A", physicalBoardID: uuid))
        store.value.upsert(KnownBoard(id: "ble-a", name: "A", physicalBoardID: uuid))

        XCTAssertEqual(rekeys, [["80B54EF74801", uuid]])
        XCTAssertEqual(groups.groups[0].members.map(\.physicalBoardID), [uuid, "80B54EF48E09"])
        XCTAssertEqual(store.value.boards.first { $0.id == "ble-a" }?.physicalBoardID, uuid)
        XCTAssertEqual(store.value.boards.first { $0.id == "ble-b" }?.physicalBoardID, "80B54EF48E09")
    }

    /// Only a pre-UUID id is re-keyed: a record that held a UUID or no id at
    /// all never reports a re-key.
    func testRecordThatAlreadyHoldsAUUIDNeverReportsARekey() {
        let store = makeStore()
        defer { clear(store.defaultsSuiteName) }
        var rekeys = 0
        store.value.onIdentityRekey = { _, _ in rekeys += 1 }
        store.value.upsert(KnownBoard(id: "ble-a", name: "A", physicalBoardID: "5C56F1C7-F2FA-52E4-B174-EEAE7FAF4069"))
        store.value.upsert(KnownBoard(id: "ble-a", name: "A", physicalBoardID: "BD22B5CE-6CCD-5BE6-9A7F-9AFEFD322F78"))
        store.value.upsert(KnownBoard(id: "ble-n", name: "N"))
        store.value.upsert(KnownBoard(id: "ble-n", name: "N", physicalBoardID: "BD22B5CE-6CCD-5BE6-9A7F-9AFEFD322F79"))
        XCTAssertEqual(rekeys, 0)
    }

    private func makeStore() -> (value: BoardStore, defaultsSuiteName: String) {
        let suiteName = "SavedConnectionRecoveryTests.\(UUID().uuidString)"
        return (BoardStore(defaults: UserDefaults(suiteName: suiteName)!), suiteName)
    }

    private func clear(_ suiteName: String) {
        UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
    }
}

private enum SavedConnectionTestError: Error {
    case associationFailed
}
