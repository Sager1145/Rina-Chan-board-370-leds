import SwiftUI
import RinaCore

/// One row per member of the targeted group, in slot order: name,
/// connection state (with a "连接" button that kicks `GroupAutoConnector` for
/// just that member while it's offline), battery (+ charging indicator), the
/// board's mode badge, the last content send that board refused if any, and
/// where its settings differ from what was asked (user requirements:
/// "显示所有板子的电池信息", "界面显示所有板子的信息",
/// "需要显示多条电池信息，连接信息"). The members are peers: no row is marked
/// as the one the others follow. Shown at the top of the Control
/// Center's status section in place of the single-board connection/battery
/// rows.
///
/// Member lookup goes through `BoardGroupCoordinator.session(for:)`/
/// `status(for:)`, the same path `BoardControlCenterView.groupMemberRow` and
/// `BoardGroupEditorView.memberRow` already use — `BoardGroup.Member
/// .physicalBoardID` is the stable per-board identity, not a live
/// `BoardSession.boardID` (a BLE UUID/host).
struct GroupMemberStatusList: View {
    let group: BoardGroup

    @Environment(BoardGroupPlayback.self) private var coordinator
    @Environment(GroupAutoConnector.self) private var autoConnector
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ForEach(Array(group.members.enumerated()), id: \.element.physicalBoardID) { index, member in
            row(index: index, member: member)
        }
    }

    @ViewBuilder
    private func row(index: Int, member: BoardGroup.Member) -> some View {
        let connection = coordinator.session(for: member)?.connection
        let status = coordinator.status(for: member, in: group.id)
        let name = connection?.deviceName ?? member.displayName
        let error = connection.flatMap { $0.arbiter.sendError(on: $0) }

        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                header(index: index, name: name)
                statusLine(status, connection: connection, member: member)
                actionButton(connection: connection, member: member)
                JoinStitchButton(boardID: member.physicalBoardID, groupID: group.id, showsProgress: false)
                batteryLine(connection, member: member)
                errorLine(error)
                BoardSettingDifferences(boardID: member.physicalBoardID)
            }
        } else {
            // The state and the action sit beside the lines, both centred on
            // the row; the action's standard-size tap target is a hit area
            // only and adds no height.
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    header(index: index, name: name)
                    JoinStitchButton(boardID: member.physicalBoardID, groupID: group.id, showsProgress: false)
                    batteryLine(connection, member: member)
                    errorLine(error)
                    BoardSettingDifferences(boardID: member.physicalBoardID)
                }
                Spacer(minLength: 8)
                statusLine(status, connection: connection, member: member)
                    .multilineTextAlignment(.trailing)
                actionButton(connection: connection, member: member)
            }
        }
    }

    private func header(index: Int, name: String) -> some View {
        Text("\(index + 1). \(name)")
            .lineLimit(1)
            .truncationMode(.middle)
    }

    /// Connection state text — "连接中"/"已连接"/"离线"/etc. Once actually
    /// connected it falls back to the coordinator's richer play-state text
    /// ("播放中"/"上传中 N%"/etc).
    private func statusLine(_ status: BoardGroupCoordinator.MemberStatus, connection: BoardConnection?, member: BoardGroup.Member) -> some View {
        Text(connectionStateText(status: status, connection: connection, member: member))
            .font(.caption)
            .foregroundStyle(BoardGroupStatusFormatting.color(status))
            // A long state ("limit reached, disconnect one first", a set's
            // name) wraps and wins the width over the board name.
            .fixedSize(horizontal: false, vertical: true)
            .layoutPriority(1)
    }

    /// "断开" while connected (calls the same user-disconnect path as the
    /// single-board Control Center, so `GroupAutoConnector` stops redialing
    /// this member), or "连接" while offline, which kicks `GroupAutoConnector`
    /// for just this member instead of waiting out its backoff (user
    /// requirement: "需要显示多条电池信息，连接信息"). No button while a
    /// connect is already in flight.
    @ViewBuilder
    private func actionButton(connection: BoardConnection?, member: BoardGroup.Member) -> some View {
        switch connection?.connectionState {
        case .connected:
            RowActionButton("断开", role: .destructive) {
                connection?.disconnect(userInitiated: true)
            }
        case .disconnected, .failed, nil:
            RowActionButton("连接") {
                autoConnector.connectNow(member)
            }
        case .connecting, .reconnecting:
            // Keeps the button's place, so the row's lines do not shift
            // when the connection settles.
            RowActionButton("断开") {}
                .hidden()
        }
    }

    private func connectionStateText(status: BoardGroupCoordinator.MemberStatus, connection: BoardConnection?, member: BoardGroup.Member) -> String {
        switch connection?.connectionState {
        case .connected: return BoardGroupStatusFormatting.text(status)
        case .connecting, .reconnecting: return String(localized: "连接中")
        case .disconnected, .failed, nil:
            if autoConnector.isHotspotOnlyMember(member) { return String(localized: "热点直连的板需手动连接") }
            if autoConnector.isRefusedAtLimit(member) { return String(localized: "已达连接上限，请先断开一块") }
            if autoConnector.hasGivenUp(member) { return String(localized: "连接失败，点击重试") }
            return String(localized: "未连接")
        }
    }

    @ViewBuilder
    private func batteryLine(_ connection: BoardConnection?, member: BoardGroup.Member) -> some View {
        if let connection {
            // The mode badge sits here, not beside the name: the name row is
            // already tight on a phone.
            HStack(spacing: 8) {
                BoardBatteryLabel(reading: connection.batteryReading,
                                  charging: connection.isBatteryCharging,
                                  connectionState: connection.connectionState)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                BoardModeBadge(boardID: member.physicalBoardID)
            }
        }
    }

    @ViewBuilder
    private func errorLine(_ error: String?) -> some View {
        if let error {
            Text(error)
                .font(.caption2)
                .foregroundStyle(.red)
        }
    }
}

/// "加入拼接" / "重新加入" for one board while its stitch plays (B2): the
/// board joins at the position the others show now, and nothing else is
/// restarted. The button names what it does, so no dialog follows, except for
/// a board that runs another device's timeline, which it asks about first. Shows the
/// upload progress while it runs, and nothing when there is nothing to offer.
struct JoinStitchButton: View {
    let boardID: String
    /// The set whose list shows the button; nil on a line without a set.
    var groupID: UUID?
    /// False where the line beside it already shows the upload progress.
    var showsProgress = true

    @Environment(BoardGroupPlayback.self) private var coordinator
    @Environment(ConfirmationPresenter.self) private var confirmations: ConfirmationPresenter?

    var body: some View {
        switch coordinator.joinOffer(boardID: boardID, in: groupID) {
        case .join?:
            button(String(localized: "加入拼接"))
        case .rejoin?:
            button(String(localized: "重新加入"))
        case .joining(let progress)? where showsProgress:
            Text(BoardGroupStatusFormatting.text(.uploading(progress: progress)))
                .font(.caption)
                .foregroundStyle(.orange)
                .accessibilityIdentifier("board.join.progress")
                .statusProbe("joinProgress")
        case .joining?, nil:
            EmptyView()
        }
    }

    private func button(_ title: String) -> some View {
        Button(title) {
            // A board on another device's timeline is taken from it: ask first.
            let join = { @MainActor in Task { await coordinator.join(boardID: boardID, in: groupID) } }
            if coordinator.joinTakesOverAnotherDevice(boardID: boardID, in: groupID) {
                confirmations.requestJoinOverAnotherDevice(boardID: boardID) { _ = join() }
            } else {
                _ = join()
            }
        }
        .font(.caption)
        .buttonStyle(.borderless)
        .accessibilityIdentifier("board.join")
        .statusProbe("joinButton")
    }
}
