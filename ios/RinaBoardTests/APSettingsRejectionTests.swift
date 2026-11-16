import Foundation
import XCTest
import RinaCore
@testable import RinaBoard

/// A rejected `wifi_set_ap` (`ok:false`) must show the board's own reason and
/// keep the `apIp` the reply still carries.
@MainActor
final class APSettingsRejectionTests: XCTestCase {
    private let identityA = FakeBoardIdentity.uuid("80B54EF48E09")
    private let identityB = FakeBoardIdentity.uuid("80B54EF74801")

    func testRejectionShowsBoardReasonAndKeepsReportedAddress() async throws {
        let (boards, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        let (connection, wire) = try await connectedBoard()
        defer { connection.disconnect() }
        // The saved address is stale; the board is really on 10.9.8.7.
        let original = KnownBoard(id: UUID().uuidString, name: "A", hotspotSSID: "RinaChanBoard-80B54EF48E09",
            hotspotIP: "10.244.142.9", physicalBoardID: identityA)
        let sibling = KnownBoard(id: UUID().uuidString, name: "B", hotspotSSID: "RinaChanBoard-80B54EF74801",
            hotspotIP: "10.247.72.1", physicalBoardID: identityB)
        boards.upsert(original)
        boards.upsert(sibling)
        wire.apReply = ["ok": false, "error": "AP IP changes require Bluetooth", "apIp": "10.9.8.7"]

        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let saved = await model.setAp(ssid: "", password: "", ip: "10.20.30.40",
                                      connection: connection, boardStore: boards)

        XCTAssertFalse(saved)
        // The reason alone, not wrapped in the generic "command rejected" text.
        XCTAssertEqual(model.lastErrorMessage,
                       RinaErrorText.boardMessage("AP IP changes require Bluetooth", code: nil))
        var expected = original
        expected.hotspotIP = "10.9.8.7"
        XCTAssertEqual(boards.boards.first { $0.id == original.id }, expected)
        XCTAssertEqual(boards.boards.first { $0.id == sibling.id }, sibling)
    }

    func testRejectionWithoutReasonShowsSettingsNotSavedAndLeavesStoreAlone() async throws {
        let (boards, defaults, suite) = try makeStore()
        defer { defaults.removePersistentDomain(forName: suite) }
        let (connection, wire) = try await connectedBoard()
        defer { connection.disconnect() }
        let original = KnownBoard(id: UUID().uuidString, name: "A", hotspotSSID: "RinaChanBoard-80B54EF48E09",
            hotspotIP: "10.244.142.9", physicalBoardID: identityA)
        boards.upsert(original)
        wire.apReply = ["ok": false]

        let model = ConnectionViewModel(startBonjourBrowsing: false)
        let saved = await model.setAp(ssid: "NewName", password: "password1",
                                      connection: connection, boardStore: boards)

        XCTAssertFalse(saved)
        XCTAssertEqual(model.lastErrorMessage,
                       Bundle(for: BoardConnection.self).localizedString(
                           forKey: "热点设置未能保存", value: nil, table: nil))
        XCTAssertEqual(boards.boards, [original])
    }

    private func connectedBoard() async throws -> (BoardConnection, RejectingAPWire) {
        let wire = RejectingAPWire(info: [
            "ok": true, "uuid": identityA, "defaultName": "Rina-8E09",
            "apSsid": "RinaChanBoard-80B54EF48E09", "apIp": "10.9.8.7",
        ])
        let connection = BoardConnection()
        _ = await connection.connect(using: wire)
        _ = try await connection.refreshWifiStatus()
        XCTAssertEqual(connection.boardIdentity, identityA)
        return (connection, wire)
    }

    private func makeStore() throws -> (BoardStore, UserDefaults, String) {
        let suite = "APSettingsRejectionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        return (BoardStore(defaults: defaults), defaults, suite)
    }
}

/// Answers every request with `info`, except `wifi_set_ap`, which gets `apReply`.
@MainActor
private final class RejectingAPWire: @MainActor RinaTransport {
    let kind: TransportKind = .bluetooth
    let preferredChunkBytes = 512
    var apReply: [String: Any] = ["ok": true]
    private let info: [String: Any]
    private let decoder = RinaLinkDecoder()
    private var stateContinuation: AsyncStream<TransportState>.Continuation?
    private var incomingContinuation: AsyncStream<Data>.Continuation?

    init(info: [String: Any]) { self.info = info }
    func stateStream() -> AsyncStream<TransportState> { AsyncStream { stateContinuation = $0 } }
    func incomingStream() -> AsyncStream<Data> { AsyncStream { incomingContinuation = $0 } }
    func connect() async throws { stateContinuation?.yield(.connected) }
    func disconnect() { stateContinuation?.yield(.disconnected) }
    func send(_ data: Data) async throws {
        for request in decoder.feed(data) {
            let reply: [String: Any]
            if request.type == RinaLinkMessageType.getStatus.rawValue {
                reply = ["ok": true, "wifi": info]
            } else if let body = try? JSONSerialization.jsonObject(with: request.payload) as? [String: Any],
                      body["cmd"] as? String == "wifi_set_ap" {
                reply = apReply
            } else {
                reply = info
            }
            incomingContinuation?.yield(try RinaLinkEncoder.encode(RinaLinkFrame(
                type: request.type | 0x80, seq: request.seq, flags: 0,
                payload: JSONSerialization.data(withJSONObject: reply))))
        }
    }
}
