import XCTest
import RinaCore
@testable import RinaBoard

/// H3 / S1: adding a board from Settings (the add-board sheet's Bluetooth,
/// Bonjour, manual-host and hotspot paths) connects it on a session of its
/// own and moves nothing the other pages control. Board A is controlled and
/// holds a lease; B is added.
///
/// The hotspot path is driven in `BoardSessionStoreTests`. Bluetooth and
/// Bonjour dial through CoreBluetooth and TCP and cannot be driven here; they
/// end in the same `consolidateVerifiedSession` call the manual-host path
/// does, and `OutputLeaseCallSiteTests` pins that nothing in the add-board
/// code selects a session.
@MainActor
final class AddBoardKeepsTheScopeTests: XCTestCase {
    func testAddingABoardByManualHostLeavesTheControlledBoardAndItsLease() async throws {
        let defaults = makeIsolatedDefaults()
        let rig = PeerOutputRig(defaults: defaults)
        await rig.connect(FakeBoardIdentity.uuid("AAAA"))
        let a = rig.connection(FakeBoardIdentity.uuid("AAAA"))
        let shown = rig.sessions.active
        try await a.sendManualFrame(ledFrame(3), reason: "test")
        let lease = a.output.session
        let selectionBefore = defaults.data(forKey: BoardSelectionStore.selectionKey)
        let writesA = rig.transport(FakeBoardIdentity.uuid("AAAA")).receivedCmdNames.count + rig.transport(FakeBoardIdentity.uuid("AAAA")).receivedFrameBytes.count

        // The sheet resolves the new board's session without selecting it.
        let added = rig.sessions.session(for: "manual:b.local", name: "B")
        let model = ConnectionViewModel(startBonjourBrowsing: false)
        model.manualHost = "b.local"
        let wire = GroupControlFakeTransport()
        wire.boardUUID = FakeBoardIdentity.uuid("BBBB")
        await model.connectManualHost(connection: added.connection, boardStore: BoardStore(defaults: defaults),
                                      transportFactory: { _ in wire }, sessions: rig.sessions)
        XCTAssertEqual(added.connection.connectionState, .connected)
        rig.adopt(wire, as: FakeBoardIdentity.uuid("BBBB"))

        XCTAssertTrue(rig.sessions.active === shown, "adding a board changed the controlled board")
        XCTAssertEqual(a.output.session, lease, "A's output was cancelled")
        XCTAssertEqual(a.output.source, .manual)
        XCTAssertEqual(defaults.data(forKey: BoardSelectionStore.selectionKey), selectionBefore, "the scope was written")
        XCTAssertEqual(rig.transport(FakeBoardIdentity.uuid("AAAA")).receivedCmdNames.count + rig.transport(FakeBoardIdentity.uuid("AAAA")).receivedFrameBytes.count, writesA,
                       "A was sent something")
        rig.sessions.sessions.forEach { $0.connection.disconnect() }
    }
}
