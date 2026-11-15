import Foundation
import RinaCore

/// The app's one pending confirmation. An explicit action that would take
/// boards out of another mode asks here first; what it does afterwards is
/// decided again on the state at the moment the person answers.
///
/// Only an explicit action reaches this: dragging a draft control, a page
/// appearing or a change of scope never asks and never sends.
@Observable
@MainActor
final class ConfirmationPresenter {
    /// What the dialog shows.
    struct Pending: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        let proceedTitle: String
        /// "Only the boards already in this mode"; nil when there is none
        /// or the action cannot be narrowed.
        let onlyOthersTitle: String?
        /// "Only this board leaves the stitch"; nil unless the boards asked
        /// about are part of a stitch whose other members would go on.
        let leaveTitle: String?
        /// Going ahead stops a whole stitch first (the destructive choice).
        let stopsStitch: Bool
        /// Going ahead may be the Return key's choice: not when it stops a
        /// protected stitch or takes over another device's timeline.
        var proceedIsSafeDefault: Bool { !stopsStitch && conflict.reason != .observedTimeline }
        /// How many answers the dialog offers besides Cancel.
        var answerCount: Int { 1 + (onlyOthersTitle == nil ? 0 : 1) + (leaveTitle == nil ? 0 : 1) }
        fileprivate let page: ContentPage
        fileprivate let request: OutputArbitration.Request
        fileprivate let conflict: OutputArbitration.Conflict
        fileprivate let action: @MainActor () -> Void
        /// A question about the page's own control of a scroll another device
        /// runs: confirming carries out `action` as it stands, with nothing to
        /// arbitrate.
        fileprivate var runsDirectly = false
    }

    private(set) var pending: Pending?
    /// Why a confirmed action was not carried out.
    var notice: String?
    /// How many sheets on screen present the dialog themselves.
    var sheetHosts = 0

    @ObservationIgnored private let scope: PageScope

    init(scope: PageScope) {
        self.scope = scope
    }

    /// Runs `action`, the page's explicit output of `content`, once the
    /// boards it would take out of another mode are agreed to.
    ///
    /// - Parameter canLimit: whether `action` can go to part of the scope.
    ///   It then runs with `BoardOutputContext.memberLimit` set when the
    ///   person chooses the boards already in the mode.
    func perform(_ content: OutputArbitration.Content, on page: ContentPage, canLimit: Bool = true,
                 action: @escaping @MainActor () -> Void) {
        scope.refresh()
        // A connected board that has not said what it is doing cannot be
        // asked about; the page's action waits for it (3.10, "读取中"), for
        // a bounded time, and says so.
        guard !scope.isReading(for: page) else {
            notice = String(localized: "面板正在读取状态，请稍后再试")
            return
        }
        let request = self.request(content, on: page)
        switch OutputArbitration.decide(request, by: .user, in: scope.arbitrationContext()) {
        case .confirm(let conflict):
            // One dialog at a time: a request that would ask while another
            // waits for its answer is dropped.
            guard pending == nil else { return }
            pending = presentation(of: conflict, request: request, page: page, canLimit: canLimit, action: action)
        default:
            action()
        }
    }

    /// "接管…": the person takes control of the scroll another device runs on
    /// `boards`. The page's pause, step and speed then act on it; nothing is
    /// sent until the person agrees.
    func requestTakeOver(boards ids: [String], action: @escaping @MainActor () -> Void) {
        guard pending == nil else { return }
        let title = ids.count == 1
            ? String(localized: "接管这块面板的滚动？")
            : String(localized: "接管 \(ids.count) 块面板的滚动？")
        let conflict = OutputArbitration.Conflict(reason: .observedTimeline, stitches: [], protectedBoards: ids,
                                                  observedBoards: ids, otherBoards: [], options: [.proceed])
        var asked = Pending(
            title: title,
            message: ids.count == 1
                ? String(localized: "它正在滚动另一台设备发来的文字。接管后，这里的暂停、步进和速度会作用于它。")
                : String(localized: "它们正在滚动另一台设备发来的文字。接管后，这里的暂停、步进和速度会作用于它们。"),
            proceedTitle: String(localized: "接管控制"), onlyOthersTitle: nil, leaveTitle: nil, stopsStitch: false,
            page: .text, request: .content(.text, boards: ids), conflict: conflict, action: action)
        asked.runsDirectly = true
        pending = asked
    }

    /// "加入拼接" / "重新加入" on a board that runs another device's timeline:
    /// joining takes it from that run, so it is asked first (D-j).
    func requestJoinOverAnotherDevice(boardID: String, action: @escaping @MainActor () -> Void) {
        guard pending == nil else { return }
        let name = scope.boards.first { $0.id == boardID }?.name ?? boardID
        let conflict = OutputArbitration.Conflict(reason: .observedTimeline, stitches: [], protectedBoards: [boardID],
                                                  observedBoards: [boardID], otherBoards: [], options: [.proceed])
        var asked = Pending(
            title: String(localized: "让“\(name)”加入这个拼接？"),
            message: String(localized: "它正在播放另一台设备的时间线。加入后，那边的播放会被打断。"),
            proceedTitle: String(localized: "加入并接管"), onlyOthersTitle: nil, leaveTitle: nil, stopsStitch: false,
            page: .text, request: .content(.text, boards: [boardID]), conflict: conflict, action: action)
        asked.runsDirectly = true
        pending = asked
    }

    func confirm(_ option: OutputArbitration.Option) {
        guard let asked = pending else { return }
        pending = nil
        if asked.runsDirectly { return asked.action() }
        scope.refresh()
        // The request is rebuilt too: the scope may hold other boards now.
        guard case .content(let content, let boards) = asked.request,
              case .content(_, let current) = request(content, on: asked.page), Set(current) == Set(boards),
              let plan = OutputArbitration.resolve(asked.request, asked: asked.conflict, choosing: option,
                                                   in: scope.arbitrationContext()) else {
            notice = String(localized: "状态已变化，请重试")
            return
        }
        // A board that leaves a stitch by its own output simply takes its
        // lease: the others keep playing. Stopping the whole stitch first
        // is the other way out.
        guard plan.stopsPlayback.isEmpty else {
            let stitches = plan.stopsPlayback
            Task { @MainActor [scope] in
                for id in stitches { await scope.stopStitch(id) }
                asked.action()
            }
            return
        }
        guard option == .onlyOtherBoards else { return asked.action() }
        // Boards that had not reported were never part of the question.
        let unread = scope.boards.filter { $0.mode == .unknown }.map(\.id)
        BoardOutputContext.$memberLimit.withValue(Set(plan.boards + unread)) { asked.action() }
    }

    /// The person declined, the app left the foreground, or the window
    /// that asked went away: nothing is carried out.
    func cancel() {
        pending = nil
    }

    /// The boards whose mode is known. One that has not reported yet is
    /// not asked about; it gets the output with the rest.
    private func request(_ content: OutputArbitration.Content, on page: ContentPage) -> OutputArbitration.Request {
        .content(content, boards: scope.boards.filter { $0.mode != .unknown }.map(\.id))
    }

    private func presentation(of conflict: OutputArbitration.Conflict, request: OutputArbitration.Request,
                              page: ContentPage, canLimit: Bool,
                              action: @escaping @MainActor () -> Void) -> Pending {
        let boards = scope.boards
        let switching = boards.filter { conflict.switchingBoards.contains($0.id) }
        let mode = ModeSwitchText.modeName(page)
        let result = ModeSwitchText.result(page)
        let title: String, message: String
        let protected = boards.filter { conflict.protectedBoards.contains($0.id) }
        let offersLeave = conflict.options.contains(.onlyTheseBoardsLeave)
        let stopsStitch = conflict.reason == .stitchPlaying
        // Members of the stitch that are not part of the question have left it
        // (a text send took them out); only then is confirming a restart.
        let engaged = scope.engagedStitches().filter { conflict.stitches.contains($0.id) }
        let gone = boards.filter { board in
            !conflict.protectedBoards.contains(board.id) && engaged.contains { $0.memberIDs.contains(board.id) }
        }
        let restartsStitch = stopsStitch && !offersLeave && page == .text && !gone.isEmpty
        if conflict.reason == .stitchPlaying || conflict.reason == .observedTimeline {
            let facts = protected.map(ModeSwitchText.fact).joined(separator: String(localized: "，"))
            if conflict.reason == .observedTimeline {
                title = protected.count == 1
                    ? String(localized: "接管这块面板的滚动？")
                    : String(localized: "接管 \(protected.count) 块面板的滚动？")
                message = String(localized: "\(facts)。继续后它们会改为\(result)，对方的播放会被打断。")
            } else if restartsStitch {
                // The text goes to a stitch a board has left: nobody can "leave"
                // it any more, and confirming stops it and plays it again, so
                // the whole stitch restarts (D-k).
                let names = gone.map(\.name).joined(separator: String(localized: "，"))
                title = String(localized: "重新开始拼接？")
                message = gone.count == 1
                    ? String(localized: "“\(names)”已离开拼接。继续后整个拼接会停止，并带着所有面板重新开始。想只让它回到拼接，请先在它所在的行点“重新加入”。")
                    : String(localized: "“\(names)”已离开拼接。继续后整个拼接会停止，并带着所有面板重新开始。想只让它们回到拼接，请先在它们所在的行点“重新加入”。")
            } else if protected.count == 1, let board = protected.first {
                title = String(localized: "让“\(board.name)”离开拼接？")
                message = offersLeave
                    ? String(localized: "它\(ModeSwitchText.activity(of: board))。仅此面板离开：它改为\(result)，其他面板继续拼接。停止整个拼接：所有面板都会停止。")
                    : String(localized: "它\(ModeSwitchText.activity(of: board))。继续后拼接会停止，它改为\(result)。")
            } else {
                title = String(localized: "让 \(protected.count) 块面板离开拼接？")
                message = offersLeave
                    ? String(localized: "\(facts)。仅这些面板离开：它们改为\(result)，其余面板继续拼接。停止整个拼接：所有面板都会停止。")
                    : String(localized: "\(facts)。继续后拼接会停止，它们改为\(result)。")
            }
        } else if switching.count == 1, let board = switching.first {
            title = String(localized: "把“\(board.name)”切换到\(mode)？")
            message = String(localized: "它\(ModeSwitchText.activity(of: board))。继续后会改为\(result)，原来的内容会停止。其他面板不受影响。")
        } else {
            title = String(localized: "把 \(switching.count) 块面板切换到\(mode)？")
            let facts = switching.map(ModeSwitchText.fact).joined(separator: String(localized: "，"))
            message = String(localized: "\(facts)。继续后它们会改为\(result)。")
        }
        let staying = boards.filter { board in
            conflict.otherBoards.contains(board.id) && board.mode.modeGroup == page.modeGroup
        }
        let offersOthers = canLimit && conflict.options.contains(.onlyOtherBoards)
        let proceedTitle: String
        if restartsStitch {
            proceedTitle = String(localized: "重新开始拼接")
        } else if stopsStitch {
            proceedTitle = String(localized: "停止整个拼接")
        } else if conflict.reason == .observedTimeline {
            proceedTitle = ModeSwitchText.switchTitle(page, asks: false, takesOver: true)
        } else {
            proceedTitle = ModeSwitchText.confirmTitle(page, all: switching.count > 1)
        }
        return Pending(
            title: title, message: message, proceedTitle: proceedTitle,
            onlyOthersTitle: offersOthers ? ModeSwitchText.onlyOwnTitle(page, count: staying.count) : nil,
            leaveTitle: offersLeave
                ? (protected.count > 1 ? String(localized: "仅这些面板离开") : String(localized: "仅此面板离开")) : nil,
            stopsStitch: stopsStitch,
            page: page, request: request, conflict: conflict, action: action
        )
    }
}

extension Optional where Wrapped == ConfirmationPresenter {
    /// A view hosted without the presenter (a preview, a test host) has
    /// nobody to ask, and acts at once.
    @MainActor
    func perform(_ content: OutputArbitration.Content, on page: ContentPage, canLimit: Bool = true,
                 action: @escaping @MainActor () -> Void) {
        if let self { self.perform(content, on: page, canLimit: canLimit, action: action) } else { action() }
    }
}

/// The pages' explicit output actions, each with the content it puts on a
/// board and the page whose mode it needs. A page asks the presenter with
/// one of these instead of spelling out the pair, so the test of "every page
/// asks first" runs the same request the page's button runs.
enum PageAction: CaseIterable {
    case sendText, startLipSync, playVideo, playPerformance, showFace, stepFace

    var content: OutputArbitration.Content {
        switch self {
        case .sendText: .text
        case .startLipSync: .lipSync
        case .playVideo: .video
        case .playPerformance: .performance
        case .showFace: .face
        case .stepFace: .faceStep
        }
    }

    var page: ContentPage {
        switch self {
        case .sendText: .text
        case .startLipSync: .lipSync
        case .playVideo: .video
        case .playPerformance: .performance
        case .showFace, .stepFace: .control
        }
    }

    /// A group plays text as a whole, so it cannot be narrowed to the boards
    /// already scrolling.
    var canLimit: Bool { self != .sendText }
}

extension ConfirmationPresenter {
    /// The page's button: asks first when boards in scope are in another
    /// mode, then runs `run`.
    func request(_ action: PageAction, run: @escaping @MainActor () -> Void) {
        perform(action.content, on: action.page, canLimit: action.canLimit, action: run)
    }
}

extension Optional where Wrapped == ConfirmationPresenter {
    @MainActor
    func requestJoinOverAnotherDevice(boardID: String, action: @escaping @MainActor () -> Void) {
        if let self { self.requestJoinOverAnotherDevice(boardID: boardID, action: action) } else { action() }
    }

    /// Nobody to ask (a preview, a test host): takes over at once.
    @MainActor
    func requestTakeOver(boards ids: [String], action: @escaping @MainActor () -> Void) {
        if let self { self.requestTakeOver(boards: ids, action: action) } else { action() }
    }

    @MainActor
    func request(_ action: PageAction, run: @escaping @MainActor () -> Void) {
        perform(action.content, on: action.page, canLimit: action.canLimit, action: run)
    }
}
