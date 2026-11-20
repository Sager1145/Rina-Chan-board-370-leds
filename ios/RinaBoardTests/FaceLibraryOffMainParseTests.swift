import XCTest
import RinaCore
@testable import RinaBoard

/// V2: a board's face library is parsed off the main actor, and a parse that
/// finishes after a newer read started is dropped.
@MainActor
final class FaceLibraryOffMainParseTests: XCTestCase {
    /// Holds the first parse until released; later parses run straight away.
    private final class ParseGate: @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        private var mainFlags: [Bool] = []
        let release = DispatchSemaphore(value: 0)
        var onMain: [Bool] { lock.withLock { mainFlags } }

        func parse(_ data: Data) throws -> FaceDocument {
            let first: Bool = lock.withLock {
                calls += 1
                mainFlags.append(Thread.isMainThread)
                return calls == 1
            }
            if first {
                release.wait()
                return FaceDocument()
            }
            return try FaceLibraryModel.decodeBoardLibrary(data)
        }
    }

    private func reply(_ gen: UInt32, _ document: FaceDocument) throws -> Data {
        withUnsafeBytes(of: gen.littleEndian) { Data($0) } + (try document.encoded())
    }

    func testAParseThatEndsAfterANewerReadStartedIsDropped() async throws {
        let transport = FakeRinaTransport()
        let connection = BoardConnection()
        let connected = await connection.connect(using: transport)
        XCTAssertTrue(connected)
        let face = SavedFace(id: "u1", name: "U1", type: .custom,
                             frameBytes: PackedFrame().bytes.map(Int.init), order: 1)
        let model = FaceLibraryModel()
        let gate = ParseGate()
        model.boardLibraryDecoder = { try gate.parse($0) }
        transport.automaticallyReplies = false

        let stale = Task { await model.reload(connection: connection) }
        try await transport.waitForSent(type: .getFaces, count: 1)
        transport.replyToNext(type: .getFaces, payload: try reply(1, FaceDocument(faces: [face])))
        await waitUntilTrue { gate.onMain.count == 1 }

        let fresh = Task { await model.reload(connection: connection) }
        try await transport.waitForSent(type: .getFaces, count: 2)
        transport.replyToNext(type: .getFaces, payload: try reply(2, FaceDocument(faces: [face])))
        let freshLoaded = await fresh.value
        XCTAssertTrue(freshLoaded)
        XCTAssertEqual(model.faceDocument.faces.map(\.id), ["u1"])

        gate.release.signal()
        let staleLoaded = await stale.value
        XCTAssertFalse(staleLoaded, "the older read lost")
        XCTAssertEqual(model.faceDocument.faces.map(\.id), ["u1"], "its empty parse did not replace the newer library")
        XCTAssertEqual(gate.onMain, [false, false], "both parses ran off the main thread")
    }

    func testAFaceWriteConfirmedDuringTheParseMakesTheReadStartOver() async throws {
        let transport = FakeRinaTransport()
        let connection = BoardConnection()
        let connected = await connection.connect(using: transport)
        XCTAssertTrue(connected)
        let face = SavedFace(id: "u1", name: "U1", type: .custom,
                             frameBytes: PackedFrame().bytes.map(Int.init), order: 1)
        var renamed = face
        renamed.name = "Renamed"
        let model = FaceLibraryModel()
        let gate = ParseGate()
        model.boardLibraryDecoder = { try gate.parse($0) }
        transport.automaticallyReplies = false

        let load = Task { await model.reload(connection: connection) }
        try await transport.waitForSent(type: .getFaces, count: 1)
        transport.replyToNext(type: .getFaces, payload: try reply(1, FaceDocument(faces: [face])))
        await waitUntilTrue { gate.onMain.count == 1 }

        // A rename's reply lands while the gen-1 document is still parsing.
        let commandsSent = transport.sentCount(type: .cmd)
        let rename = Task { try await connection.faceRename(id: "u1", name: "Renamed") }
        try await transport.waitForSent(type: .cmd, count: commandsSent + 1)
        transport.replyToNext(type: .cmd, json: ["ok": true, "gen": 2])
        _ = try await rename.value
        XCTAssertEqual(connection.currentFacesGeneration, 2)

        gate.release.signal()
        try await transport.waitForSent(type: .getFaces, count: 2)
        transport.replyToNext(type: .getFaces, payload: try reply(2, FaceDocument(faces: [renamed])))
        let loaded = await load.value
        XCTAssertTrue(loaded)
        XCTAssertEqual(model.faceDocument.faces.map(\.name), ["Renamed"], "the gen-1 document was not kept")
        XCTAssertEqual(model.boardFacesGen, 2, "the generation matches the document shown")
    }
}
