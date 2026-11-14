import XCTest
@testable import RinaCore

/// One test per row of table 3.4 of the global multi-board design
/// (`docs/superpowers/specs/2026-11-12-global-multiboard-design.zh-CN.md`),
/// named by row number, followed by the rules the table leans on.
///
/// Three rows are not decisions of `OutputArbitration` (no request asks the
/// table about them) and are tested where they live: row 30, stopping never
/// asks (`ModeSwitchConfirmationTests`, `SyncedAutoCycleTests`); row 31, the
/// Settings maintenance actions (`SettingsNavigationTests`); row 33, a press
/// on a board's own buttons (`PeerSettingsDispatcherTests`,
/// `SyncedAutoCycleTests`).
final class OutputArbitrationTests: XCTestCase {
    private typealias A = OutputArbitration

    private let stage = EngagedStitch(id: UUID(), memberIDs: ["A", "B", "C"])

    /// A, B and C form the stitch "stage" in `phase`; D and E are free boards.
    private func context(_ phase: A.StitchPhase, d: A.BoardMode = .idle, e: A.BoardMode = .idle) -> A.Context {
        A.Context(
            modes: [
                "A": .stitched(slot: 0, phase: phase), "B": .stitched(slot: 1, phase: phase),
                "C": .stitched(slot: 2, phase: phase), "D": d, "E": e,
            ],
            stitches: [stage]
        )
    }

    private let locked: [A.StitchPhase] = [.preparing, .playing, .paused]
    private let allPhases: [A.StitchPhase] = [.standby, .preparing, .playing, .paused, .ended]
    private let otherContent: [A.Content] = [.face, .faceStep, .auto, .liveStream, .lipSync, .performance, .video, .debug]
    private let freeModes: [A.BoardMode] = [
        .idle, .manualFace, .auto, .liveStream, .textScroll, .syncedText, .performance, .video, .lipSync, .debug,
    ]

    private func conflict(_ decision: A.Decision, file: StaticString = #filePath, line: UInt = #line) -> A.Conflict? {
        guard case .confirm(let conflict) = decision else {
            XCTFail("expected a confirmation, got \(decision)", file: file, line: line)
            return nil
        }
        return conflict
    }

    /// The plan for confirming `option` in `now`, of the confirmation the
    /// request raised in `asked` (the same state unless given).
    private func confirmed(_ request: A.Request, choosing option: A.Option, in now: A.Context,
                           askedIn asked: A.Context? = nil, file: StaticString = #filePath,
                           line: UInt = #line) -> A.Plan? {
        guard let conflict = conflict(A.decide(request, by: .user, in: asked ?? now), file: file, line: line) else {
            return nil
        }
        return A.resolve(request, asked: conflict, choosing: option, in: now)
    }

    // MARK: - Table 3.4

    func testRow01ChangingSelectionSendsNothingAndNeverAsks() {
        for phase in allPhases {
            XCTAssertEqual(A.decide(.changeSelection, by: .user, in: context(phase, d: .video)),
                           .proceed(A.Plan(boards: [])))
        }
    }

    func testRow02FaceReachesEveryRequestedBoardAndEndsOldActivityOnlyThere() {
        for content in [A.Content.face, .faceStep] {
            for mode in [A.BoardMode.idle, .manualFace, .auto, .liveStream] {
                let ctx = context(.standby, d: mode, e: .video)
                let busy = mode == .idle || mode == .manualFace ? [] : ["D"]
                // E's video is not named, so it is not touched.
                XCTAssertEqual(A.decide(.content(content, boards: ["D"]), by: .user, in: ctx),
                               .proceed(A.Plan(boards: ["D"], interrupted: busy)), "\(content) over \(mode)")
            }
        }
    }

    func testRow03AutoStartsWithoutAskingOnOneOrSeveralBoards() {
        let ctx = context(.standby, d: .liveStream, e: .manualFace)
        XCTAssertEqual(A.decide(.content(.auto, boards: ["D"]), by: .user, in: ctx),
                       .proceed(A.Plan(boards: ["D"], interrupted: ["D"])))
        XCTAssertEqual(A.decide(.content(.auto, boards: ["D", "E"]), by: .user, in: ctx),
                       .proceed(A.Plan(boards: ["D", "E"], interrupted: ["D"])))
    }

    func testRow04NewActivityBindsToItsBoardsOnly() {
        // Each board is already in the mode group of what it is sent.
        let sameGroup: [(A.Content, A.BoardMode)] = [
            (.text, .textScroll), (.text, .syncedText), (.lipSync, .lipSync), (.performance, .performance),
            (.video, .video), (.liveStream, .auto),
        ]
        for (content, mode) in sameGroup {
            let ctx = context(.playing, d: mode, e: .video)
            // The playing stitch and E's video are outside the request.
            XCTAssertEqual(A.decide(.content(content, boards: ["D"]), by: .user, in: ctx),
                           .proceed(A.Plan(boards: ["D"], interrupted: ["D"])), "\(content)")
        }
    }

    func testRow05SettingsNeverAskAndGoToTheWholeStitch() {
        for phase in allPhases {
            let ctx = context(phase, d: .video)
            XCTAssertEqual(A.decide(.setting(boards: ["D", "B"]), by: .user, in: ctx),
                           .proceed(A.Plan(boards: ["D", "A", "B", "C"])), "\(phase)")
            XCTAssertEqual(A.decide(.setting(boards: ["A", "B", "C"]), by: .automatic, in: ctx),
                           .proceed(A.Plan(boards: ["A", "B", "C"])), "\(phase)")
        }
    }

    func testRow06ContentToAnIdleStitchGoesToAllMembersAndKeepsItEngaged() {
        let whole = A.Plan(boards: ["A", "B", "C"])
        for phase in [A.StitchPhase.standby, .ended] {
            for content in otherContent + [.text] {
                let request = A.Request.content(content, boards: ["A", "B", "C"])
                let decision = A.decide(request, by: .user, in: context(phase))
                if content.modeGroup == .face {
                    XCTAssertEqual(decision, .proceed(whole), "\(content) in \(phase)")
                    continue
                }
                // Never asked because of the stitch, which shows a face
                // while it is not scrolling; asked once for the mode switch.
                XCTAssertEqual(conflict(decision), A.Conflict(
                    reason: .modeSwitch, stitches: [], protectedBoards: ["A", "B", "C"],
                    switchingBoards: ["A", "B", "C"], otherBoards: [], options: [.proceed]
                ), "\(content) in \(phase)")
                XCTAssertEqual(confirmed(request, choosing: .proceed, in: context(phase)), whole)
            }
        }
    }

    func testRow07StitchResendAndTransportActOnTheWholeStitchWithoutAsking() {
        for phase in locked {
            let whole = A.Decision.proceed(A.Plan(boards: ["A", "B", "C"]))
            XCTAssertEqual(A.decide(.content(.text, boards: ["C", "A", "B"]), by: .user, in: context(phase)), whole)
            XCTAssertEqual(A.decide(.stitchTransport(stage.id), by: .user, in: context(phase)), whole)
            XCTAssertEqual(A.decide(.stitchTransport(stage.id), by: .watch, in: context(phase)), whole)
        }
    }

    func testRow08StoppingTheStitchItselfIsNotConfirmed() {
        for phase in [A.StitchPhase.playing, .paused] {
            guard case .proceed(let plan) = A.decide(.stitchTransport(stage.id), by: .user, in: context(phase)) else {
                return XCTFail("stop must not ask in \(phase)")
            }
            XCTAssertEqual(plan.boards, ["A", "B", "C"])
            XCTAssertTrue(plan.dissolves.isEmpty, "the stitch stays engaged")
        }
    }

    func testRow09OtherContentToAWholeRunningStitchAsksThenStopsPlaybackAndKeepsTheStitch() {
        for phase in locked {
            for content in otherContent {
                let request = A.Request.content(content, boards: ["A", "B", "C"])
                let asked = conflict(A.decide(request, by: .user, in: context(phase)))
                XCTAssertEqual(asked, A.Conflict(
                    reason: .stitchPlaying, stitches: [stage.id], protectedBoards: ["A", "B", "C"], otherBoards: [],
                    options: [.proceed]
                ), "\(content) in \(phase)")
                XCTAssertEqual(confirmed(request, choosing: .proceed, in: context(phase)),
                               A.Plan(boards: ["A", "B", "C"], stopsPlayback: [stage.id]))
            }
        }
    }

    func testRow10RunningStitchPlusOtherBoardsOffersThreeWays() {
        for phase in locked {
            let ctx = context(phase, d: .video)
            let request = A.Request.content(.face, boards: ["A", "B", "C", "D", "E"])
            let asked = conflict(A.decide(request, by: .user, in: ctx))
            XCTAssertEqual(asked, A.Conflict(
                reason: .stitchPlaying, stitches: [stage.id], protectedBoards: ["A", "B", "C"],
                switchingBoards: ["D"], otherBoards: ["D", "E"], options: [.proceed, .onlyOtherBoards]
            ))
            XCTAssertEqual(confirmed(request, choosing: .proceed, in: ctx), A.Plan(
                boards: ["A", "B", "C", "D", "E"], interrupted: ["D"], stopsPlayback: [stage.id]
            ))
            XCTAssertEqual(confirmed(request, choosing: .onlyOtherBoards, in: ctx),
                           A.Plan(boards: ["D", "E"], interrupted: ["D"]))
        }
        // Text across the stitch and other boards is synced text, not the
        // stitch's own playback, so it asks too.
        XCTAssertNotNil(conflict(A.decide(.content(.text, boards: ["A", "B", "C", "D"]), by: .user,
                                          in: context(.playing))))
    }

    /// Text to a whole stitch is its own playback only while every member is
    /// still in it; a member that left for a face is switched back, so it asks.
    func testTextToAWholeStitchWithAMemberThatLeftAsksButAnOfflineOneDoesNot() {
        let leftModes: [String: A.BoardMode] = [
            "A": .manualFace, "B": .stitched(slot: 1, phase: .playing), "C": .stitched(slot: 2, phase: .playing),
        ]
        let left = A.Context(modes: leftModes, stitches: [stage])
        let request = A.Request.content(.text, boards: ["A", "B", "C"])
        let asked = conflict(A.decide(request, by: .user, in: left))
        XCTAssertEqual(asked?.protectedBoards, ["B", "C"])
        XCTAssertEqual(asked?.switchingBoards, ["A"])
        XCTAssertFalse(asked?.options.contains(.onlyTheseBoardsLeave) ?? true)
        var modes = leftModes
        modes["A"] = .offline
        guard case .proceed = A.decide(request, by: .user, in: A.Context(modes: modes, stitches: [stage])) else {
            return XCTFail("an offline member has not left the stitch")
        }
    }

    func testRow11UnstitchingAlwaysAsksEvenInStandby() {
        for phase in allPhases {
            let asked = conflict(A.decide(.unstitch(stage.id), by: .user, in: context(phase)))
            XCTAssertEqual(asked?.reason, .unstitch)
            XCTAssertEqual(asked?.protectedBoards, ["A", "B", "C"])
            XCTAssertEqual(asked?.options, [.proceed])
            XCTAssertEqual(confirmed(.unstitch(stage.id), choosing: .proceed, in: context(phase)), A.Plan(
                boards: ["A", "B", "C"], stopsPlayback: phase.locksOutput ? [stage.id] : [], dissolves: [stage.id]
            ), "\(phase)")
        }
    }

    func testRow12OneMemberLeavingAsksAndLeavesTheRestPlaying() {
        for phase in [A.StitchPhase.playing, .paused] {
            let asked = conflict(A.decide(.leaveStitch(board: "B"), by: .user, in: context(phase)))
            XCTAssertEqual(asked?.reason, .memberLeaves)
            XCTAssertEqual(asked?.protectedBoards, ["B"])
            XCTAssertEqual(confirmed(.leaveStitch(board: "B"), choosing: .proceed, in: context(phase)),
                           A.Plan(boards: ["B"], leaving: ["B"]))
        }
        // Nothing is running to step out of.
        XCTAssertEqual(A.decide(.leaveStitch(board: "B"), by: .user, in: context(.standby)),
                       .refuse([A.Refusal(reason: .notApplicable, boards: ["B"])]))
    }

    func testRow13RemovingAMemberOrDeletingTheLayoutAsksInEveryPhase() {
        for phase in allPhases {
            let stops = phase.locksOutput ? [stage.id] : []
            for request in [A.Request.removeMember(board: "B"), .forgetBoard("B")] {
                let asked = conflict(A.decide(request, by: .user, in: context(phase)))
                XCTAssertEqual(asked?.reason, .removal)
                XCTAssertEqual(asked?.protectedBoards, ["B"])
                // The member leaves; the remaining members stay stitched and
                // keep playing: the plan stops nothing.
                XCTAssertEqual(confirmed(request, choosing: .proceed, in: context(phase)),
                               A.Plan(boards: ["B"], leaving: phase.locksOutput ? ["B"] : []), "\(phase)")
            }
            XCTAssertEqual(conflict(A.decide(.deleteLayout(stage.id), by: .user, in: context(phase)))?.reason, .removal)
            XCTAssertEqual(confirmed(.deleteLayout(stage.id), choosing: .proceed, in: context(phase)),
                           A.Plan(boards: ["A", "B", "C"], stopsPlayback: stops, dissolves: [stage.id]), "\(phase)")
        }
        // A board outside every stitch is forgotten without a question.
        XCTAssertEqual(A.decide(.forgetBoard("D"), by: .user, in: context(.playing)),
                       .proceed(A.Plan(boards: ["D"])))
    }

    func testRow14ReorderingOrRespacingAPlayingStitchReplaysWithoutAsking() {
        XCTAssertEqual(A.decide(.editStitchLayout(stage.id), by: .user, in: context(.playing)),
                       .proceed(A.Plan(boards: ["A", "B", "C"])))
    }

    func testRow15DisconnectingARunningMemberAsks() {
        for phase in [A.StitchPhase.playing, .paused] {
            let asked = conflict(A.decide(.disconnect(board: "B"), by: .user, in: context(phase)))
            XCTAssertEqual(asked?.reason, .memberDisconnects)
            // Only that board is disconnected; nothing is stopped.
            XCTAssertEqual(confirmed(.disconnect(board: "B"), choosing: .proceed, in: context(phase)),
                           A.Plan(boards: ["B"]))
        }
        XCTAssertEqual(A.decide(.disconnect(board: "B"), by: .user, in: context(.standby)),
                       .proceed(A.Plan(boards: ["B"])))
        XCTAssertEqual(A.decide(.disconnect(board: "D"), by: .user, in: context(.playing)),
                       .proceed(A.Plan(boards: ["D"])))
    }

    func testRow16MaintenanceOnALockedMemberAsks() {
        for kind in [A.Maintenance.reboot, .firmwareUpdate, .switchTransport, .changeWiFi] {
            for phase in locked {
                let request = A.Request.maintenance(kind, board: "B")
                XCTAssertEqual(conflict(A.decide(request, by: .user, in: context(phase)))?.reason, .memberMaintenance)
                XCTAssertEqual(confirmed(request, choosing: .proceed, in: context(phase)), A.Plan(boards: ["B"]))
            }
            XCTAssertEqual(A.decide(.maintenance(kind, board: "B"), by: .user, in: context(.standby)),
                           .proceed(A.Plan(boards: ["B"])))
        }
    }

    func testRow17RenamingOrEditingAMembersFacesNeverAsks() {
        for phase in allPhases {
            XCTAssertEqual(A.decide(.boardMetadata(board: "B"), by: .user, in: context(phase)),
                           .proceed(A.Plan(boards: ["B"])))
        }
    }

    func testRow18ApplyingAFaceToOneMemberOfAPlayingStitchAlsoOffersLettingOnlyItLeave() {
        let request = A.Request.content(.face, boards: ["B"])
        let asked = conflict(A.decide(request, by: .user, in: context(.playing)))
        XCTAssertEqual(asked, A.Conflict(
            reason: .stitchPlaying, stitches: [stage.id], protectedBoards: ["B"], otherBoards: [],
            options: [.proceed, .onlyTheseBoardsLeave]
        ))
        XCTAssertEqual(confirmed(request, choosing: .proceed, in: context(.playing)),
                       A.Plan(boards: ["B"], stopsPlayback: [stage.id]))
        XCTAssertEqual(confirmed(request, choosing: .onlyTheseBoardsLeave, in: context(.playing)),
                       A.Plan(boards: ["B"], leaving: ["B"]))
        // Hidden once the request covers every member (row 9).
        let whole = conflict(A.decide(.content(.face, boards: ["A", "B", "C"]), by: .user, in: context(.playing)))
        XCTAssertEqual(whole?.options, [.proceed])
    }

    func testRow19StitchingBusyBoardsDoesNotAskAndListsWhatWillStop() {
        let ctx = A.Context(modes: ["D": .video, "E": .idle, "F": .auto])
        XCTAssertEqual(A.decide(.formStitch(boards: ["D", "E", "F"]), by: .user, in: ctx),
                       .proceed(A.Plan(boards: ["D", "E", "F"], interrupted: ["D", "F"])))
    }

    func testRow20StitchingABoardOutOfAnotherStitchAsksFirst() {
        for phase in allPhases {
            let request = A.Request.formStitch(boards: ["B", "D"])
            let asked = conflict(A.decide(request, by: .user, in: context(phase, d: .video)))
            XCTAssertEqual(asked, A.Conflict(
                reason: .removal, stitches: [stage.id], protectedBoards: ["B"], otherBoards: [], options: [.proceed]
            ))
            // B leaves the old stitch, whose other members go on (row 13).
            XCTAssertEqual(confirmed(request, choosing: .proceed, in: context(phase, d: .video)), A.Plan(
                boards: ["B", "D"], interrupted: ["D"], leaving: phase.locksOutput ? ["B"] : []
            ), "\(phase)")
        }
    }

    func testRow21MemberTakenByAButtonOrAnotherDeviceLeavesAndIsNotPulledBack() {
        let left = A.memberState(.active, after: .leftTimeline)
        XCTAssertEqual(left, .left(linked: true))
        // Neither a link flap nor time brings it back; only "rejoin" does.
        let away = A.memberState(left, after: .linkLost)
        XCTAssertEqual(away, .left(linked: false))
        XCTAssertEqual(A.memberState(away, after: .linkRestored), .left(linked: true))
        XCTAssertEqual(A.memberState(left, after: .rejoinRequested), .active)
    }

    func testRejoinAskedWhileTheMemberIsOfflineWaitsForItsLink() {
        var state = A.memberState(.active, after: .leftTimeline)
        state = A.memberState(state, after: .linkLost)
        state = A.memberState(state, after: .rejoinRequested)
        // Not active while unreachable; it comes back like any dropped member.
        XCTAssertEqual(state, .dropped)
        XCTAssertEqual(A.memberState(state, after: .linkRestored), .active)
    }

    func testRow22DroppedMemberRejoinsByItselfWhenItsLinkReturns() {
        let dropped = A.memberState(.active, after: .linkLost)
        XCTAssertEqual(dropped, .dropped)
        XCTAssertEqual(A.memberState(dropped, after: .linkRestored), .active)
    }

    func testRow23WatchRequestThatWouldInterruptAStitchIsRefusedForThePhone() {
        for phase in locked {
            XCTAssertEqual(A.decide(.content(.face, boards: ["A", "B", "C"]), by: .watch, in: context(phase)),
                           .refuse([A.Refusal(reason: .confirmOnPhone, boards: ["A", "B", "C"])]))
            XCTAssertEqual(A.decide(.content(.auto, boards: ["A", "B", "C", "D"]), by: .watch, in: context(phase)),
                           .refuse([A.Refusal(reason: .confirmOnPhone, boards: ["A", "B", "C"])]))
        }
        // No interruption, no refusal.
        XCTAssertEqual(A.decide(.content(.face, boards: ["D"]), by: .watch, in: context(.playing)),
                       .proceed(A.Plan(boards: ["D"])))
    }

    func testRow24BoardOnAnotherDevicesTimelineIsProtected() {
        let ctx = A.Context(modes: ["B": .observedTimeline, "D": .idle])
        let request = A.Request.content(.face, boards: ["B"])
        XCTAssertEqual(conflict(A.decide(request, by: .user, in: ctx)), A.Conflict(
            reason: .observedTimeline, stitches: [], protectedBoards: ["B"], observedBoards: ["B"],
            otherBoards: [], options: [.proceed]
        ))
        XCTAssertEqual(confirmed(request, choosing: .proceed, in: ctx), A.Plan(boards: ["B"]))
        XCTAssertEqual(A.decide(request, by: .automatic, in: ctx),
                       .refuse([A.Refusal(reason: .protected, boards: ["B"])]))
    }

    func testRow25AutomaticRequestTouchingALockedStitchIsRefusedSilently() {
        for phase in locked {
            for content in otherContent + [.text] {
                XCTAssertEqual(A.decide(.content(content, boards: ["A", "B", "C"]), by: .automatic, in: context(phase)),
                               .refuse([A.Refusal(reason: .protected, boards: ["A", "B", "C"])]), "\(content) in \(phase)")
            }
            // Decided per board: D gets the face, B's row gets the reason.
            XCTAssertEqual(A.decide(.content(.face, boards: ["D", "B"]), by: .automatic, in: context(phase)),
                           .proceed(A.Plan(boards: ["D"], skipped: [A.Refusal(reason: .protected, boards: ["B"])])))
        }
    }

    func testRow26ContentAcrossModeGroupsAsksOnceAndTouchesOnlyTheBoardsNamed() {
        // Every content kind against a board in each other mode group.
        let modes: [A.BoardMode] = [.idle, .manualFace, .auto, .liveStream, .textScroll, .syncedText,
                                    .performance, .video, .lipSync, .debug]
        for content in otherContent + [.text] {
            for mode in modes where mode.modeGroup != content.modeGroup {
                let ctx = context(.playing, d: mode, e: .video)
                let request = A.Request.content(content, boards: ["D"])
                XCTAssertEqual(conflict(A.decide(request, by: .user, in: ctx)), A.Conflict(
                    reason: .modeSwitch, stitches: [], protectedBoards: ["D"], switchingBoards: ["D"],
                    otherBoards: [], options: [.proceed]
                ), "\(content) over \(mode)")
                // The playing stitch and E's video are not named, so they go on.
                XCTAssertEqual(confirmed(request, choosing: .proceed, in: ctx),
                               A.Plan(boards: ["D"], interrupted: ctx.mode(of: "D").tier == .t0 ? [] : ["D"]))
            }
        }
    }

    func testRow26OneConnectedBoardSwitchesModeWithoutAsking() {
        for content in otherContent + [.text] {
            let mode: A.BoardMode = content.modeGroup == .video ? .textScroll : .video
            XCTAssertEqual(A.decide(.content(content, boards: ["D"]), by: .user, in: A.Context(modes: ["D": mode])),
                           .proceed(A.Plan(boards: ["D"], interrupted: ["D"])), "\(content)")
            // Offline boards are not connected: they do not bring the question back.
            let offline = A.Context(modes: ["D": mode, "E": .offline])
            XCTAssertEqual(A.decide(.content(content, boards: ["D"]), by: .user, in: offline),
                           .proceed(A.Plan(boards: ["D"], interrupted: ["D"])), "\(content)")
            // A second connected board, even one out of scope, brings the question back.
            let two = A.Context(modes: ["D": mode], connectedBoardCount: 2)
            XCTAssertNotNil(conflict(A.decide(.content(content, boards: ["D"]), by: .user, in: two)))
            let other = A.Context(modes: ["D": mode, "E": .manualFace])
            XCTAssertNotNil(conflict(A.decide(.content(content, boards: ["D"]), by: .user, in: other)))
        }
    }

    func testOneConnectedBoardDoesNotWeakenStitchProtection() {
        var ctx = context(.playing)
        ctx.connectedBoardCount = 1
        XCTAssertEqual(conflict(A.decide(.content(.video, boards: ["A", "B", "C"]), by: .user, in: ctx))?.reason,
                       .stitchPlaying)
    }

    func testRow27MixedScopeOffersAllOrOnlyTheBoardsAlreadyInTheMode() {
        let ctx = A.Context(modes: ["B": .manualFace, "D": .lipSync, "E": .textScroll, "F": .offline])
        let request = A.Request.content(.text, boards: ["B", "D", "E", "F"])
        XCTAssertEqual(conflict(A.decide(request, by: .user, in: ctx)), A.Conflict(
            reason: .modeSwitch, stitches: [], protectedBoards: ["B", "D"], switchingBoards: ["B", "D"],
            otherBoards: ["E", "F"], options: [.proceed, .onlyOtherBoards]
        ))
        XCTAssertEqual(confirmed(request, choosing: .proceed, in: ctx),
                       A.Plan(boards: ["B", "D", "E", "F"], interrupted: ["D", "E"]))
        XCTAssertEqual(confirmed(request, choosing: .onlyOtherBoards, in: ctx),
                       A.Plan(boards: ["E", "F"], interrupted: ["E"]))
        // No board is in the mode yet: there is nothing to send "only" to.
        let none = A.Context(modes: ["B": .manualFace, "D": .lipSync, "F": .offline])
        XCTAssertEqual(conflict(A.decide(.content(.text, boards: ["B", "D", "F"]), by: .user, in: none))?.options,
                       [.proceed])
    }

    func testRow28PlayingStitchAndOtherModeBoardsMakeOneConfirmation() {
        // The stitch's template wins; the mode switch is one more fact in it.
        let ctx = context(.playing, d: .video, e: .manualFace)
        let asked = conflict(A.decide(.content(.lipSync, boards: ["A", "B", "C", "D", "E"]), by: .user, in: ctx))
        XCTAssertEqual(asked?.reason, .stitchPlaying)
        XCTAssertEqual(asked?.protectedBoards, ["A", "B", "C"])
        XCTAssertEqual(asked?.switchingBoards, ["D", "E"])
    }

    func testRow29ImplicitSourcesNeverTakeABoardIntoAnotherModeGroup() {
        let ctx = A.Context(modes: ["B": .manualFace, "D": .textScroll, "E": .idle])
        // Live preview frames, a restore on appear, a resume after connect.
        XCTAssertEqual(A.decide(.content(.text, boards: ["B", "E"]), by: .automatic, in: ctx),
                       .refuse([A.Refusal(reason: .otherMode, boards: ["B", "E"])]))
        XCTAssertEqual(A.decide(.content(.video, boards: ["E"]), by: .automatic, in: ctx),
                       .refuse([A.Refusal(reason: .otherMode, boards: ["E"])]))
        // The board already in the mode is not held back by the others.
        XCTAssertEqual(A.decide(.content(.face, boards: ["B", "D", "E"]), by: .automatic, in: ctx),
                       .proceed(A.Plan(boards: ["B", "E"], skipped: [A.Refusal(reason: .outranked, boards: ["D"])])))
    }

    func testRow32WatchFaceCommandAcrossModeGroupsIsAskedOnTheWatch() {
        let ctx = context(.standby, d: .textScroll)
        for content in [A.Content.face, .faceStep, .auto] {
            XCTAssertEqual(conflict(A.decide(.content(content, boards: ["D"]), by: .watch, in: ctx))?.reason,
                           .modeSwitch, "\(content)")
        }
    }

    func testModeSwitchConfirmedLateDoesNoMoreThanWasAsked() {
        let request = A.Request.content(.text, boards: ["B", "D", "E"])
        let asked = A.Context(modes: ["B": .manualFace, "D": .lipSync, "E": .textScroll])
        // B started scrolling meanwhile: the rest is carried out on the new facts.
        let fewer = A.Context(modes: ["B": .textScroll, "D": .lipSync, "E": .textScroll])
        XCTAssertEqual(confirmed(request, choosing: .proceed, in: fewer, askedIn: asked),
                       A.Plan(boards: ["B", "D", "E"], interrupted: ["B", "D", "E"]))
        // Nothing left to switch: it simply goes ahead.
        let none = A.Context(modes: ["B": .textScroll, "D": .textScroll, "E": .textScroll])
        XCTAssertEqual(confirmed(request, choosing: .proceed, in: none, askedIn: asked),
                       A.Plan(boards: ["B", "D", "E"], interrupted: ["B", "D", "E"]))
        // E left the mode it was said to be in: the person was not asked about it.
        let more = A.Context(modes: ["B": .manualFace, "D": .lipSync, "E": .video])
        XCTAssertNil(confirmed(request, choosing: .proceed, in: more, askedIn: asked))
        XCTAssertNil(confirmed(request, choosing: .onlyOtherBoards, in: more, askedIn: asked))
        // "Only the boards already scrolling" stays that, whatever B and D do now.
        XCTAssertEqual(confirmed(request, choosing: .onlyOtherBoards, in: none, askedIn: asked),
                       A.Plan(boards: ["E"], interrupted: ["E"]))
    }

    // MARK: - Rules behind the table

    func testAutomaticRequestNeverTakesOverTheSameOrAHigherTier() {
        let ctx = A.Context(modes: ["D": .video, "E": .auto, "F": .manualFace])
        XCTAssertEqual(A.decide(.content(.auto, boards: ["D"]), by: .automatic, in: ctx),
                       .refuse([A.Refusal(reason: .outranked, boards: ["D"])]))
        XCTAssertEqual(A.decide(.content(.video, boards: ["D"]), by: .automatic, in: ctx),
                       .refuse([A.Refusal(reason: .outranked, boards: ["D"])]))
        XCTAssertEqual(A.decide(.content(.face, boards: ["E", "F"]), by: .automatic, in: ctx),
                       .proceed(A.Plan(boards: ["F"], skipped: [A.Refusal(reason: .outranked, boards: ["E"])])))
        // A higher tier in the board's own mode group, or a board with
        // nothing running, is fine.
        XCTAssertEqual(A.decide(.content(.liveStream, boards: ["E"]), by: .automatic, in: ctx),
                       .proceed(A.Plan(boards: ["E"], interrupted: ["E"])))
        XCTAssertEqual(A.decide(.content(.face, boards: ["F"]), by: .automatic, in: ctx),
                       .proceed(A.Plan(boards: ["F"])))
    }

    func testBoardWithoutAFirstStatusGatesWrites() {
        let ctx = A.Context(modes: ["D": .idle, "E": .unknown])
        XCTAssertEqual(A.decide(.content(.face, boards: ["D", "E", "NEW"]), by: .user, in: ctx),
                       .awaitStatus(["E", "NEW"]))
        // An automatic write skips only the board that has not reported.
        let unknownE = [A.Refusal(reason: .statusUnknown, boards: ["E"])]
        XCTAssertEqual(A.decide(.content(.face, boards: ["D", "E"]), by: .automatic, in: ctx),
                       .proceed(A.Plan(boards: ["D"], skipped: unknownE)))
        XCTAssertEqual(A.decide(.setting(boards: ["D", "E"]), by: .automatic, in: ctx),
                       .proceed(A.Plan(boards: ["D"], skipped: unknownE)))
        XCTAssertEqual(A.decide(.setting(boards: ["E"]), by: .automatic, in: ctx), .refuse(unknownE))
        XCTAssertEqual(A.decide(.setting(boards: ["D", "E"]), by: .user, in: ctx),
                       .proceed(A.Plan(boards: ["D", "E"])))
        XCTAssertNil(confirmed(.content(.face, boards: ["E"]), choosing: .proceed, in: ctx,
                               askedIn: A.Context(modes: ["E": .observedTimeline])))
    }

    func testNothingIsDecidedAboutAStitchWhileAMemberHasNotReported() {
        // Relaunched while the stitch plays: B is linked, its status is not in.
        var ctx = context(.playing)
        ctx.modes["B"] = .unknown
        let requests: [A.Request] = [
            .maintenance(.reboot, board: "B"), .disconnect(board: "B"), .leaveStitch(board: "B"),
            .removeMember(board: "A"), .forgetBoard("B"), .unstitch(stage.id), .deleteLayout(stage.id),
            .formStitch(boards: ["A", "D"]),
        ]
        for request in requests {
            XCTAssertEqual(A.decide(request, by: .user, in: ctx), .awaitStatus(["B"]), "\(request)")
            XCTAssertEqual(A.decide(request, by: .automatic, in: ctx),
                           .refuse([A.Refusal(reason: .statusUnknown, boards: ["B"])]), "\(request)")
        }
        // A board with no status may be on another device's timeline.
        XCTAssertEqual(A.decide(.formStitch(boards: ["D", "NEW"]), by: .user, in: ctx), .awaitStatus(["NEW"]))
        // Outside a stitch these never ask, so there is nothing to wait for.
        XCTAssertEqual(A.decide(.disconnect(board: "NEW"), by: .user, in: ctx), .proceed(A.Plan(boards: ["NEW"])))
        XCTAssertEqual(A.decide(.maintenance(.reboot, board: "NEW"), by: .user, in: ctx),
                       .proceed(A.Plan(boards: ["NEW"])))
        XCTAssertEqual(A.decide(.forgetBoard("NEW"), by: .user, in: ctx), .proceed(A.Plan(boards: ["NEW"])))
    }

    func testOfflineMemberIsNotWaitedFor() {
        var ctx = context(.playing)
        ctx.modes["B"] = .offline
        let request = A.Request.content(.face, boards: ["A", "B", "C"])
        XCTAssertEqual(conflict(A.decide(request, by: .user, in: ctx))?.protectedBoards, ["A", "C"])
        XCTAssertEqual(confirmed(.unstitch(stage.id), choosing: .proceed, in: ctx),
                       A.Plan(boards: ["A", "B", "C"], stopsPlayback: [stage.id], dissolves: [stage.id]))
        XCTAssertEqual(A.decide(.disconnect(board: "B"), by: .user, in: ctx), .proceed(A.Plan(boards: ["B"])))
        // Settings name it too; they are kept for when it is back.
        XCTAssertEqual(A.decide(.setting(boards: ["A"]), by: .automatic, in: ctx),
                       .proceed(A.Plan(boards: ["A", "B", "C"])))
    }

    func testStitchMemberOnAnotherDevicesTimelineIsNotOurStitchPlaying() {
        // The stitch stands by here; a second phone started a group scroll on B.
        var ctx = context(.standby)
        ctx.modes["B"] = .observedTimeline

        let face = A.Request.content(.face, boards: ["B"])
        XCTAssertEqual(conflict(A.decide(face, by: .user, in: ctx)), A.Conflict(
            reason: .observedTimeline, stitches: [], protectedBoards: ["B"], observedBoards: ["B"],
            otherBoards: [], options: [.proceed]
        ))
        XCTAssertEqual(confirmed(face, choosing: .proceed, in: ctx), A.Plan(boards: ["B"]))

        // The stitch's own text would take B off that playback, so it asks.
        let text = A.Request.content(.text, boards: ["A", "B", "C"])
        XCTAssertEqual(conflict(A.decide(text, by: .user, in: ctx)), A.Conflict(
            reason: .observedTimeline, stitches: [], protectedBoards: ["B"], observedBoards: ["B"],
            switchingBoards: ["A", "C"], otherBoards: ["A", "C"], options: [.proceed, .onlyOtherBoards]
        ))
        XCTAssertEqual(confirmed(text, choosing: .proceed, in: ctx), A.Plan(boards: ["A", "B", "C"]))

        // Nothing of ours is playing, so there is no playback to stop.
        XCTAssertEqual(confirmed(.unstitch(stage.id), choosing: .proceed, in: ctx),
                       A.Plan(boards: ["A", "B", "C"], dissolves: [stage.id]))
        XCTAssertEqual(confirmed(.removeMember(board: "B"), choosing: .proceed, in: ctx), A.Plan(boards: ["B"]))
        XCTAssertEqual(confirmed(.deleteLayout(stage.id), choosing: .proceed, in: ctx),
                       A.Plan(boards: ["A", "B", "C"], dissolves: [stage.id]))
        XCTAssertEqual(A.decide(.maintenance(.reboot, board: "B"), by: .user, in: ctx),
                       .proceed(A.Plan(boards: ["B"])))
    }

    func testOneConfirmationNamesBothOurStitchAndBoardsOnAnotherDevicesTimeline() {
        let ctx = context(.playing, d: .observedTimeline)
        // Content across the playing stitch and an observed board.
        XCTAssertEqual(conflict(A.decide(.content(.face, boards: ["A", "B", "C", "D", "E"]), by: .user, in: ctx)),
                       A.Conflict(reason: .stitchPlaying, stitches: [stage.id], protectedBoards: ["A", "B", "C", "D"],
                                  observedBoards: ["D"], otherBoards: ["E"], options: [.proceed, .onlyOtherBoards]))
        // Only our playing member can step out of our playback.
        XCTAssertEqual(confirmed(.content(.face, boards: ["B", "D"]), choosing: .onlyTheseBoardsLeave, in: ctx),
                       A.Plan(boards: ["B", "D"], leaving: ["B"]))
        // Stitching a member of the old stitch with an observed board.
        let form = A.Request.formStitch(boards: ["B", "D", "E"])
        XCTAssertEqual(conflict(A.decide(form, by: .user, in: ctx)), A.Conflict(
            reason: .removal, stitches: [stage.id], protectedBoards: ["B", "D"], observedBoards: ["D"],
            otherBoards: [], options: [.proceed]
        ))
        XCTAssertEqual(conflict(A.decide(.formStitch(boards: ["D", "E"]), by: .user, in: ctx)), A.Conflict(
            reason: .observedTimeline, stitches: [], protectedBoards: ["D"], observedBoards: ["D"],
            otherBoards: [], options: [.proceed]
        ))
    }

    func testAutomaticRequestOfTheOwningActivityGoesOn() {
        let cycle = UUID(), scroll = UUID()
        var ctx = context(.playing, d: .auto, e: .auto)
        ctx.modes["F"] = .auto
        ctx.activities = ["A": scroll, "B": scroll, "C": scroll, "D": cycle, "E": cycle]
        // The synced cycle's own tick; F runs the firmware's auto, not this cycle.
        XCTAssertEqual(A.decide(.content(.face, boards: ["D", "E", "F"]), by: .automatic, continuing: cycle, in: ctx),
                       .proceed(A.Plan(boards: ["D", "E"], skipped: [A.Refusal(reason: .outranked, boards: ["F"])])))
        // The stitch re-anchoring one of its own members.
        XCTAssertEqual(A.decide(.content(.text, boards: ["B"]), by: .automatic, continuing: scroll, in: ctx),
                       .proceed(A.Plan(boards: ["B"])))
        // Another activity, or none, is still a takeover.
        XCTAssertEqual(A.decide(.content(.face, boards: ["D", "B"]), by: .automatic, continuing: cycle, in: ctx),
                       .proceed(A.Plan(boards: ["D"], skipped: [A.Refusal(reason: .protected, boards: ["B"])])))
        XCTAssertEqual(A.decide(.content(.face, boards: ["D", "E"]), by: .automatic, in: ctx),
                       .refuse([A.Refusal(reason: .outranked, boards: ["D", "E"])]))
        // Owning a board does not lift the first-status gate.
        ctx.modes["E"] = .unknown
        XCTAssertEqual(A.decide(.content(.face, boards: ["D", "E"]), by: .automatic, continuing: cycle, in: ctx),
                       .proceed(A.Plan(boards: ["D"], skipped: [A.Refusal(reason: .statusUnknown, boards: ["E"])])))
    }

    func testAutomaticRefusalNamesEveryReason() {
        let ctx = context(.playing, d: .video, e: .unknown)
        XCTAssertEqual(A.decide(.content(.auto, boards: ["D", "B", "E"]), by: .automatic, in: ctx), .refuse([
            A.Refusal(reason: .statusUnknown, boards: ["E"]), A.Refusal(reason: .protected, boards: ["B"]),
            A.Refusal(reason: .outranked, boards: ["D"]),
        ]))
    }

    func testChoosingOnlyTheOtherBoardsHoldsWhenTheConflictHasGone() {
        let request = A.Request.content(.face, boards: ["A", "B", "C", "D", "E"])
        let asked = context(.playing, d: .video)
        // The scroll ended before the tap landed: the stitch's held frame
        // is still not overwritten.
        XCTAssertEqual(confirmed(request, choosing: .onlyOtherBoards, in: context(.ended, d: .video), askedIn: asked),
                       A.Plan(boards: ["D", "E"], interrupted: ["D"]))
        // Meanwhile D went onto another device's timeline: neither the
        // boards asked about nor the newly protected one are written.
        XCTAssertEqual(
            confirmed(request, choosing: .onlyOtherBoards, in: context(.ended, d: .observedTimeline), askedIn: asked),
            A.Plan(boards: ["E"])
        )
        // Going ahead with everything is unchanged.
        XCTAssertEqual(confirmed(request, choosing: .proceed, in: context(.ended), askedIn: asked),
                       A.Plan(boards: ["A", "B", "C", "D", "E"]))
    }

    func testConfirmationIsDecidedAgainOnTheStateAtConfirmTime() {
        let request = A.Request.content(.face, boards: ["A", "B", "C", "D"])
        // Asked while playing; the scroll ended before the person answered.
        XCTAssertEqual(confirmed(request, choosing: .proceed, in: context(.ended), askedIn: context(.playing)),
                       A.Plan(boards: ["A", "B", "C", "D"]))
        // Still a conflict, now paused: the same choice applies to the new facts.
        XCTAssertEqual(confirmed(request, choosing: .onlyOtherBoards, in: context(.paused), askedIn: context(.playing)),
                       A.Plan(boards: ["D"]))
        // The chosen way no longer exists: the stitch shrank to B alone, so
        // nobody would be left playing.
        let single = A.Request.content(.face, boards: ["B"])
        XCTAssertNotNil(confirmed(single, choosing: .onlyTheseBoardsLeave, in: context(.playing)))
        let shrunk = A.Context(modes: ["B": .stitched(slot: 0, phase: .playing)],
                               stitches: [EngagedStitch(id: stage.id, memberIDs: ["B"])])
        XCTAssertNil(confirmed(single, choosing: .onlyTheseBoardsLeave, in: shrunk, askedIn: context(.playing)))
        // The stitch is gone: an unstitch confirmed late does nothing.
        XCTAssertNil(confirmed(.unstitch(stage.id), choosing: .proceed, in: A.Context(modes: [:]),
                               askedIn: context(.standby)))
    }
}
