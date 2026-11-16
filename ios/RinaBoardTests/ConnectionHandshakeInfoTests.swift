import Foundation
import XCTest
import RinaCore
@testable import RinaBoard

/// Connection-page reads of the setup `get_info` snapshot. Refreshing the
/// name reuses a decoded handshake (a handshake without one fails: it carries
/// the board uuid). Opening Settings (`loadBoardDetails`) always sends
/// `get_info`.
@MainActor
final class ConnectionHandshakeInfoTests: XCTestCase {
    func testRefreshBoardNameSendsNoGetInfoWhenHandshakeTagIsPresent() async throws {
        let transport = InfoTransport()
        let connection = BoardConnection()
        let connected = await connection.connect(using: transport)
        XCTAssertTrue(connected)
        XCTAssertEqual(connection.handshakeDeviceInfo?.generation, connection.connectionGeneration)
        let sentDuringHandshake = transport.getInfoCount
        XCTAssertEqual(sentDuringHandshake, 1)

        let model = ConnectionViewModel(startBonjourBrowsing: false)
        await model.refreshBoardName(connection: connection)

        XCTAssertEqual(transport.getInfoCount, sentDuringHandshake,
                       "a decoded setup get_info must not be sent again")
        XCTAssertEqual(model.boardNameInput, "Rina")
        XCTAssertEqual(model.boardDefaultName, "Rina-EEFF")
        XCTAssertTrue(model.boardHasCustomName)

        let key = ConnectionViewModel.BoardDetailsKey(
            connection: ObjectIdentifier(connection), generation: connection.connectionGeneration
        )
        await model.loadBoardDetails(for: key, connection: connection)
        XCTAssertEqual(transport.getInfoCount, sentDuringHandshake + 1,
                       "loadBoardDetails must send get_info even when the handshake tag is present")
        XCTAssertEqual(model.boardFirmware, "1.2.3")
        XCTAssertEqual(model.boardBuild, "2026-10-15")
        connection.disconnect()
    }
}

/// Replies to the handshake and counts `get_info`.
@MainActor
private final class InfoTransport: RinaTransport {
    let kind: TransportKind = .bluetooth
    let preferredChunkBytes = 512
    private(set) var getInfoCount = 0

    private let decoder = RinaLinkDecoder()
    private var stateContinuation: AsyncStream<TransportState>.Continuation?
    private var incomingContinuation: AsyncStream<Data>.Continuation?

    func stateStream() -> AsyncStream<TransportState> { AsyncStream { stateContinuation = $0 } }
    func incomingStream() -> AsyncStream<Data> { AsyncStream { incomingContinuation = $0 } }
    func connect() async throws { stateContinuation?.yield(.connected) }
    func disconnect() { stateContinuation?.yield(.disconnected) }

    func send(_ data: Data) async throws {
        for request in decoder.feed(data) {
            let payload = replyPayload(for: request)
            incomingContinuation?.yield(try! RinaLinkEncoder.encode(
                RinaLinkFrame(type: request.type | 0x80, seq: request.seq, flags: 0, payload: payload)
            ))
        }
    }

    private func replyPayload(for request: RinaLinkFrame) -> Data {
        switch RinaLinkMessageType(rawValue: request.type) {
        case .getStatus:
            let object: [String: Any] = ["ok": true, "renderer": ["mode": "manual", "playback": "idle"]]
            return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
        case .getPreviewSync:
            return (try? JSONSerialization.data(withJSONObject: ["ok": true, "mode": "manual"])) ?? Data()
        case .getFrame:
            return PackedFrame().data
        case .cmd:
            guard let object = try? JSONSerialization.jsonObject(with: request.payload) as? [String: Any],
                  object["cmd"] as? String == RinaCommand.getInfo.name else {
                return Data(#"{"ok":true}"#.utf8)
            }
            getInfoCount += 1
            let reply: [String: Any] = [
                "ok": true,
                "name": "Rina",
                "defaultName": "Rina-EEFF",
                "uuid": FakeBoardIdentity.uuid("AABBCCDDEEFF"),
                "customName": true,
                "fw": "1.2.3",
                "build": "2026-10-15",
                "proto": 1
            ]
            return (try? JSONSerialization.data(withJSONObject: reply)) ?? Data()
        default:
            return Data(#"{"ok":true}"#.utf8)
        }
    }
}
