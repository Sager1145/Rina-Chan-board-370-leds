import Foundation
import XCTest
import RinaCore
@testable import RinaBoard

@MainActor
final class BoardSessionStoreTests: XCTestCase {
    func testLegacySavedBLEHandshakeConsolidatesPreviouslyKnownAPSession() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let ssid = "RinaChanBoard-80B54EF48E09"
        let apID = KnownBoard.hotspotStorageID(ssid: ssid)
        let ap = store.session(for: apID, name: "A AP")
        let apWire = SessionTransport(kind: .hotspot)
        apWire.hotspotBoardID = "80B54EF48E09"
        ap.connection.expectedHotspotSSID = ssid
        _ = await ap.connection.connect(using: apWire)
        let sibling = store.session(for: UUID().uuidString, name: "B")
        let siblingWire = SessionTransport(kind: .bluetooth)
        siblingWire.hotspotBoardID = "80B54EF74801"
        _ = await sibling.connection.connect(using: siblingWire)
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        let suite = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let boards = BoardStore(defaults: defaults)
        boards.upsert(KnownBoard(id: apID, name: "A AP", preferredTransport: "hotspot",
            lastHost: RinaLinkConstants.apIP, hotspotSSID: ssid))
        let bleBoard = KnownBoard(id: UUID().uuidString, name: "A BLE")
        boards.upsert(bleBoard)
        let bleWire = SessionTransport(kind: .bluetooth)
        bleWire.hotspotBoardID = "80B54EF48E09"
        await ConnectionViewModel(startBonjourBrowsing: false).connectSavedBoard(
            bleBoard, sessions: store, boardStore: boards,
            joinBoardHotspot: { _ in XCTFail("BLE must not join AP"); return ssid },
            connectTransport: { target, _ in await target.connection.connect(using: bleWire) })
        let retained = try XCTUnwrap(store.existingSession(for: bleBoard.id))
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertTrue(store.active === retained)
        XCTAssertTrue(store.existingSession(for: apID) === retained)
        XCTAssertFalse(store.sessions.contains { $0 === ap })
        XCTAssertEqual(ap.connection.connectionState, .disconnected)
        XCTAssertEqual(apWire.disconnectCount, 1)
        XCTAssertEqual(retained.connection.transportKind, .bluetooth)
        XCTAssertEqual(siblingWire.disconnectCount, 0)
        XCTAssertEqual(boards.boards.count, 1)
        XCTAssertEqual(boards.boards.first?.id, bleBoard.id)
        XCTAssertEqual(boards.boards.first?.hotspotSSID, ssid)
        XCTAssertEqual(boards.boards.first?.preferredTransport, "bluetooth")
    }

    func testDirectHotspotJoinSwitchesSamePhysicalBLEBoardAndKeepsSibling() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let bleID = "6F2161EE-AFE4-5C51-758C-B358FA08DDDE"
        let ssid = "RinaChanBoard-80B54EF48E09"
        let board = store.session(for: bleID, name: "A")
        board.bleTransport.peripheralIdentifier = UUID(uuidString: bleID)
        let sibling = store.session(for: UUID().uuidString, name: "B")
        let ble = SessionTransport(kind: .bluetooth)
        ble.hotspotBoardID = "80B54EF48E09"
        let siblingWire = SessionTransport(kind: .bluetooth)
        siblingWire.hotspotBoardID = "80B54EF74801"
        _ = await board.connection.connect(using: ble)
        _ = await sibling.connection.connect(using: siblingWire)
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        let suite = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let boards = BoardStore(defaults: defaults)
        boards.upsert(KnownBoard(id: bleID, name: "A"))
        let tcp = SessionTransport(kind: .hotspot)
        tcp.hotspotBoardID = "80B54EF48E09"
        await ConnectionViewModel(startBonjourBrowsing: false).connectHotspot(
            sessions: store, boardStore: boards, joinBoardHotspot: { ssid },
            connectTransport: { target, _ in
                XCTAssertTrue(target === board)
                return await target.connection.connect(using: tcp,
                    expectedBoardIdentity: target.connection.lastKnownBoardIdentity)
            }
        )
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertTrue(store.active === board)
        XCTAssertTrue(store.existingSession(for: KnownBoard.hotspotStorageID(ssid: ssid)) === board)
        XCTAssertTrue(store.existingSession(for: bleID) === board)
        XCTAssertEqual(board.connection.transportKind, .hotspot)
        XCTAssertEqual(ble.disconnectCount, 1)
        XCTAssertEqual(siblingWire.disconnectCount, 0)
        XCTAssertEqual(sibling.connection.connectionState, .connected)
        XCTAssertEqual(boards.boards.count, 1)
        let saved = try XCTUnwrap(BoardStore(defaults: defaults).boards.first)
        XCTAssertEqual(saved.id, bleID)
        XCTAssertEqual(saved.hotspotSSID, ssid)
        XCTAssertEqual(saved.connectionTarget, .boardHotspot(host: "10.244.142.9", ssid: ssid))
        var bluetooth = saved
        bluetooth.preferredTransport = "bluetooth"
        XCTAssertEqual(bluetooth.connectionTarget, .bluetooth(try XCTUnwrap(UUID(uuidString: bleID))))
        XCTAssertEqual(saved.physicalBoardID, "80B54EF48E09")
    }

    func testFailedSameBoardHotspotHandshakeKeepsSavedIdentityAndSibling() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let bleID = UUID().uuidString
        let board = store.session(for: bleID, name: "A")
        let sibling = store.session(for: UUID().uuidString, name: "B")
        let ble = SessionTransport(kind: .bluetooth)
        ble.hotspotBoardID = "AAAAAAAAAAAA"
        let other = SessionTransport(kind: .bluetooth)
        other.hotspotBoardID = "BBBBBBBBBBBB"
        _ = await board.connection.connect(using: ble)
        _ = await sibling.connection.connect(using: other)
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        let suite = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let boards = BoardStore(defaults: defaults)
        let saved = KnownBoard(id: bleID, name: "A")
        boards.upsert(saved)
        let wrongTCP = SessionTransport(kind: .hotspot)
        wrongTCP.hotspotBoardID = "BBBBBBBBBBBB"
        let ssid = "RinaChanBoard-AAAAAAAAAAAA"
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        await model.connectHotspot(sessions: store, boardStore: boards,
            joinBoardHotspot: { ssid }, connectTransport: { target, _ in
                XCTAssertTrue(target === board)
                return await target.connection.connect(using: wrongTCP,
                    expectedBoardIdentity: target.connection.lastKnownBoardIdentity)
            })
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(board.connection.lastKnownBoardIdentity, "AAAAAAAAAAAA")
        XCTAssertNil(board.connection.boardIdentity)
        XCTAssertFalse(board.knownIdentifiers.contains(KnownBoard.hotspotStorageID(ssid: ssid)))
        XCTAssertEqual(boards.boards, [saved])
        XCTAssertEqual(other.disconnectCount, 0)
        XCTAssertEqual(sibling.connection.connectionState, .connected)
        if case .failed = model.directAPStage {} else { XCTFail("wrong board must fail the AP join") }
    }

    func testColdDirectHotspotJoinUsesPersistedBLESlotAndBothCarrierAddresses() async throws {
        let suite = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let bleID = UUID().uuidString
        let ssid = "RinaChanBoard-80B54EF48E09"
        BoardStore(defaults: defaults).upsert(KnownBoard(id: bleID, name: "A",
            preferredTransport: "bluetooth", lastHost: RinaLinkConstants.apIP,
            hotspotSSID: ssid, physicalBoardID: "80B54EF48E09"))
        let boards = BoardStore(defaults: defaults)
        let sessions = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let tcp = SessionTransport(kind: .hotspot)
        tcp.hotspotBoardID = "80B54EF48E09"
        defer { sessions.sessions.forEach { $0.connection.disconnect() } }
        await ConnectionViewModel(startBonjourBrowsing: false).connectHotspot(
            sessions: sessions, boardStore: boards, joinBoardHotspot: { ssid },
            connectTransport: { target, _ in
                XCTAssertEqual(target.boardID, bleID)
                return await target.connection.connect(using: tcp, expectedBoardIdentity: "80B54EF48E09")
            })
        XCTAssertEqual(sessions.sessions.count, 1)
        XCTAssertTrue(sessions.existingSession(for: bleID) === sessions.active)
        XCTAssertTrue(sessions.existingSession(for: KnownBoard.hotspotStorageID(ssid: ssid)) === sessions.active)
        XCTAssertEqual(boards.boards.count, 1)
        XCTAssertEqual(boards.boards.first?.id, bleID)
        XCTAssertEqual(boards.boards.first?.hotspotSSID, ssid)
    }

    /// Adding a board from Settings never moves the scope: with a single
    /// board in scope, `sessions.active` is that board.
    func testAddingABoardByHotspotWithoutSelectingLeavesTheShownBoard() async throws {
        let suite = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let boards = BoardStore(defaults: defaults)
        let sessions = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let shown = sessions.session(for: UUID().uuidString, name: "A")
        let shownWire = SessionTransport(kind: .bluetooth)
        shownWire.hotspotBoardID = "AAAAAAAAAAAA"
        _ = await shown.connection.connect(using: shownWire)
        defer { sessions.sessions.forEach { $0.connection.disconnect() } }
        let ssid = "RinaChanBoard-BBBBBBBBBBBB"
        let tcp = SessionTransport(kind: .hotspot)
        tcp.hotspotBoardID = "BBBBBBBBBBBB"
        await ConnectionViewModel(startBonjourBrowsing: false).connectHotspot(
            sessions: sessions, boardStore: boards, selects: false, joinBoardHotspot: { ssid },
            connectTransport: { target, _ in
                XCTAssertFalse(target === shown)
                return await target.connection.connect(using: tcp, expectedBoardIdentity: "BBBBBBBBBBBB")
            })
        XCTAssertEqual(sessions.sessions.count, 2)
        XCTAssertTrue(sessions.active === shown, "adding a board changed the shown board")
        XCTAssertEqual(boards.boards.count, 1)
    }

    func testSavedBoardSwitchReusesOnlineSessionWithoutConnectingAgain() async throws {
        let store = BoardSessionStore()
        let firstID = UUID().uuidString
        let secondID = UUID().uuidString
        let first = store.session(for: firstID, name: "A")
        let second = store.session(for: secondID, name: "B")
        let firstTransport = SessionTransport(kind: .bluetooth)
        let secondTransport = SessionTransport(kind: .bluetooth)
        defer {
            first.connection.disconnect()
            second.connection.disconnect()
        }
        _ = await first.connection.connect(using: firstTransport)
        _ = await second.connection.connect(using: secondTransport)
        store.select(second)
        let firstCommands = firstTransport.commandCount
        let secondCommands = secondTransport.commandCount
        let suiteName = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let boards = BoardStore(defaults: defaults)
        let board = KnownBoard(id: firstID, name: "A")
        boards.upsert(board)
        let model = ConnectionViewModel()

        await model.connectSavedBoard(
            board, sessions: store, boardStore: boards,
            joinBoardHotspot: { _ in XCTFail("Online BLE must not join Wi-Fi"); return "" },
            connectTransport: { _, _ in XCTFail("Online board must not reconnect"); return false }
        )

        XCTAssertTrue(store.active === first)
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(store.sessions.filter { $0.connection.connectionState == .connected }.count, 2)
        XCTAssertEqual(first.boardID, firstID)
        XCTAssertEqual(second.boardID, secondID)
        XCTAssertEqual(firstTransport.disconnectCount, 0)
        XCTAssertEqual(secondTransport.disconnectCount, 0)
        XCTAssertEqual(firstTransport.commandCount, firstCommands)
        XCTAssertEqual(secondTransport.commandCount, secondCommands)
        _ = try await store.active.connection.command(.button(button: "B1"))
        XCTAssertEqual(firstTransport.commandCount, firstCommands + 1)
        XCTAssertEqual(secondTransport.commandCount, secondCommands)
    }

    func testSavedBoardSwitchKeepsIdentitiesForReselectAndForget() async throws {
        let store = BoardSessionStore()
        let oldID = UUID().uuidString
        let newID = UUID().uuidString
        let old = store.session(for: oldID, name: "Old")
        let oldTransport = SessionTransport(kind: .bluetooth)
        let newTransport = SessionTransport(kind: .bluetooth)
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        _ = await old.connection.connect(using: oldTransport)
        let suiteName = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let boards = BoardStore(defaults: defaults)
        let oldBoard = KnownBoard(id: oldID, name: "Old")
        let newBoard = KnownBoard(id: newID, name: "New")
        boards.upsert(oldBoard)
        boards.upsert(newBoard)
        let model = ConnectionViewModel()
        var connectionAttempts = 0

        await model.connectSavedBoard(
            newBoard, sessions: store, boardStore: boards,
            joinBoardHotspot: { _ in XCTFail("BLE must not join Wi-Fi"); return "" },
            connectTransport: { target, transport in
                connectionAttempts += 1
                XCTAssertFalse(target === old)
                XCTAssertTrue(transport === target.bleTransport)
                XCTAssertEqual(target.bleTransport.peripheralIdentifier?.uuidString, newID)
                return await target.connection.connect(using: newTransport)
            }
        )

        let new = try XCTUnwrap(store.existingSession(for: newID))
        XCTAssertTrue(store.active === new)
        XCTAssertEqual(connectionAttempts, 1)
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertTrue(store.existingSession(for: oldID) === old)
        XCTAssertEqual(old.boardID, oldID)
        XCTAssertEqual(new.boardID, newID)
        XCTAssertEqual(oldTransport.disconnectCount, 0)
        await model.connectSavedBoard(oldBoard, sessions: store, boardStore: boards)
        XCTAssertTrue(store.active === old)
        await model.connectSavedBoard(newBoard, sessions: store, boardStore: boards)
        XCTAssertTrue(store.active === new)

        store.remove(id: oldID)
        boards.remove(id: oldID)
        XCTAssertEqual(old.connection.connectionState, .disconnected)
        XCTAssertEqual(new.connection.connectionState, .connected)
        XCTAssertEqual(newTransport.disconnectCount, 0)
        XCTAssertTrue(store.active === new)
        XCTAssertNil(store.existingSession(for: oldID))
    }

    func testSavedHotspotSwitchReusesDirectJoinSessionBySSID() async throws {
        let store = BoardSessionStore()
        let direct = store.session(for: RinaLinkConstants.apIP, name: "Direct hotspot")
        let transport = SessionTransport(kind: .hotspot)
        transport.hotspotBoardID = "AABBCCDDEEFF"
        defer { direct.connection.disconnect() }
        let ssid = "RinaChanBoard-AABBCCDDEEFF"
        direct.connection.expectedHotspotSSID = ssid
        let connected = await direct.connection.connect(using: transport)
        XCTAssertTrue(connected)
        let other = store.session(for: UUID().uuidString, name: "BLE")
        store.select(other)
        let suiteName = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let boards = BoardStore(defaults: defaults)
        let board = KnownBoard(id: KnownBoard.hotspotStorageID(ssid: ssid), name: "Hotspot",
                               preferredTransport: "hotspot", lastHost: RinaLinkConstants.apIP,
                               hotspotSSID: ssid)
        boards.upsert(board)

        await ConnectionViewModel().connectSavedBoard(
            board, sessions: store, boardStore: boards,
            joinBoardHotspot: { _ in XCTFail("Connected hotspot must not rejoin"); return ssid },
            connectTransport: { _, _ in XCTFail("Connected hotspot must not reconnect"); return false }
        )

        XCTAssertTrue(store.active === direct)
        XCTAssertTrue(store.existingSession(for: board.id) === direct)
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(transport.disconnectCount, 0)
        XCTAssertNil(store.existingSession(for: KnownBoard.hotspotStorageID(ssid: "RinaChanBoard-112233445566")))
    }

    func testDirectHotspotJoinOnOtherBoardDoesNotRepointOfflineSession() async throws {
        let store = BoardSessionStore()
        let ssidA = "RinaChanBoard-AAAAAAAAAAAA"
        let ssidB = "RinaChanBoard-BBBBBBBBBBBB"
        let idA = KnownBoard.hotspotStorageID(ssid: ssidA)
        let idB = KnownBoard.hotspotStorageID(ssid: ssidB)
        let sessionA = store.session(for: idA, name: "A")
        let transportA = SessionTransport(kind: .hotspot)
        transportA.hotspotBoardID = "AAAAAAAAAAAA"
        sessionA.connection.expectedHotspotSSID = ssidA
        let connectedA = await sessionA.connection.connect(using: transportA)
        XCTAssertTrue(connectedA)
        sessionA.connection.disconnect()
        XCTAssertEqual(sessionA.connection.transportKind, .hotspot)
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        let suiteName = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let boards = BoardStore(defaults: defaults)
        boards.upsert(KnownBoard(id: idA, name: "A", preferredTransport: "hotspot",
                                 lastHost: RinaLinkConstants.apIP, hotspotSSID: ssidA))
        let transportB = SessionTransport(kind: .hotspot)
        transportB.hotspotBoardID = "BBBBBBBBBBBB"
        let model = ConnectionViewModel()

        await model.connectHotspot(
            sessions: store, boardStore: boards,
            joinBoardHotspot: { ssidB },
            connectTransport: { target, _ in
                XCTAssertFalse(target === sessionA)
                return await target.connection.connect(using: transportB)
            }
        )

        let sessionB = try XCTUnwrap(store.existingSession(for: idB))
        XCTAssertFalse(sessionB === sessionA)
        XCTAssertTrue(store.active === sessionB)
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(sessionB.connection.connectionState, .connected)
        XCTAssertEqual(sessionB.boardID, idB)
        XCTAssertEqual(sessionA.boardID, idA)
        XCTAssertEqual(sessionA.name, "A")
        XCTAssertEqual(sessionA.connection.connectionState, .disconnected)
        XCTAssertEqual(sessionA.connection.expectedHotspotSSID, ssidA)
        // Lookup is first-match and A comes first, so these also prove A did
        // not pick up B's SSID alias (and B has no alias of A, checked below).
        XCTAssertTrue(store.existingSession(for: idA) === sessionA)
        XCTAssertTrue(boards.boards.contains { $0.id == idB })

        store.remove(id: idA)
        boards.remove(id: idA)
        XCTAssertNil(store.existingSession(for: idA))
        XCTAssertTrue(store.existingSession(for: idB) === sessionB)
        XCTAssertTrue(store.active === sessionB)
        XCTAssertEqual(sessionB.connection.connectionState, .connected)
        XCTAssertEqual(transportB.disconnectCount, 0)
    }

    func testDirectHotspotJoinDoesNotConsumeActiveBLEBoardSession() async throws {
        let store = BoardSessionStore()
        let bleID = UUID().uuidString
        let bleSession = store.session(for: bleID, name: "BLE board A")
        let bleTransport = SessionTransport(kind: .bluetooth)
        let bleConnected = await bleSession.connection.connect(using: bleTransport)
        XCTAssertTrue(bleConnected)
        store.select(bleSession)
        defer { store.sessions.forEach { $0.connection.disconnect() } }

        let suiteName = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let boards = BoardStore(defaults: defaults)
        let hotspotSSID = "RinaChanBoard-BBBBBBBBBBBB"
        let hotspotID = KnownBoard.hotspotStorageID(ssid: hotspotSSID)
        let hotspotTransport = SessionTransport(kind: .hotspot)
        hotspotTransport.hotspotBoardID = "BBBBBBBBBBBB"

        await ConnectionViewModel().connectHotspot(
            sessions: store,
            boardStore: boards,
            joinBoardHotspot: { hotspotSSID },
            connectTransport: { target, transport in
                XCTAssertFalse(target === bleSession)
                XCTAssertEqual(transport.kind, .hotspot)
                return await target.connection.connect(using: hotspotTransport)
            }
        )

        let hotspotSession = try XCTUnwrap(store.existingSession(for: hotspotID))
        XCTAssertFalse(hotspotSession === bleSession)
        XCTAssertTrue(store.active === hotspotSession)
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(bleSession.boardID, bleID)
        XCTAssertEqual(hotspotSession.boardID, hotspotID)
        XCTAssertEqual(bleSession.connection.connectionState, .connected)
        XCTAssertEqual(hotspotSession.connection.connectionState, .connected)
        XCTAssertEqual(bleTransport.disconnectCount, 0)

        let bleCommands = bleTransport.commandCount
        let hotspotCommands = hotspotTransport.commandCount
        _ = try await bleSession.connection.command(.button(button: "B1"))
        _ = try await hotspotSession.connection.command(.button(button: "B2"))
        XCTAssertEqual(bleTransport.commandCount, bleCommands + 1)
        XCTAssertEqual(hotspotTransport.commandCount, hotspotCommands + 1)
    }

    func testDirectHotspotJoinDoesNotReuseLegacySharedIPSessionForUniqueBoard() async throws {
        let store = BoardSessionStore()
        let legacy = store.session(for: RinaLinkConstants.apIP, name: "Legacy hotspot")
        let legacyTransport = SessionTransport(kind: .hotspot)
        legacy.connection.expectedHotspotSSID = RinaLinkConstants.apSSID
        let legacyConnected = await legacy.connection.connect(using: legacyTransport)
        XCTAssertTrue(legacyConnected)
        legacy.connection.disconnect()
        XCTAssertEqual(legacy.connection.transportKind, .hotspot)
        defer { store.sessions.forEach { $0.connection.disconnect() } }

        let suiteName = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let boards = BoardStore(defaults: defaults)
        let joinedSSID = "RinaChanBoard-CCCCCCCCCCCC"
        let joinedID = KnownBoard.hotspotStorageID(ssid: joinedSSID)
        let joinedTransport = SessionTransport(kind: .hotspot)
        joinedTransport.hotspotBoardID = "CCCCCCCCCCCC"

        await ConnectionViewModel().connectHotspot(
            sessions: store,
            boardStore: boards,
            joinBoardHotspot: { joinedSSID },
            connectTransport: { target, _ in
                XCTAssertFalse(target === legacy)
                return await target.connection.connect(using: joinedTransport)
            }
        )

        let joined = try XCTUnwrap(store.existingSession(for: joinedID))
        XCTAssertFalse(joined === legacy)
        XCTAssertEqual(store.sessions.count, 2)
        XCTAssertEqual(legacy.boardID, RinaLinkConstants.apIP)
        XCTAssertEqual(legacy.connection.expectedHotspotSSID, RinaLinkConstants.apSSID)
        XCTAssertEqual(legacy.connection.connectionState, .disconnected)
        XCTAssertTrue(store.existingSession(for: RinaLinkConstants.apIP) === legacy)
        XCTAssertTrue(store.active === joined)
        XCTAssertEqual(joined.boardID, joinedID)
        XCTAssertEqual(joined.connection.expectedHotspotSSID, joinedSSID)
        XCTAssertEqual(joined.connection.connectionState, .connected)
    }

    func testDirectHotspotJoinOnSameBoardReusesOfflineSession() async throws {
        let store = BoardSessionStore()
        let ssid = "RinaChanBoard-AAAAAAAAAAAA"
        let id = KnownBoard.hotspotStorageID(ssid: ssid)
        let session = store.session(for: id, name: "A")
        let first = SessionTransport(kind: .hotspot)
        first.hotspotBoardID = "AAAAAAAAAAAA"
        session.connection.expectedHotspotSSID = ssid
        _ = await session.connection.connect(using: first)
        session.connection.disconnect()
        defer { session.connection.disconnect() }
        let suiteName = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let boards = BoardStore(defaults: defaults)
        let second = SessionTransport(kind: .hotspot)
        second.hotspotBoardID = "AAAAAAAAAAAA"

        await ConnectionViewModel().connectHotspot(
            sessions: store, boardStore: boards,
            joinBoardHotspot: { ssid },
            connectTransport: { target, _ in await target.connection.connect(using: second) }
        )

        XCTAssertEqual(store.sessions.count, 1)
        XCTAssertTrue(store.active === session)
        XCTAssertEqual(session.name, "A")
        XCTAssertEqual(session.connection.connectionState, .connected)
    }

    func testAutomaticReconnectDoesNotReplaceManualSelectionDuringLaunchRestore() {
        let store = BoardSessionStore()
        let launchSession = store.active
        let manualSelection = store.session(for: "manual.local", name: "Manual")
        store.select(manualSelection)

        let automatic = store.sessionForAutomaticReconnect(
            id: "latest.local",
            name: "Latest",
            ifCurrent: launchSession,
            withBoardID: nil
        )

        XCTAssertNil(automatic)
        XCTAssertTrue(store.active === manualSelection)
        XCTAssertNil(store.existingSession(for: "latest.local"))
    }

    func testAutomaticReconnectReusesInitialSessionWhenSelectionIsUnchanged() {
        let store = BoardSessionStore()
        let launchSession = store.active

        let automatic = store.sessionForAutomaticReconnect(
            id: "latest.local",
            name: "Latest",
            ifCurrent: launchSession,
            withBoardID: nil
        )

        XCTAssertTrue(automatic === launchSession)
        XCTAssertTrue(store.active === launchSession)
        XCTAssertEqual(store.active.boardID, "latest.local")
    }

    func testSessionsConnectAndRouteCommandsIndependently() async throws {
        let store = BoardSessionStore()
        let first = store.session(for: "first.local", name: "First")
        let second = store.session(for: "second.local", name: "Second")
        let firstTransport = SessionTransport(host: "first.local")
        let secondTransport = SessionTransport(host: "second.local")
        defer { second.connection.disconnect() }

        async let firstConnection = first.connection.connect(using: firstTransport)
        async let secondConnection = second.connection.connect(using: secondTransport)
        let (firstConnected, secondConnected) = await (firstConnection, secondConnection)
        XCTAssertTrue(firstConnected)
        XCTAssertTrue(secondConnected)
        let firstCommands = firstTransport.commandCount
        let secondCommands = secondTransport.commandCount

        _ = try await first.connection.command(.pauseScroll)
        _ = try await second.connection.command(.resumeScroll)

        XCTAssertEqual(firstTransport.commandCount, firstCommands + 1)
        XCTAssertEqual(secondTransport.commandCount, secondCommands + 1)

        store.remove(id: "first.local")
        XCTAssertEqual(first.connection.connectionState, .disconnected)
        XCTAssertEqual(second.connection.connectionState, .connected)
        XCTAssertEqual(firstTransport.disconnectCount, 1)
        XCTAssertEqual(secondTransport.disconnectCount, 0)
        XCTAssertTrue(store.active === second)

        let commandsAfterRemoval = secondTransport.commandCount
        _ = try await second.connection.command(.pauseScroll)
        XCTAssertEqual(secondTransport.commandCount, commandsAfterRemoval + 1)
    }

    func testSessionLookupRetainsTransportAliasesAndSelectDoesNotDisconnect() async {
        let store = BoardSessionStore()
        let session = store.session(for: "saved-name", name: "Board")
        let transport = SessionTransport(host: "192.168.4.1")
        defer { session.connection.disconnect() }
        let connected = await session.connection.connect(using: transport)
        XCTAssertTrue(connected)

        let reused = store.session(for: "192.168.4.1", name: "Renamed")
        XCTAssertTrue(reused === session)
        XCTAssertTrue(store.existingSession(for: "saved-name") === session)
        XCTAssertTrue(store.existingSession(for: "192.168.4.1") === session)
        XCTAssertEqual(session.name, "Renamed")

        let other = store.session(for: "other.local", name: "Other")
        let lease = session.connection.output.begin(.manual)
        store.select(session)
        XCTAssertTrue(session.connection.output.isCurrent(lease))
        // Showing another board ends nothing on the one left behind.
        store.select(other)
        XCTAssertTrue(session.connection.output.isCurrent(lease))
        XCTAssertEqual(transport.disconnectCount, 0)
    }

    func testTransportFailureDoesNotDisconnectAnotherSession() async {
        let store = BoardSessionStore()
        let first = store.session(for: "first.local", name: "First")
        let second = store.session(for: "second.local", name: "Second")
        let firstTransport = SessionTransport(host: "first.local")
        let secondTransport = SessionTransport(host: "second.local")
        defer {
            first.connection.disconnect()
            second.connection.disconnect()
        }

        async let firstConnection = first.connection.connect(using: firstTransport)
        async let secondConnection = second.connection.connect(using: secondTransport)
        _ = await (firstConnection, secondConnection)
        firstTransport.fail("link lost")

        await waitUntilTrue("The failed transport never left the connected state") {
            first.connection.connectionState != .connected
        }
        XCTAssertNotEqual(first.connection.connectionState, .connected)
        XCTAssertEqual(second.connection.connectionState, .connected)
        XCTAssertEqual(secondTransport.disconnectCount, 0)
    }

    /// The store's scanner is `any BoardScanning`, so discovery can be served by
    /// something that never opens a `CBCentralManager`. This covers the scanner
    /// only; the per-session carrier keeps its default here, see the next test.
    func testInjectedScannerServesDiscoveryInsteadOfCoreBluetooth() {
        let stub = StubScanner()
        let store = BoardSessionStore(scanner: stub)
        let model = ConnectionViewModel()

        XCTAssertTrue(store.scanner === stub)
        XCTAssertFalse(store.scanner is BLETransport)

        model.toggleBLEScan(ble: store.scanner)
        XCTAssertEqual(stub.startCount, 1)
        XCTAssertTrue(store.scanner.isScanning)

        model.toggleBLEScan(ble: store.scanner)
        XCTAssertEqual(stub.stopCount, 1)
        XCTAssertFalse(store.scanner.isScanning)
    }

    /// P0's actual bar: with both BLE seams supplied, nothing in the store
    /// constructs a `BLETransport`, whose initializer opens a
    /// `CBCentralManager`. Covers all three `BoardSession` construction sites —
    /// the initial session, `session(for:name:)`, and `remove`'s placeholder.
    func testInjectedBLESeamsKeepEveryBoardSessionOffCoreBluetooth() {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let first = store.session(for: "board-a", name: "A")
        let second = store.session(for: "board-b", name: "B")

        XCTAssertFalse(store.scanner is BLETransport)
        for session in [first, second] {
            XCTAssertFalse(session.bleTransport is BLETransport,
                           "Session \(session.name) built a real BLETransport")
        }

        store.remove(id: "board-a")
        store.remove(id: "board-b")
        XCTAssertTrue(store.sessions.isEmpty)
        XCTAssertFalse(store.active.bleTransport is BLETransport,
                       "The replacement placeholder session built a real BLETransport")
    }

    /// BLE then LAN for one physical board must leave the LAN session, with
    /// the BLE id kept as an alias. The add-board LAN path does that merge.
    func testBLEThenLANConnectLeavesOneSessionWhoseAliasesIncludeTheBLEID() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        let suite = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let boards = BoardStore(defaults: defaults)
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let identity = "80B54EF48E09"
        let bleID = UUID().uuidString
        let host = "192.168.1.50"

        let ble = store.session(for: bleID, name: "A")
        let bleWire = SessionTransport(kind: .bluetooth)
        bleWire.hotspotBoardID = identity
        let bleConnected = await ble.connection.connect(using: bleWire)
        XCTAssertTrue(bleConnected)
        XCTAssertEqual(ble.connection.boardIdentity, identity)

        let lan = store.session(for: host, name: host)
        store.select(lan)
        model.manualHost = host
        let lanWire = SessionTransport(host: host)
        lanWire.hotspotBoardID = identity
        await model.connectManualHost(connection: lan.connection, boardStore: boards,
                                      transportFactory: { _ in lanWire }, sessions: store)

        XCTAssertEqual(store.sessions.count, 1)
        let retained = try XCTUnwrap(store.sessions.first)
        XCTAssertTrue(retained === lan)
        XCTAssertTrue(store.existingSession(for: bleID) === retained)
        XCTAssertTrue(retained.knownIdentifiers.contains(bleID))
        XCTAssertEqual(retained.connection.boardIdentity, identity)
        XCTAssertEqual(boards.boards.first?.physicalBoardID, identity)
    }
}

/// A BLE carrier that never opens CoreBluetooth. Answers the discovery half
/// emptily, which is honest: it has no radio to find anything with.
@MainActor
private final class StubBLECarrier: BLEConnecting {
    let kind: TransportKind = .bluetooth
    let preferredChunkBytes = 180
    var peripheralIdentifier: UUID?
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

@MainActor
private final class SessionTransport: RinaTransport {
    let kind: TransportKind
    let preferredChunkBytes = 512
    private let decoder = RinaLinkDecoder()
    private var stateContinuation: AsyncStream<TransportState>.Continuation?
    private var incomingContinuation: AsyncStream<Data>.Continuation?
    var hotspotBoardID: String?
    private(set) var commandCount = 0
    private(set) var disconnectCount = 0

    init(host: String) {
        self.kind = .wifi(host: host, port: RinaLinkConstants.tcpPort)
    }

    init(kind: TransportKind) {
        self.kind = kind
    }

    func stateStream() -> AsyncStream<TransportState> {
        AsyncStream { stateContinuation = $0 }
    }

    func incomingStream() -> AsyncStream<Data> {
        AsyncStream { incomingContinuation = $0 }
    }

    func connect() async throws {
        stateContinuation?.yield(.connected)
    }

    func disconnect() {
        disconnectCount += 1
        stateContinuation?.yield(.disconnected)
    }

    func send(_ data: Data) async throws {
        for request in decoder.feed(data) {
            if request.type == RinaLinkMessageType.cmd.rawValue { commandCount += 1 }
            var reply: [String: Any] = ["ok": true]
            if request.type == RinaLinkMessageType.getStatus.rawValue, let hotspotBoardID {
                reply["wifi"] = ["boardId": hotspotBoardID]
            }
            let payload = try! JSONSerialization.data(withJSONObject: reply)
            incomingContinuation?.yield(try! RinaLinkEncoder.encode(
                RinaLinkFrame(type: request.type | 0x80, seq: request.seq, flags: 0, payload: payload)
            ))
        }
    }

    func fail(_ message: String) {
        stateContinuation?.yield(.failed(message))
    }
}

/// A carrier whose handshake never completes, so its session stays `.connecting`.
private final class HoldingTransport: RinaTransport {
    let kind: TransportKind = .wifi(host: "10.0.0.77", port: RinaLinkConstants.tcpPort)
    let preferredChunkBytes = 512
    private var stateContinuation: AsyncStream<TransportState>.Continuation?
    func stateStream() -> AsyncStream<TransportState> { AsyncStream { stateContinuation = $0 } }
    func incomingStream() -> AsyncStream<Data> { AsyncStream { _ in } }
    func connect() async throws { try await Task.sleep(nanoseconds: 60_000_000_000) }
    func disconnect() { stateContinuation?.yield(.disconnected) }
    func send(_ data: Data) async throws {}
}

/// A scanner that never touches CoreBluetooth, used to prove `BoardSessionStore`
/// routes discovery through the injected instance rather than its own default.
@MainActor
private final class StubScanner: BoardScanning {
    private(set) var discoveredPeripherals: [DiscoveredPeripheral] = []
    private(set) var isScanning = false
    private(set) var scanDidTimeOut = false
    var lastError: String?
    private(set) var startCount = 0
    private(set) var stopCount = 0

    func startScan() {
        startCount += 1
        isScanning = true
    }

    func stopScan() {
        stopCount += 1
        isScanning = false
    }
}

// MARK: - At most five boards live at once

@MainActor
extension BoardSessionStoreTests {
    private func connectFive(_ store: BoardSessionStore) async -> [BoardSession] {
        var out: [BoardSession] = []
        for i in 1...5 {
            let s = store.session(for: UUID().uuidString, name: "B\(i)")
            let wire = SessionTransport(kind: i.isMultiple(of: 2) ? .bluetooth : .wifi(host: "10.0.0.\(i)", port: RinaLinkConstants.tcpPort))
            wire.hotspotBoardID = String(format: "80B54EF4%04X", i)
            _ = await s.connection.connect(using: wire)
            out.append(s)
        }
        return out
    }

    func testSixthBoardIsNotAdmittedAndFiveStayUntouched() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let five = await connectFive(store)
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        XCTAssertEqual(store.liveBoardCount, 5)
        XCTAssertFalse(store.canAdmit(board: KnownBoard(id: "a-sixth-board", name: "S")))
        // A board that already holds a slot is never refused (reconnect, second link).
        XCTAssertTrue(store.canAdmit(board: KnownBoard(id: five[0].boardID!, name: "B1")))
        five[4].connection.disconnect()
        XCTAssertEqual(store.liveBoardCount, 4)
        XCTAssertTrue(store.canAdmit(board: KnownBoard(id: "a-sixth-board", name: "S")))
    }

    func testConnectingSixthSavedBoardShowsMessageAndDialsNothing() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let five = await connectFive(store)
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        let suite = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let boards = BoardStore(defaults: defaults)
        let sixth = KnownBoard(id: UUID().uuidString, name: "Sixth")
        boards.upsert(sixth)
        var dialled = false
        let vm = ConnectionViewModel(startBonjourBrowsing: false)
        await vm.connectSavedBoard(sixth, sessions: store, boardStore: boards,
            joinBoardHotspot: { _ in XCTFail("no join"); return "x" },
            connectTransport: { _, _ in dialled = true; return true })
        XCTAssertFalse(dialled)
        XCTAssertEqual(vm.lastErrorMessage, BoardSessionStore.tooManyBoardsMessage(name: "Sixth"))
        XCTAssertEqual(store.sessions.count, 5, "no placeholder session for the refused board")
        XCTAssertTrue(five.allSatisfy { $0.connection.connectionState == .connected })
    }

    func testSecondSavedRowOfALiveBoardIsAdmittedAtTheLimit() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let five = await connectFive(store)
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        let identity = try XCTUnwrap(five[0].connection.boardIdentity)
        let otherRow = KnownBoard(id: "another-row-of-b1", name: "B1", physicalBoardID: identity)
        XCTAssertTrue(store.canAdmit(board: otherRow))
        XCTAssertFalse(store.canAdmit(board: KnownBoard(id: "x", name: "X", physicalBoardID: "80B54EF4FFFF")))
    }

    func testReservedSlotCountsUntilReleased() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let five = await connectFive(store)
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        five[4].connection.disconnect()
        let e = KnownBoard(id: "e", name: "E")
        let f = KnownBoard(id: "f", name: "F")
        XCTAssertTrue(store.canAdmit(board: e))
        let token = store.reserveSlot(for: e)
        XCTAssertFalse(store.canAdmit(board: f), "E's pending join holds the fifth slot")
        XCTAssertTrue(store.canAdmit(board: e), "the reserving board itself is not refused")
        store.releaseSlot(token)
        XCTAssertTrue(store.canAdmit(board: f))
    }

    func testGateRefusesASixthDialAndARetryAfterTheSlotWasTaken() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let five = await connectFive(store)
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        let sixth = store.session(for: UUID().uuidString, name: "Sixth")
        let wire = SessionTransport(kind: .wifi(host: "10.0.0.9", port: RinaLinkConstants.tcpPort))
        wire.hotspotBoardID = "80B54EF40009"
        let ok = await sixth.connection.connect(using: wire, expectedBoardIdentity: "80B54EF40009")
        XCTAssertFalse(ok)
        XCTAssertEqual(sixth.connection.connectionState, .disconnected)
        XCTAssertEqual(sixth.connection.lastError, BoardSessionStore.tooManyBoardsMessage(name: "Sixth"))
        XCTAssertEqual(store.liveBoardCount, 5)

        five[0].connection.disconnect()
        let replacement = store.session(for: UUID().uuidString, name: "Replacement")
        let wire2 = SessionTransport(kind: .wifi(host: "10.0.0.8", port: RinaLinkConstants.tcpPort))
        wire2.hotspotBoardID = "80B54EF40008"
        let replaced = await replacement.connection.connect(using: wire2)
        XCTAssertTrue(replaced)
        XCTAssertEqual(store.liveBoardCount, 5)
        let retried = await five[0].connection.retryNow()
        XCTAssertFalse(retried)
        XCTAssertNotEqual(five[0].connection.connectionState, .connected)
        XCTAssertEqual(five[0].connection.lastError, BoardSessionStore.tooManyBoardsMessage(name: "B1"))
        XCTAssertEqual(store.liveBoardCount, 5)
    }

    private func refusedAddBoardRig() async throws -> (BoardSessionStore, [BoardSession], BoardStore, ConnectionViewModel, () -> Void) {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let five = await connectFive(store)
        let suite = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let cleanup = { store.sessions.forEach { $0.connection.disconnect() }; defaults.removePersistentDomain(forName: suite) }
        return (store, five, BoardStore(defaults: defaults), ConnectionViewModel(startBonjourBrowsing: false), cleanup)
    }

    func testAddBoardManualHostAtFiveLeavesNoRowAndShowsMessage() async throws {
        let (store, five, boards, vm, cleanup) = try await refusedAddBoardRig()
        defer { cleanup() }
        let target = store.session(for: "10.0.0.99", name: "10.0.0.99")
        vm.manualHost = "10.0.0.99"
        let wire = SessionTransport(kind: .wifi(host: "10.0.0.99", port: RinaLinkConstants.tcpPort))
        wire.hotspotBoardID = "80B54EF40099"
        await vm.connectManualHost(connection: target.connection, boardStore: boards,
                                   transportFactory: { _ in wire }, sessions: store)
        XCTAssertEqual(vm.lastErrorMessage, BoardSessionStore.tooManyBoardsMessage(name: "10.0.0.99"))
        XCTAssertEqual(store.sessions.count, 5, "no offline row for the refused board")
        XCTAssertTrue(boards.boards.isEmpty)
        XCTAssertTrue(five.allSatisfy { $0.connection.connectionState == .connected })
    }

    func testAddBoardBLEAtFiveLeavesNoRowAndShowsMessage() async throws {
        let (store, five, boards, vm, cleanup) = try await refusedAddBoardRig()
        defer { cleanup() }
        let id = UUID()
        let target = store.session(for: id.uuidString, name: "Sixth")
        let wire = SessionTransport(kind: .bluetooth)
        wire.hotspotBoardID = "80B54EF40098"
        await vm.connectBLE(DiscoveredPeripheral(id: id, advertisedName: "Sixth", rssi: -50),
                            ble: target.bleTransport, connection: target.connection, boardStore: boards,
                            sessions: store,
                            connectTransport: { _ in await target.connection.connect(using: wire) })
        XCTAssertEqual(vm.lastErrorMessage, BoardSessionStore.tooManyBoardsMessage(name: "Sixth"))
        XCTAssertEqual(store.sessions.count, 5)
        XCTAssertTrue(five.allSatisfy { $0.connection.connectionState == .connected })
    }

    func testAddBoardHotspotAtFiveNeverJoinsTheNetwork() async throws {
        let (store, five, boards, vm, cleanup) = try await refusedAddBoardRig()
        defer { cleanup() }
        var joined = false
        var dialled = false
        await vm.connectHotspot(sessions: store, boardStore: boards, selects: false,
            joinBoardHotspot: { joined = true; return "RINA-AAAAAA" },
            connectTransport: { _, _ in dialled = true; return true })
        XCTAssertFalse(joined, "the phone's Wi-Fi must not move at the limit")
        XCTAssertFalse(dialled)
        XCTAssertEqual(vm.lastErrorMessage, BoardSessionStore.tooManyBoardsMessage(name: String(localized: "璃奈板")))
        XCTAssertEqual(store.sessions.count, 5)
        XCTAssertTrue(five.allSatisfy { $0.connection.connectionState == .connected })
    }

    func testSettingsRetryAtFiveAlertsWithTheRefusal() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let five = await connectFive(store)
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        five[0].connection.disconnect()
        let replacement = store.session(for: UUID().uuidString, name: "Replacement")
        let wire = SessionTransport(kind: .wifi(host: "10.0.0.8", port: RinaLinkConstants.tcpPort))
        wire.hotspotBoardID = "80B54EF40008"
        _ = await replacement.connection.connect(using: wire)
        let workspace = SettingsWorkspace(initialSelection: .connection)
        workspace.retry(five[0], from: .connection)
        let deadline = Date().addingTimeInterval(3)
        while workspace.connection.lastErrorMessage == nil, Date() < deadline { await Task.yield() }
        XCTAssertEqual(workspace.connection.lastErrorMessage, BoardSessionStore.tooManyBoardsMessage(name: "B1"))
    }

    func testReservationIsHonouredByTheGateForAnotherBoardButNotItsOwner() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        let five = await connectFive(store)
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        five[4].connection.disconnect()
        let e = KnownBoard(id: "e-board", name: "E", physicalBoardID: "80B54EF40010")
        let token = store.reserveSlot(for: e)

        let f = store.session(for: "f-board", name: "F")
        let fWire = SessionTransport(kind: .wifi(host: "10.0.0.20", port: RinaLinkConstants.tcpPort))
        fWire.hotspotBoardID = "80B54EF40011"
        let fOK = await f.connection.connect(using: fWire, expectedBoardIdentity: "80B54EF40011")
        XCTAssertFalse(fOK, "E's pending join holds the fifth slot against a gate-only dial")
        XCTAssertEqual(f.connection.lastError, BoardSessionStore.tooManyBoardsMessage(name: "F"))

        let eSession = store.session(for: e.id, name: "E")
        let eWire = SessionTransport(kind: .wifi(host: "10.0.0.21", port: RinaLinkConstants.tcpPort))
        eWire.hotspotBoardID = "80B54EF40010"
        let eOK = await eSession.connection.connect(using: eWire, expectedBoardIdentity: "80B54EF40010")
        XCTAssertTrue(eOK, "the reserving board is admitted into its own slot")
        store.releaseSlot(token)
    }

    // MARK: A dial in progress holds one slot, not two

    private func connectLive(_ store: BoardSessionStore, count: Int) async -> [BoardSession] {
        var out: [BoardSession] = []
        for i in 1...count {
            let s = store.session(for: UUID().uuidString, name: "B\(i)")
            let wire = SessionTransport(kind: .wifi(host: "10.0.0.\(i)", port: RinaLinkConstants.tcpPort))
            wire.hotspotBoardID = String(format: "80B54EF4%04X", i)
            _ = await s.connection.connect(using: wire)
            out.append(s)
        }
        return out
    }

    /// D is dialling (no identity yet) and holds a reservation under its saved row.
    private func dialD(_ store: BoardSessionStore) async -> (KnownBoard, UUID, Task<Bool, Never>) {
        let d = KnownBoard(id: "d-board", name: "D", physicalBoardID: "80B54EF4000D")
        let token = store.reserveSlot(for: d)
        let session = store.session(for: d.id, name: "D")
        let task = Task { await session.connection.connect(using: HoldingTransport()) }
        var spins = 0
        while session.connection.connectionState != .connecting, spins < 200 { await Task.yield(); spins += 1 }
        return (d, token, task)
    }

    func testThreeLivePlusADialInProgressStillAdmitsTheFifthBoard() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        _ = await connectLive(store, count: 3)
        let (_, token, task) = await dialD(store)
        defer { store.releaseSlot(token); task.cancel(); store.sessions.forEach { $0.connection.disconnect() } }
        XCTAssertEqual(store.liveBoardCount, 4)
        let e = KnownBoard(id: "e-board", name: "E", physicalBoardID: "80B54EF4000E")
        XCTAssertTrue(store.canAdmit(board: e), "D counts once, so a fifth board fits")
        let eSession = store.session(for: e.id, name: "E")
        XCTAssertNil(store.admissionRefusal(for: eSession.connection, expectedIdentity: "80B54EF4000E"))
    }

    func testFourLivePlusADialInProgressRefusesTheSixth() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        _ = await connectLive(store, count: 4)
        let (_, token, task) = await dialD(store)
        defer { store.releaseSlot(token); task.cancel(); store.sessions.forEach { $0.connection.disconnect() } }
        XCTAssertFalse(store.canAdmit(board: KnownBoard(id: "e-board", name: "E", physicalBoardID: "80B54EF4000E")))
    }

    func testHasFreeSlotCountsReservations() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        _ = await connectLive(store, count: 4)
        XCTAssertTrue(store.hasFreeSlot)
        let token = store.reserveSlot(for: KnownBoard(id: "x", name: "X"))
        XCTAssertFalse(store.hasFreeSlot)
        store.releaseSlot(token)
        XCTAssertTrue(store.hasFreeSlot)
        store.sessions.forEach { $0.connection.disconnect() }
    }

    // MARK: The phone joins no hotspot before the limit gate

    private func hotspotBoard(_ id: String, identity: String) -> KnownBoard {
        KnownBoard(id: id, name: "F", preferredTransport: "hotspot", hotspotSSID: "RinaChanBoard-\(identity)",
                   hotspotIP: "10.20.30.40", physicalBoardID: identity)
    }

    func testSelectingHotspotForASixthBoardAtFiveJoinsNothing() async throws {
        let (store, five, boards, vm, cleanup) = try await refusedAddBoardRig()
        defer { cleanup() }
        five[4].connection.disconnect()
        let sixth = store.session(for: "f-board", name: "F")
        let wire = SessionTransport(kind: .wifi(host: "10.0.0.50", port: RinaLinkConstants.tcpPort))
        wire.hotspotBoardID = "80B54EF40050"
        _ = await store.session(for: "g-board", name: "G").connection.connect(using: wire)
        boards.upsert(hotspotBoard("f-board", identity: "80B54EF4000F"))
        var joined = false
        await vm.selectTransport(.hotspot, session: sixth, sessions: store, boardStore: boards,
            joinBoardHotspot: { _ in joined = true; return "RinaChanBoard-80B54EF4000F" },
            connectTransport: { _, _, _ in XCTFail("no dial"); return false })
        XCTAssertFalse(joined, "joining the SoftAP drops the home Wi-Fi boards, so the gate comes first")
        XCTAssertEqual(vm.lastErrorMessage, BoardSessionStore.tooManyBoardsMessage(name: "F"))
        XCTAssertEqual(five.prefix(4).filter { $0.connection.connectionState == .connected }.count, 4)
    }

    func testSwitchingALiveBoardsOwnCarrierToHotspotAtFiveStillJoins() async throws {
        let (store, five, boards, vm, cleanup) = try await refusedAddBoardRig()
        defer { cleanup() }
        let identity = try XCTUnwrap(five[0].connection.boardIdentity)
        boards.upsert(hotspotBoard(five[0].boardID!, identity: identity))
        var joined = false
        await vm.selectTransport(.hotspot, session: five[0], sessions: store, boardStore: boards,
            joinBoardHotspot: { _ in joined = true; return "RinaChanBoard-\(identity)" },
            connectTransport: { _, _, _ in true })
        XCTAssertTrue(joined)
    }

    func testSavedHotspotBoardAtFiveJoinsNothingThroughTheBLEEntryPoint() async throws {
        let (store, five, boards, vm, cleanup) = try await refusedAddBoardRig()
        defer { cleanup() }
        five[4].connection.disconnect()
        let wire = SessionTransport(kind: .wifi(host: "10.0.0.50", port: RinaLinkConstants.tcpPort))
        wire.hotspotBoardID = "80B54EF40050"
        _ = await store.session(for: "g-board", name: "G").connection.connect(using: wire)
        let f = store.session(for: "f-board", name: "F")
        let record = hotspotBoard("f-board", identity: "80B54EF4000F")
        boards.upsert(record)
        var joined = false
        var others = false
        await vm.connectSavedBoard(record, ble: f.bleTransport, connection: f.connection, boardStore: boards,
            joinBoardHotspot: { _ in joined = true; return "RinaChanBoard-80B54EF4000F" },
            connectTransport: { _ in XCTFail("no dial"); return false },
            disconnectOtherHotspotSessions: { others = true })
        XCTAssertFalse(joined)
        XCTAssertFalse(others, "other hotspot sessions stay connected")
        XCTAssertEqual(vm.lastErrorMessage, BoardSessionStore.tooManyBoardsMessage(name: "F"))
    }

    func testAddBoardHotspotWithAReservedSlotAtFourDoesNotJoin() async throws {
        let store = BoardSessionStore(scanner: StubScanner(), makeBLETransport: { StubBLECarrier() })
        _ = await connectLive(store, count: 4)
        defer { store.sessions.forEach { $0.connection.disconnect() } }
        let token = store.reserveSlot(for: KnownBoard(id: "pending", name: "P"))
        defer { store.releaseSlot(token) }
        let suite = "BoardSessionStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var joined = false
        await ConnectionViewModel(startBonjourBrowsing: false).connectHotspot(
            sessions: store, boardStore: BoardStore(defaults: defaults), selects: false,
            joinBoardHotspot: { joined = true; return "RINA-AAAAAA" },
            connectTransport: { _, _ in true })
        XCTAssertFalse(joined)
    }
}
