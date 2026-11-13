import Foundation

/// What one row of the 连接 list says about its board's link and what it
/// offers: the one action beside the name, and the ⋯ menu's. Apart from the
/// view so the choice between 连接 and 重试 can be tested.
struct BoardRowLink: Equatable {
    /// The trailing control of the row.
    enum Action: Equatable {
        /// A dial is in flight: a spinner, nothing to tap.
        case progress
        case online
        /// Redials the carrier the session last used, and its alternates.
        case retry
        /// Dials the saved record afresh, which also turns automatic
        /// retries back on.
        case connect
        case none
    }

    enum Status: Equatable {
        case online
        case connecting
        case reconnecting(attempt: Int)
        case failed
        case automaticRetryStopped
        case disconnected

        var label: String {
            switch self {
            case .online: BoardConnectionState.connected.linkLabel
            case .connecting: BoardConnectionState.connecting.linkLabel
            case .reconnecting(let attempt): BoardConnectionState.reconnecting(attempt: attempt).linkLabel
            case .failed: BoardConnectionState.failed("").linkLabel
            case .automaticRetryStopped: String(localized: "自动重试已停止")
            case .disconnected: BoardConnectionState.disconnected.linkLabel
            }
        }
    }

    let action: Action
    let status: Status
    let canConnect: Bool
    let canRetry: Bool
    let canStopAutomaticRetry: Bool
    let canDisconnect: Bool

    /// - Parameters:
    ///   - state: the session's link state; `nil` for a saved board not
    ///     dialled since launch.
    ///   - isSaved: the board has a saved record to dial.
    ///   - isDiallingSaved: that record's connect is in flight.
    ///   - canRetry: `BoardConnection.canRetry`, never set while online.
    init(state: BoardConnectionState?, isSaved: Bool, isDiallingSaved: Bool,
         canRetry: Bool, isAutomaticReconnectEnabled: Bool) {
        let isFailed = if case .failed = state { true } else { false }
        let isConnecting = isDiallingSaved || state?.isInProgress == true
        let isOnline = state == .connected && !isConnecting
        canConnect = isSaved && !isConnecting && (state == nil || state == .disconnected || isFailed)
        self.canRetry = canRetry
        canStopAutomaticRetry = canRetry && isAutomaticReconnectEnabled
        canDisconnect = state.map { $0 != .disconnected } ?? false

        action = if isConnecting {
            .progress
        } else if isOnline {
            .online
        } else if canRetry, isFailed || !canConnect {
            // The app gave up on a carrier it still holds, or there is no
            // saved record to dial: go back over that carrier.
            .retry
        } else if canConnect {
            .connect
        } else {
            .none
        }

        // What is happening now comes before why it stopped earlier: a board
        // being redialled by hand after its retries were stopped is connecting.
        status = if isConnecting {
            if case .reconnecting(let attempt) = state { .reconnecting(attempt: attempt) } else { .connecting }
        } else if isOnline {
            .online
        } else if canRetry, !isAutomaticReconnectEnabled {
            .automaticRetryStopped
        } else if isFailed {
            .failed
        } else {
            .disconnected
        }
    }
}

extension BoardRowLink {
    @MainActor
    init(_ board: SettingsBoard, connectingSavedBoardID: String?) {
        let link = board.session?.connection
        self.init(state: link?.connectionState,
                  isSaved: board.saved != nil,
                  isDiallingSaved: board.saved.map { $0.id == connectingSavedBoardID } ?? false,
                  canRetry: link?.canRetry ?? false,
                  isAutomaticReconnectEnabled: link?.isAutomaticReconnectEnabled ?? true)
    }
}
