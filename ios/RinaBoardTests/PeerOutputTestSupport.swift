import Foundation
import RinaCore
@testable import RinaBoard

/// Fake boards wired the way `RinaBoardApp` wires the real ones: one session
/// store, one arbiter, and the selection store deciding which boards an
/// output asked of one of them goes to.
@MainActor
final class PeerOutputRig {
    let defaults: UserDefaults
    let sessions = BoardSessionStore()
    let groups: BoardGroupStore
    let coordinator: BoardGroupPlayback
    let selection: BoardSelectionStore
    private(set) var transports: [String: GroupControlFakeTransport] = [:]
    /// The library every board linked from here serves to `get_faces`; nil
    /// leaves the fake's own answer, which is no faces document.
    var facesDocument: Data?

    init(defaults: UserDefaults) {
        self.defaults = defaults
        groups = BoardGroupStore(defaults: defaults)
        coordinator = BoardGroupPlayback(store: groups, sessions: sessions)
        selection = BoardSelectionStore(
            groups: groups, sessions: sessions, boards: BoardStore(defaults: defaults),
            defaults: defaults, lastBoardID: nil
        )
        sessions.arbiter.scope = { [selection] in selection.outputMembers }
    }

    /// The session key is a BLE-style id, never the firmware identity, as in
    /// the real app. `id` is a test label; the board reports
    /// `FakeBoardIdentity.uuid(id)`.
    @discardableResult
    func connect(_ id: String) async -> BoardSession {
        let session = sessions.session(for: "ble:\(UUID().uuidString)", name: id)
        await link(id, on: session)
        return session
    }

    /// Records a board the test connected itself, with a transport it set
    /// up before the handshake.
    func adopt(_ transport: GroupControlFakeTransport, as id: String) {
        transports[id] = transport
    }

    /// Takes the board's link down.
    func drop(_ id: String) {
        connection(id).disconnect()
    }

    /// Brings a dropped board back on a new link, and returns that link.
    /// `configure` sets the new link up before its handshake.
    @discardableResult
    func bringBack(_ id: String, configure: (GroupControlFakeTransport) -> Void = { _ in }) async -> GroupControlFakeTransport {
        await link(id, on: session(id), configure: configure)
        return transports[id]!
    }

    private func link(_ id: String, on session: BoardSession,
                      configure: (GroupControlFakeTransport) -> Void = { _ in }) async {
        let transport = GroupControlFakeTransport()
        transport.boardUUID = FakeBoardIdentity.uuid(id)
        transport.facesDocument = facesDocument
        configure(transport)
        _ = await session.connection.connect(using: transport)
        transports[id] = transport
    }

    /// Saves a group of `ids` and makes it the control target.
    @discardableResult
    func target(_ ids: [String], mode: BoardGroup.Mode = .stitched) throws -> BoardGroup {
        let group = groups.create(name: "测试组")
        groups.setMode(id: group.id, mode: mode)
        for id in ids {
            try groups.addMember(groupID: group.id, member: .init(physicalBoardID: FakeBoardIdentity.uuid(id), displayName: id))
        }
        selection.target = .group(group.id)
        return groups.groups.first { $0.id == group.id }!
    }

    func session(_ id: String) -> BoardSession {
        sessions.sessions.first { $0.matchesGroupMember(physicalBoardID: FakeBoardIdentity.uuid(id)) }!
    }

    func connection(_ id: String) -> BoardConnection { session(id).connection }

    func transport(_ id: String) -> GroupControlFakeTransport { transports[id]! }

    /// The frames board `id` was sent on its current link.
    func frames(_ id: String) -> [[UInt8]] { transports[id]!.receivedFrameBytes }
}

/// A frame with one LED lit, to tell frames apart.
func ledFrame(_ led: Int) -> PackedFrame {
    var frame = PackedFrame()
    frame.set(led)
    return frame
}

/// The questions the one-group tests ask, answered over the engines the pool has.
@MainActor
extension BoardGroupPlayback {
    var isPlaying: Bool { engines.values.contains { $0.isPlaying } }
    var isPaused: Bool { engines.values.contains { $0.isPaused } }
    var isStarting: Bool { engines.values.contains { $0.isStarting } }
    var activeGroupID: UUID? { activeGroupIDs.first }
    func debugReanchorNow() async { for engine in engines.values { await engine.debugReanchorNow() } }
}
