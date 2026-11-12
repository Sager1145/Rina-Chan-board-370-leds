import XCTest
@testable import RinaCore

/// One test per row of table 3.4 of the global multi-board design
/// (`docs/superpowers/specs/2026-11-12-global-multiboard-design.zh-CN.md`),
/// named by row number, followed by the rules the table leans on.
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

    // MARK: - Table 3.4

    func testRow01ChangingSelectionSendsNothingAndNeverAsks() {
        for phase in allPhases {
            XCTAssertEqual(A.decide(.changeSelection, by: .user, in: context(phase, d: .video)),
                           .proceed(A.Plan(boards: [])))
        }
    }

    func testRow02FaceReachesEveryRequestedBoardAndEndsOldActivityOnlyThere() {
        for content in [A.Content.face, .faceStep] {
            for mode in freeModes {
                let ctx = context(.standby, d: mode, e: .video)
                let busy = mode == .idle || mode == .manualFace ? [] : ["D"]
                // E's video is not named, so it is not touched.
                XCTAssertEqual(A.decide(.content(content, boards: ["D"]), by: .user, in: ctx),
                               .proceed(A.Plan(boards: ["D"], interrupted: busy)), "\(content) over \(mode)")
            }
        }
    }

    func testRow03AutoStartsWithoutAskingOnOneOrSeveralBoards() {
        let ctx = context(.standby, d: .textScroll, e: .manualFace)
        XCTAssertEqual(A.decide(.content(.auto, boards: ["D"]), by: .user, in: ctx),
                       .proceed(A.Plan(boards: ["D"], interrupted: ["D"])))
        XCTAssertEqual(A.decide(.content(.auto, boards: ["D", "E"]), by: .user, in: ctx),
                       .proceed(A.Plan(boards: ["D", "E"], interrupted: ["D"])))
    }

    func testRow04NewActivityBindsToItsBoardsOnly() {
        for content in [A.Content.text, .lipSync, .performance, .video, .liveStream] {
            let ctx = context(.playing, d: .auto, e: .video)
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
        for phase in [A.StitchPhase.standby, .ended] {
            for content in otherContent + [.text] {
                XCTAssertEqual(A.decide(.content(content, boards: ["A", "B", "C"]), by: .user, in: context(phase)),
                               .proceed(A.Plan(boards: ["A", "B", "C"])), "\(content) in \(phase)")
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
                XCTAssertEqual(A.resolve(request, choosing: .proceed, in: context(phase)),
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
                otherBoards: ["D", "E"], options: [.proceed, .onlyOtherBoards]
            ))
            XCTAssertEqual(A.resolve(request, choosing: .proceed, in: ctx), A.Plan(
                boards: ["A", "B", "C", "D", "E"], interrupted: ["D"], stopsPlayback: [stage.id]
            ))
            XCTAssertEqual(A.resolve(request, choosing: .onlyOtherBoards, in: ctx),
                           A.Plan(boards: ["D", "E"], interrupted: ["D"]))
        }
        // Text across the stitch and other boards is synced text, not the
        // stitch's own playback, so it asks too.
        XCTAssertNotNil(conflict(A.decide(.content(.text, boards: ["A", "B", "C", "D"]), by: .user,
                                          in: context(.playing))))
    }

    func testRow11UnstitchingAlwaysAsksEvenInStandby() {
        for phase in allPhases {
            let asked = conflict(A.decide(.unstitch(stage.id), by: .user, in: context(phase)))
            XCTAssertEqual(asked?.reason, .unstitch)
            XCTAssertEqual(asked?.protectedBoards, ["A", "B", "C"])
            XCTAssertEqual(asked?.options, [.proceed])
            XCTAssertEqual(A.resolve(.unstitch(stage.id), choosing: .proceed, in: context(phase)), A.Plan(
                boards: ["A", "B", "C"], stopsPlayback: phase.locksOutput ? [stage.id] : [], dissolves: [stage.id]
            ), "\(phase)")
        }
    }

    func testRow12OneMemberLeavingAsksAndLeavesTheRestPlaying() {
        for phase in [A.StitchPhase.playing, .paused] {
            let asked = conflict(A.decide(.leaveStitch(board: "B"), by: .user, in: context(phase)))
            XCTAssertEqual(asked?.reason, .memberLeaves)
            XCTAssertEqual(asked?.protectedBoards, ["B"])
            XCTAssertEqual(A.resolve(.leaveStitch(board: "B"), choosing: .proceed, in: context(phase)),
                           A.Plan(boards: ["B"], leaving: ["B"]))
        }
        // Nothing is running to step out of.
        XCTAssertEqual(A.decide(.leaveStitch(board: "B"), by: .user, in: context(.standby)),
                       .refuse(A.Refusal(reason: .notApplicable, boards: ["B"])))
    }

    func testRow13RemovingAMemberOrDeletingTheLayoutAsksInEveryPhase() {
        for phase in allPhases {
            let stops = phase.locksOutput ? [stage.id] : []
            for request in [A.Request.removeMember(board: "B"), .forgetBoard("B")] {
                let asked = conflict(A.decide(request, by: .user, in: context(phase)))
                XCTAssertEqual(asked?.reason, .removal)
                XCTAssertEqual(asked?.protectedBoards, ["B"])
                // The remaining members stay stitched.
                XCTAssertEqual(A.resolve(request, choosing: .proceed, in: context(phase)),
                               A.Plan(boards: ["B"], stopsPlayback: stops), "\(phase)")
            }
            XCTAssertEqual(conflict(A.decide(.deleteLayout(stage.id), by: .user, in: context(phase)))?.reason, .removal)
            XCTAssertEqual(A.resolve(.deleteLayout(stage.id), choosing: .proceed, in: context(phase)),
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
            XCTAssertEqual(A.resolve(.disconnect(board: "B"), choosing: .proceed, in: context(phase)),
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
                XCTAssertEqual(A.resolve(request, choosing: .proceed, in: context(phase)), A.Plan(boards: ["B"]))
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
        XCTAssertEqual(A.resolve(request, choosing: .proceed, in: context(.playing)),
                       A.Plan(boards: ["B"], stopsPlayback: [stage.id]))
        XCTAssertEqual(A.resolve(request, choosing: .onlyTheseBoardsLeave, in: context(.playing)),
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
            XCTAssertEqual(A.resolve(request, choosing: .proceed, in: context(phase, d: .video)), A.Plan(
                boards: ["B", "D"], interrupted: ["D"], stopsPlayback: phase.locksOutput ? [stage.id] : []
            ), "\(phase)")
        }
    }

    func testRow21MemberTakenByAButtonOrAnotherDeviceLeavesAndIsNotPulledBack() {
        let left = A.memberState(.active, after: .leftTimeline)
        XCTAssertEqual(left, .left)
        // Neither a link flap nor time brings it back; only "rejoin" does.
        XCTAssertEqual(A.memberState(left, after: .linkLost), .left)
        XCTAssertEqual(A.memberState(left, after: .linkRestored), .left)
        XCTAssertEqual(A.memberState(left, after: .rejoinRequested), .active)
    }

    func testRow22DroppedMemberRejoinsByItselfWhenItsLinkReturns() {
        let dropped = A.memberState(.active, after: .linkLost)
        XCTAssertEqual(dropped, .dropped)
        XCTAssertEqual(A.memberState(dropped, after: .linkRestored), .active)
    }

    func testRow23WatchRequestThatWouldInterruptAStitchIsRefusedForThePhone() {
        for phase in locked {
            XCTAssertEqual(A.decide(.content(.face, boards: ["A", "B", "C"]), by: .watch, in: context(phase)),
                           .refuse(A.Refusal(reason: .confirmOnPhone, boards: ["A", "B", "C"])))
            XCTAssertEqual(A.decide(.content(.auto, boards: ["A", "B", "C", "D"]), by: .watch, in: context(phase)),
                           .refuse(A.Refusal(reason: .confirmOnPhone, boards: ["A", "B", "C"])))
        }
        // No interruption, no refusal.
        XCTAssertEqual(A.decide(.content(.face, boards: ["D"]), by: .watch, in: context(.playing)),
                       .proceed(A.Plan(boards: ["D"])))
    }

    func testRow24BoardOnAnotherDevicesTimelineIsProtected() {
        let ctx = A.Context(modes: ["B": .observedTimeline, "D": .idle])
        let request = A.Request.content(.face, boards: ["B"])
        XCTAssertEqual(conflict(A.decide(request, by: .user, in: ctx)), A.Conflict(
            reason: .observedTimeline, stitches: [], protectedBoards: ["B"], otherBoards: [], options: [.proceed]
        ))
        XCTAssertEqual(A.resolve(request, choosing: .proceed, in: ctx), A.Plan(boards: ["B"]))
        XCTAssertEqual(A.decide(request, by: .automatic, in: ctx),
                       .refuse(A.Refusal(reason: .protected, boards: ["B"])))
    }

    func testRow25AutomaticRequestTouchingALockedStitchIsRefusedSilently() {
        for phase in locked {
            for content in otherContent + [.text] {
                XCTAssertEqual(A.decide(.content(content, boards: ["A", "B", "C"]), by: .automatic, in: context(phase)),
                               .refuse(A.Refusal(reason: .protected, boards: ["A", "B", "C"])), "\(content) in \(phase)")
            }
            XCTAssertEqual(A.decide(.content(.face, boards: ["D", "B"]), by: .automatic, in: context(phase)),
                           .refuse(A.Refusal(reason: .protected, boards: ["B"])))
        }
    }

    // MARK: - Rules behind the table

    func testAutomaticRequestNeverTakesOverTheSameOrAHigherTier() {
        let ctx = A.Context(modes: ["D": .video, "E": .auto, "F": .manualFace])
        XCTAssertEqual(A.decide(.content(.auto, boards: ["D"]), by: .automatic, in: ctx),
                       .refuse(A.Refusal(reason: .outranked, boards: ["D"])))
        XCTAssertEqual(A.decide(.content(.video, boards: ["D"]), by: .automatic, in: ctx),
                       .refuse(A.Refusal(reason: .outranked, boards: ["D"])))
        XCTAssertEqual(A.decide(.content(.face, boards: ["E", "F"]), by: .automatic, in: ctx),
                       .refuse(A.Refusal(reason: .outranked, boards: ["E"])))
        // A higher tier, or a board with nothing running, is fine.
        XCTAssertEqual(A.decide(.content(.video, boards: ["E"]), by: .automatic, in: ctx),
                       .proceed(A.Plan(boards: ["E"], interrupted: ["E"])))
        XCTAssertEqual(A.decide(.content(.face, boards: ["F"]), by: .automatic, in: ctx),
                       .proceed(A.Plan(boards: ["F"])))
    }

    func testBoardWithoutAFirstStatusGatesWrites() {
        let ctx = A.Context(modes: ["D": .idle, "E": .unknown])
        XCTAssertEqual(A.decide(.content(.face, boards: ["D", "E", "NEW"]), by: .user, in: ctx),
                       .awaitStatus(["E", "NEW"]))
        XCTAssertEqual(A.decide(.content(.face, boards: ["D", "E"]), by: .automatic, in: ctx),
                       .refuse(A.Refusal(reason: .statusUnknown, boards: ["E"])))
        XCTAssertEqual(A.decide(.setting(boards: ["D", "E"]), by: .automatic, in: ctx),
                       .refuse(A.Refusal(reason: .statusUnknown, boards: ["E"])))
        XCTAssertEqual(A.decide(.setting(boards: ["D", "E"]), by: .user, in: ctx),
                       .proceed(A.Plan(boards: ["D", "E"])))
        XCTAssertNil(A.resolve(.content(.face, boards: ["E"]), choosing: .proceed, in: ctx))
    }

    func testConfirmationIsDecidedAgainOnTheStateAtConfirmTime() {
        let request = A.Request.content(.face, boards: ["A", "B", "C", "D"])
        // Asked while playing; the scroll ended before the person answered.
        XCTAssertEqual(A.resolve(request, choosing: .proceed, in: context(.ended)),
                       A.Plan(boards: ["A", "B", "C", "D"]))
        // Still a conflict, now paused: the same choice applies to the new facts.
        XCTAssertEqual(A.resolve(request, choosing: .onlyOtherBoards, in: context(.paused)),
                       A.Plan(boards: ["D"]))
        // The chosen way no longer exists: the stitch shrank to B alone, so
        // nobody would be left playing.
        let single = A.Request.content(.face, boards: ["B"])
        XCTAssertNotNil(A.resolve(single, choosing: .onlyTheseBoardsLeave, in: context(.playing)))
        let shrunk = A.Context(modes: ["B": .stitched(slot: 0, phase: .playing)],
                               stitches: [EngagedStitch(id: stage.id, memberIDs: ["B"])])
        XCTAssertNil(A.resolve(single, choosing: .onlyTheseBoardsLeave, in: shrunk))
        // The stitch is gone: an unstitch confirmed late does nothing.
        XCTAssertNil(A.resolve(.unstitch(stage.id), choosing: .proceed, in: A.Context(modes: [:])))
    }
}
