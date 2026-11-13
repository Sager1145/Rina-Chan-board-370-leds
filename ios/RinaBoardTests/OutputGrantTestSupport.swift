import RinaCore
import XCTest
@testable import RinaBoard

extension BoardConnection {
    /// A face sent by hand. `setFrame` takes no lease by itself, so this asks
    /// the arbiter for the board first, as every sender in the app does.
    @discardableResult
    func sendManualFrame(_ frame: PackedFrame, reason: String) async throws -> CommandReply {
        let grant = arbiter.request(.manual, on: self, by: .user, continuing: true)
        return try await setFrame(frame, playback: .idle, reason: reason, outputSession: grant.token)
    }

    /// A face sent by hand to the boards in scope around this one, as the
    /// app's pages send it.
    func sendFaceInScope(_ frame: PackedFrame, reason: String) async throws {
        let output = arbiter.begin(.manual, by: .user, around: self, continuing: true)
        defer { output.detach() }
        try await output.send(frame, playback: .idle, reason: reason)
    }
}

/// The board's lease is one the arbiter granted, for an activity of this kind
/// started by this initiator.
@MainActor
func assertOutputGranted(_ source: BoardOutputSource, by initiator: OutputArbitration.Initiator,
                         on connection: BoardConnection,
                         file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(connection.output.source, source, file: file, line: line)
    let activity = connection.arbiter.activity(on: connection)
    XCTAssertEqual(activity?.source, source, "the lease was not granted by the arbiter", file: file, line: line)
    XCTAssertEqual(activity?.initiator, initiator, file: file, line: line)
}
