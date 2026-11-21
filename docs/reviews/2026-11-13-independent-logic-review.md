# Independent logic review, 2026-11-13 (no gstack)

Snapshots reviewed, read-only (no builds, no test runs, no git writes):

- **mb**: `feature/global-multiboard` @ aa06275 (design steps 0 to 6a)
- **settings**: `feature/settings-revamp` @ e804d1d
- **fixes**: d5adf09
- **base**: 98f799e. mb branches from cc28459; settings and fixes branch from 48e391f (cc28459 plus one catalog key).

Binding designs: `docs/superpowers/specs/2026-11-12-global-multiboard-design.zh-CN.md` and `docs/superpowers/specs/2026-11-12-settings-revamp-design.zh-CN.md`. The gstack report checked against them is `docs/designs/global-multiboard-control.md`.

All file:line references are relative to the named snapshot.

---

## 1. Verdict

1. **The core logic is sound.** The pure decision table (OutputArbitration), the lease ownership (arbiter as the only caller), OutputGroup rejoin, SyncTimeline/GroupSchedule maths, PeerSettingsDispatcher and the fixes firmware are correct for what they cover.
2. **The app wiring around that core breaks the owner rule.** Several automatic or implicit paths change or end board output with no arbiter decision and no confirmation: changing scope stops the synced auto cycle, reconnect restore and unmute re-begin over the whole current scope, looking at another board cancels a text upload, and leaving the 口型 tab stops lip sync. This is step-6a work that the branch claims to have done.
3. **Biggest risk:** the "viewing is not claiming" tests are green but never run the code that reacts to a scope change (RootTabView's sync task and status observer), and one test (`testLeavingAGroupStopsTheSyncedCycle`) pins the forbidden behaviour. The suite gives false assurance for the most important owner rule.
4. **Second risk:** merging settings into mb does not compile (deleted `ControlTargetKey` / `ControlTarget.resolved`), breaks mb's lease tests (`clearBoardFaces` calls `output.begin`), and keeps an add-board path that moves the scope.
5. **Does the gstack report fit the project?** At the level of goals and constraints, yes: it restates the owner rules and the design's facts correctly. Its own plan does not fit. Three of the four board probes are already answered by the firmware source, the probe-to-rule mapping is wrong, the one real unknown (button detection during a frame stream) is missed, one listed "defect" argues against the owner rule, and its "finish 6b to 10" plan leaves out F1/F2 work that steps 4 and 5 shipped without.

---

## 2. Does the gstack report fit the project

Wrong and partly-right claims come first. "Change" says what to fix in the gstack report or in the plan.

### 2a. Claims in the gstack report

| Claim (gstack doc line) | Verdict | Evidence | Change |
|---|---|---|---|
| "Switching target does not stop a running group scroll" is a defect (l.11) | **Wrong** | Owner rule, design goal 1 and R13: changing scope must never stop any output. The confirmed defect (design §2.2 B, first item) is that the scroll keeps running with no controls left for it, not that it fails to stop. | Reword. As written it argues for the opposite of the owner rule. |
| The four probes map to rules R7, R8, R9 (l.70) | **Wrong** | Probes 1 and 4 belong to §5 workaround 1 (step 8 "pause before resend" and defect C's last item), not R7 to R9. Probe 2 maps to R8. Probe 3 maps to §3.5 reboot detection. No probe covers R7, and the source already settles R7: group_start writes no restoreAutoAfterScroll (scroll_session.cpp:636-700), so stop leaves the board in manual (faces.cpp:197-198). | Fix the mapping. Add a probe for the real R8/F2 unknown (next row). |
| The probes cover the firmware behaviours the stitch and sync rules rely on (l.45, 52, 63-70) | **Wrong** | Missed: R8/F2 for device-driven streams (decision 31) needs lastReason "gpio_B*" or a mode change to be visible. Every SET_FRAME runs takeOverExternalFrame, which forces manual mode (faces.cpp:270-278, protocol.cpp:1689-1696) and overwrites lastReason (led_renderer.cpp:156). EV_STATUS goes out at most once per 200 ms (protocol.cpp:2679). Scenario: a 2-board video at 20-30 fps, press B1 on board B. The next app frame (33-100 ms later) undoes the press and the reason, so the app usually never sees it. B is never marked left and the press looks broken (decision 31's rejected option b). | Add this as the one real board probe. Expect it to need firmware help (a button counter in status, or SET_FRAME ignored briefly after a GPIO press). |
| A stitched set as one virtual display for every mode needs mostly group_start + clock offsets + present_at (l.42) | Partly | A static face needs no new firmware (per-board SET_FRAME slices, or a 1-frame viewport plus group_start). Video needs present_at. The doc misses the bigger app work: RinaCore only has ScrollRasterizer viewports, there is no generic canvas slicer for faces/video/lip sync, and per-board BLE frame rate is unmeasured (design step 5, risk 5). | Record the follow-up as "app canvas slicer + present_at", not "mostly done". |
| Premise 5: a saved combination, once applied, behaves exactly like ticking those boards (l.36) | Partly | True in the design (3.7, 4.3), not in code at aa06275. BoardSelectionStore keeps a separate group identity (BoardSelectionStore.swift:14-18, 22-28). Group members are bound by identity, a single board by link (:101-116). Multi-tick does not exist before 6b. | Mark premise 5 as the 6b target state. |
| Today the app has one global target and a group has a primary board that mirrors to the others (l.11) | Partly | True at base 98f799e. At aa06275 step 5 deleted GroupControlFanOut (908 lines) and GroupAutoCycler, and no primaryID is left. BoardSessionStore.select no longer invalidates leases (BoardSessionStore.swift:307-312). The single global target remains. | Restate the problem as "what remains at aa06275" so the plan does not re-solve finished work. |
| Approach A is ruled out; probes must run before steps 6b and 7 (l.52, 55) | Partly | Step 8 already contains these board checks, and all probe-dependent behaviour (R7, R8, reboot detection, pause before resend) is step 8. Step 6b uses none of it. Step 7 uses only R8's telemetry trigger. | Do not gate 6b on probes. Turn 3 of the 4 into host tests now and keep step 8's board checks. |
| No firmware change in this plan (l.28) | Partly | Holds for stitching and settings. The fixes branch changes firmware only for wifi_scan requesters and ERR text, nothing in scroll or group code. The exception is F2/R8 on frame streams, which is not reliably possible without firmware. | State F2 on streams as best effort, or schedule a firmware item. |
| The "pauses when suspended" cost needs a firmware-run timed carousel later (l.47) | Partly | Existing firmware can already do it: upload the faces as scroll frames, each repeated ceil(interval/2000 ms) times (intervalMs up to 2000, protocol.cpp:1226; MAX_SCROLL_FRAMES 3072, config.h:144), then group_start with loop=true. Costs: the board reports "text" output (scroll_session.cpp:693), and any button exits it. | Record it as an app-only option, not a firmware item. |
| The adaptations (relative brightness, on-board marker, any-order leave, one card, mutual exclusion, confirm only when destructive, unsupported boards shown) are in the detailed design (l.72-79) | Partly | All seven are in design 3.12 F1 to F7. None of F1/F2 is in code: PeerSettingsDispatcher.set writes one absolute value to every member (PeerSettingsDispatcher.swift:167-184), and no app Swift file reads "gpio_B". Steps 4 and 5, where the design puts F1 and F2/F7, are already committed. | Next Steps must add retrofits of steps 4 and 5 for F1/F2/F7. "Finish 6b to 10" leaves them out. |
| About half of the decision table is about the stitched set (l.43) | Partly | Table 3.4 has 33 rows; rows 6-25 and 28 (21 rows) are about a stitch, row 5 partly. About two-thirds. | Correct the figure. |
| Settings owns connections with its own picker; control centre owns functions; little overlap (l.26-27) | Partly | Matches design 3.11, goal 10 (R-E) and 3.9/R-D. Leaves out the owner-decided exception (decision 29, 3.11 rule 6): a one-tap Retry outside Settings for in-scope disconnected boards. | Add the Retry exception so later reviews do not flag it. |
| Sonos: a room leaves and the rest continue (no leader); HEOS: master room, ungroup stops everything (l.33) | Partly | General knowledge. Sonos has an internal coordinator that is handed over; it is "no user-visible leader". HEOS matches. Design 3.12 F3 already captures this. | None needed beyond the wording. |
| WLED offers leaderless UDP sync, real-time streaming, per-device and group control (l.44) | Partly | WLED sync is "last sender broadcasts state", not a time-anchored schedule. Weak model for the stitch timeline; sync-group bits and DDP are what could be borrowed. | Say what is borrowable. |
| Success: two boards run different modes and neither changes when the other is controlled (l.92) | Partly | Probably met at aa06275 for different content kinds. Two boards with the same kind and different content needs step 10 (models are one instance per kind). Not run in this review. | Scope the criterion. |
| Success: switching the master switcher sends nothing (l.93) | Partly | The switcher does not exist until 6b; today's 控制对象 menu is covered by step 6a tests, which do not actually run the scope-change code (see section 5). | Keep, and require the tests in section 5. |
| Success: a stitched scroll survives one member leaving and rejoining; the other member's frame timing is unchanged in the serial log (l.94) | Partly | The firmware logs no per-frame events, only start/stop/pause/step/seek/group_start/end_pause (scroll_session.cpp:195-808). Weaker than the design's 3 and 4 boards in every leave order. Not met at aa06275: leave/rejoin is steps 7/8 and markSupersededByControl is still there (BoardGroupCoordinator.swift:2313). | Use the design's invariant and name measurable signals (no group_start/stop event on the other board; telemetry scrollFrameIndex). |
| Success: breaking a stitch or taking one of its boards always shows exactly one dialog (l.95) | Partly | Not met at aa06275, expected before step 7: a playing stitch member maps to .syncedText (ConfirmationPresenter.swift:91-103), which is in the text mode group, so a text send breaks it with no dialog. | Keep as a step-7 exit check. |
| Success: no screen, string or code path mentions a primary board (l.96) | Partly | Nearly met. Leftovers: `adoptPrimaryMultiSaveResult` (ControlView.swift:528) and the comment "Only the original primary editor" (ControlViewModel.swift:1082), both meaning the multi-save origin board. | Use a concrete grep rule; rename the origin-board identifiers. |
| Success: four board probes pass or rules are revised (l.97) | Partly | Three probes are answered by source; the real unknown is not a probe. | Replace with host tests plus the stream-button probe. |
| BoardGroupCoordinator is ~2,436 lines (design §4.2) | Partly | 2436 at base, 2468 at aa06275. markSupersededByControl is at :2313, not :2283. | Update numbers. |
| Success: full simulator suites, Mac lane and real-board suites pass on the merged branch (l.98) | **Needs a board** | Not run here. The real-board suites exist at aa06275 (MacFeatureHardwareTests, MacExtraStressHardwareTests, MacErrorPathHardwareTests). Note the fixes-branch set_mode hardware test will fail as written (section 3). | Fix the stale hardware test first. |
| Probe 1: pausing before a resend holds the new text until group_start (l.65) | Correct, but no board needed | pause_scroll sets the pause flags (scroll_session.cpp:139-178; it also leaves group timing, :147-148). scrollSessionPublishReplace and installUploadMetaLocked (:544-583, :422-451) never touch them. Tick returns early while paused (:702-706). BLOB_END start:false does not start (protocol.cpp:2081-2125). group_start clears the flags and presents startFrame (:663-665, :677-690). Only BLE/TCP ordering is not covered by source. | Make it a host test next to test/host/audit_repairs_cases.cpp:491-558. |
| Probe 4: a replacement upload keeps the pause flags (l.68) | Correct, but no board needed | Same functions never write the pause flags; clearScrollTimelineMetaLocked (state.cpp:120-132) only clears metadata. Subset of probe 1. | Fold into probe 1; update design §5 to "checked in source". |
| Probe 2: B3 on a stitched member leaves group timing and telemetry shows it (l.66) | Correct, but no board needed | B3 -> toggleModeFromButtonAction -> stopFirmwareScroll (faces.cpp:168) -> scrollSessionStop -> resetFirmwareScrollStateLocked -> groupTimed=false (scroll_session.cpp:118-120, 58-61); version bump pushes EV_STATUS within 200 ms (protocol.cpp:2679-2683). | Close R8's "B3 unverified" from source. A board is needed only for GPIO wiring and debounce. |
| Probe 3: which status field shows a reboot with the link up (l.67) | Correct, but no board needed | It is bootId: in every status (protocol.cpp:423), in get_info (:653), checked by group_start (:1209-1212, 409 boot_mismatch), stored by the app (BoardConnection.swift:1211). | Drop the probe; write bootId into design §3.5. |
| group_start takes an absolute start time (l.42) | Correct | scroll_session.cpp:636; protocol.cpp:1208-1240. "Absolute" means the board's boot-relative esp_timer clock. Design line range is ~5 lines off. | None. |
| Each board has its own clock-offset estimator (l.42) | Correct | BoardGroupCoordinator.swift:120, filled per member at :863-878, :1221-1230, :1402-1412; resets on bootId change (ClockOffsetEstimator.swift:42). One coordinator instance; per-activity coordinators are step 10. | None. |
| Optional SET_FRAME present_at item exists in design §5 (l.42) | Correct | Design §5 optional item 1, outside this plan (decision 22b). | None. |
| SelectionUnit has exactly two cases (l.46) | Correct | BoardSelection.swift:5-9; normalise (:70-88) expands a ticked stitch member to the whole stitch. | None. |
| A code-level review confirmed 38 defects (l.11, 32) | Correct | challenges.json: 41 entries, 38 confirmed, 2 needs-runtime-test, 1 refuted. | None. |
| Premise 1: the root problem is ownership | Correct | Steps 2-5 removed the causes structurally (arbiter, OutputGroup, select() no longer invalidating). | None. |
| Premise 2 cost: phone-driven sync pauses when the app is suspended | Correct | SyncedAutoCycle is app-timed; design 3.8, decision 9. Avoidable without firmware (carousel row above). | None. |
| Premise 3: a stitch is one picture, so a leaving member leaves a hole | Correct | Each board holds only its viewport slice (protocol.cpp:657); no cross-board firmware link; others keep their schedule (scroll_session.cpp:702-713). | None. |
| Premise 4: the cross-mode confirm is invisible with one board | Correct | knownBoardCount in the arbitration context (ConfirmationPresenter.swift:102); ModeSwitchConfirmationTests. | None. |

### 2b. The adaptations F1 to F7 (design 3.12), checked against aa06275 and firmware

None needs a firmware change to be implemented as written, but only F4 fits exactly.

| Item | Verdict | Evidence | Change |
|---|---|---|---|
| F1 relative group brightness (step 4) | Partly | Firmware takes absolute 10-200 (config.h:126-127), clamps silently and still replies ok (led_renderer.cpp:571-578); status reports brightnessMin/Max (protocol.cpp:433-435). The app can send base_i+delta per board. But the only write API, `set(_:)`, writes the same value to every unit (PeerSettingsDispatcher.swift:167-184). Clamp hazard: unit at 190, +25 sends 215, firmware stores 200, the next report makes reportReplacesRequest true (PeerSettings.swift:156-161) and an independent board drops its intent; a stitch member shows a difference that "align" can never fix. Step 4 shipped without F1. | Add a per-gesture base snapshot API, a per-unit set, and clamp in the app to the reported min/max. Schedule as a 4b follow-up before the 6b/7 release (~1-2 days, app only). Add the test "a write never exceeds brightnessMax; at the clamp the intent is not cleared". |
| F2 physical buttons act on that board only, with an on-board marker "in the next status report" (steps 4, 5, 8) | Partly | Settings half already holds (PeerSettingsDispatcher.swift:22-25, 336-345). Detection: (1) B4/B5 only call touchRuntimeStateSlow (buttons.cpp:80), so stateVersion bumps at most every 10 s (state.cpp:148-161, config.h:77); a press can take ~10 s to reach the app, and a slider drag within that window loses it. (2) lastReason is sticky after app writes (another phone's set_brightness is then misread as on-board) and is overwritten by any SET_FRAME. (3) B1/B2/B3 during a 30 fps stream are effectively invisible. No app code reads "gpio" or shows the marker. | Detect "on-board" as "report changed with no write of ours in flight"; use lastReason only as a hint; state the real latency; for streams either accept non-detection or add a firmware item (immediate touchRuntimeState plus a buttonSeq/lastButton status field). Marker ~1 day; R8 for non-stitched activities ~1-2 days as a step-5 follow-up. |
| F3 any member may leave in any order with zero stops / group_start / re-upload (step 7) | Partly | Already holds: another feature taking one board evicts only that board (BoardGroupCoordinator.swift:1090-1104); drop/rejoin is per member. Contradicts F3 today: (a) forgetting a member stops the whole group (ConnectionView.swift:417-421); (b) layout edits are blocked while playing because every path guards `layoutRevision == revision` (1155, 1188, 1361, 1379, 1390, 1496, 1949, 2051, 2069, 2112), so removing a member would silently no-op pause/resume/step/re-anchor for survivors; (c) a member that left with source nil is re-uploaded by the 1 s rejoin tick (1680-1688); (d) the 30 s re-anchor always sends group_start (1127-1143, 1254-1268); (e) resume/step with a returning member restart the whole group (1694-1711, 2055, 2220). | Step 7: add a persisted "left" set excluded from rejoin; key guards to the played layout; change confirmForget to leave; reword the test as "no group_start, stop or upload to survivors caused by the leave; periodic re-anchor excluded"; per-board rejoin on resume/step. ~3-4 days. |
| F4 a stitch is one card with expandable member rows | **Correct** | status(for:)/previewStatus(for:) per member (BoardGroupCoordinator.swift:271-323, 1774); differences/align per board (PeerSettingsDispatcher.swift:155-197); GroupMemberStatusList exists; selection treats a stitch as one unit (BoardSelection.swift:66-86). Only leave/rejoin actions are missing. | None. 6b card, 7 actions. |
| F5 a board is in at most one engaged stitch; step-7 test "old group's other boards continue" | Partly | No engaged flag yet; addMember rejects duplicates only within one group (BoardGroup.swift:217-224). Migration (SelectionMigration.swift:38-60) engages only the targeted group, so every other stitched group silently becomes an unengaged layout. The step-7 test is impossible: starting a group stops the previous group's other boards (BoardGroupCoordinator.swift:722-787, stopBoardsNotInNewGroup at 1066), and the coordinator holds one activeGroupID/playState/anchor. | Either pull part of step 10 into 7 or reword the rule (old remainder stopped, or left unmanaged with a banner). Add the post-migration demotion to the decisions and the release note. |
| F6 confirm only when destructive; one-tap rejoin banner retransmits only to that board | Partly | "Never ask" fits the structure (decide only confirms on conflict, OutputArbitration.swift:281-306). Existing per-board rejoin (1306-1420) does the right thing but is private, refuses evicted boards (1285) and other-source boards (1313), is a no-op while paused (1307), and a paused rejoin then restarts the whole group on resume (2055 -> 1694). A B1-left member keeps its .group lease and is not even a rejoin candidate. | Step 7: a public rejoin(member:) that clears left/evicted, demotes a stale participant, and handles the paused case per board. ~1 day. |
| F7 boards without sync capabilities shown as "stitching not supported" | Partly | Caps come only from get_info (protocol.cpp:643-668); BLE INFO has no caps (transport_ble.cpp:440-446, 706-713). FIRMWARE_VERSION "rinalink-2.0.0" never changed across the group-caps release (config.h:242), so gate on caps. The app already does (BoardGroupCoordinator.swift:329-333, 318, 673-680). On a same-build fleet the marker appears only as a false positive: setup get_info failed, deviceInfoCaps stays [] (BoardConnection.swift:1179-1187), and the board reads "不支持拼接" until something re-asks get_info. | Distinguish "caps unknown" from "caps missing" and re-ask get_info after connect. ~0.5 day, steps 6b/7. |

---

## 3. Confirmed defects

Only findings whose challenge verdict is **confirmed**, with the challenger's corrected severity. Duplicates raised by several reviewers are merged and noted.

### 3.1 Multi-board (mb @ aa06275)

#### Must-fix

**M1. Changing the scope stops the synced auto cycle on the boards it runs on.** (Raised by four reviewers: arbitration, selection-pages, peer-sync, tests.)
- Where: `ios/RinaBoard/App/ControlTargetWiring.swift:44-46`; `Services/SyncedAutoCycle.swift:105-109`; `Services/OutputGroup.swift:204-211`; pinned by `ios/RinaBoardTests/ControlTargetWiringTests.swift:147-158` (`testLeavingAGroupStopsTheSyncedCycle`).
- Scenario: target group G = {A, B}, turn on 自动. Switch 控制对象 to board C, single A or another group. `onChange(of: selection.target)` runs `if oldTarget != newTarget { autoCycle.stop() }` with no guard; `stop()` ends the OutputGroup and releases both leases. A and B freeze on their last face, firmware still manual. Breaks table 3.4 row 1, R13, owner rule 8, the §2 defect "选中组内另一成员会悄悄关掉同步自动", and step 6a. It is a regression: base stopped only on `newTarget == .single`.
- Why it was added: the global `isRunning` drives the mode pill (BoardControlCenterView.swift:134, BoardControlCenterAccessory.swift:56, WatchLinkService.swift:287), and `start()` returns early via `guard !isRunning` (SyncedAutoCycle.swift:76). Deleting the line alone shows "auto" over an unrelated group and makes its Auto tap a silent no-op.
- Fix: (1) delete line 46 and its comment. (2) Add `isCycling(_ connection:)` to SyncedAutoCycle (`isRunning && output?.contains(c)`; `OutputGroup.contains` exists at OutputGroup.swift:165). (3) Use it in the two Control Center views and the Watch, also for a single board still in the cycle. (4) In `toggleAutoMode` (BoardControlCenterModel.swift:287-293) stop only when the cycle covers this scope; otherwise treat the tap as an explicit start (stop old, start new) or refuse; fix the start guard so it never reports success for a cycle on other boards. (5) Rewrite the test to assert `isRunning` stays true and `output.source == .automatic`; add a running synced cycle to the ViewingDoesNotClaim scope-change test.

**M2. Reconnect restore of video, performance and lip sync re-begins over the current scope and takes boards that were never in the activity.**
- Where: `App/BoardSyncCoordinator.swift:203-249`; `Features/Video/VideoPlayerModel.swift:275, 576, 722-734`; `Features/PresetLive/PresetLiveModel.swift:291, 613-625`; `Features/LipSync/LipSyncModel.swift:346-348`; `Services/BoardOutputArbiter.swift:162-169`.
- Scenario: play video on A alone. A drops (single-board group finishes with .linkLost; `output = nil`, video keeps playing locally). Switch target to {A, B}; B is scrolling user text. A reconnects on the Video page: `restorePlaybackFromBoard` -> `resumeBoardOutput(by: .automatic)` -> `arbiter.begin(.video, around: A)`, and `members(around:)` returns {A, B}. `request` always grants, so B's text lease ends and B gets video frames. Performance and lip sync take the same path. Breaks R4, R9, R13, row 29 and design lines 330-331.
- Fix: run the three restore calls inside `BoardOutputContext.$memberLimit.withValue([connection.boardIdentity ?? ""])`, or give `begin` an explicit members override used for `.automatic`. Follow-up: a second board from the same interrupted activity reconnecting later should join the existing group, not call `acquireOutput` again.

**M3. Unmute (Video) and the end of an audio interruption (Performance) restart output as a `.user` request over the current scope, with no confirmation.**
- Where: `Features/Video/VideoPlayerModel.swift:126-129, 527-576, 722-738`; `Features/PresetLive/PresetLiveModel.swift:819-826, 686-688`.
- Scenario: play video on A, change scope to {A, B} with B scrolling text, turn sound on. The isMuted didSet calls `play` -> `startPlayback` -> `acquireOutput(by: .user)` -> `begin(.video)` over {A, B}, then `previous?.end()`. B is taken with no dialog (a stitched B breaks the stitch too). A phone call or Siri ending does the same in Performance. Only the Play and resume buttons go through `confirmations.perform`. Breaks R6, R13, line 214 and row 29.
- Fix: a restart of a running activity reuses its lease. Add `keepOutput` to `startPlayback`; when `output?.isCurrent == true` skip `acquireOutput`; when output is nil leave `needsBoardResume` true so the confirmed "继续输出到面板" button handles it. Same keep-output path in `handleInterruption(.ended)`; at most an `.automatic` re-acquire limited to the previous members still in the page's mode. Tests: unmute and interruption end after a scope change to include another-mode board -> zero requests, zero frames to it.

**M4. Looking at another board cancels a text upload in progress on the board left.**
- Where: `App/RootTabView.swift:124-127, 135-140`; `App/BoardSyncCoordinator.swift:83-85`; `Features/Text/TextViewModel.swift:127-151, 902-905`.
- Scenario: single target A, Text page, tap 发送 on a long text. While uploading, pick B in 控制对象. The `.task(id:)` restarts with B's generation; `isResumeOnly` is false because the link changed, so `textModel.connectionChanged()` -> `releaseOutput()` cancels `uploadTask`. `checkSubmission` throws, `uploadBlob` sends BLOB_ABORT to A, and A's `.text` lease stays granted with nothing bound. If B's status is nil, `observe(status: nil)` does the same. fpsSender drain to A is cancelled too. Breaks R13 and the 3.10 row "连接 / 换板后的同步".
- Fix: (a) call `connectionChanged()` only on a reconnect of the same link (or drop it; `checkSubmission` and `outputLeft` already cover link loss). (b) In `observe(status:connection:)`, ignore status from a connection that is not `outputConnection`. Add a ViewingDoesNotClaim case: send on A held mid-chunk, look at B, resume -> A got BLOB_END, no BLOB_ABORT, still holds `.text`.

**M5. Leaving the 口型 tab stops lip sync on all its boards, and the tab-switch test cannot see it.** (The selection-pages reviewer listed the behaviour as a nit; the tests reviewer's finding was confirmed as must-fix.)
- Where: `App/RootTabView.swift:108-117`; `ios/RinaBoardTests/ViewingDoesNotClaimTests.swift:51-84`.
- Scenario: start lip sync on A and B, switch 口型 -> 文字. `onChange(of: selectedTab)` calls the global `lipSyncModel.stop()` (this branch changed it from the per-board `stop(connection:)`), which sends the closed-mouth frame to both boards and ends the activity. R13 and R1: switching tabs ends no activity; the only listed auto-end is suspend/lock and real member drop. The test mounts a private `Pages` TabView without RootTabView's handler and starts no lip sync, so it stays green either way.
- Fix: remove the stop from the tab handler. Resolve the microphone / `.playback` audio-session conflict where the design puts it: starting 演出 is an explicit start of another engine and goes through the arbiter's board-busy confirmation (rows 26/27 or R12). If the owner wants the mic released on tab leave, write it into R13 first. Move the tab reaction into a named function shared by RootTabView and the test, and add a case with lip sync running across tab switches.

#### Should-fix

**M6. Text, Performance and Video main buttons send without confirmation while the board is still being read.**
- Where: `Services/ConfirmationPresenter.swift:87-89, 95`; `Features/Text/ScrollTextView.swift:318, 326, 362-364`; `Features/PresetLive/PresetLiveView.swift:136`; `Features/Video/VideoPlayerView.swift:173`.
- Scenario: B just connected, status nil (longer if setup getStatus failed); it is actually in lip sync from another device. Tap 发送: the presenter drops unknown boards from request and context, decide() returns .proceed, text goes to B. ControlView (:296) and LipSyncView (:68) disable on `isReading`; the other three do not. Breaks 3.10 "读取中（unknown）" and R14.
- Fix: add `scope?.isReading(for: page) != true` to `canSend` / `.disabled` on these three pages, only when starting (pause/stop stay reachable). Optionally make `perform` refuse while reading.

**M7. Reconnect restore runs only for the active board, so it fires later when the user merely looks at that board.**
- Where: `App/RootTabView.swift:135-140`; `App/BoardSyncCoordinator.swift:203, 211-221`; `Services/BoardOutputArbiter.swift:108-123`.
- Scenario: lip sync on A; look at B on the 嘴形识别 tab; A drops and reconnects in the background (nothing restores it, contrary to R9). Minutes later switch to A: `takeInterruptedActivity(A)` returns .lipSync and `start(resumingStreamID:)` opens the mic and sends to A because of a scope change. If lip sync ran on B in between, the user instead gets "无法恢复原来的嘴形同步" for looking at A.
- Fix: act on the interrupted entry only when `isGenuineReconnect` (still consume it otherwise). Full fix per 3.10: drive the restore per board from `onBoardReported` or each connection's transition to .connected, and keep RootTabView's sync read-only.

**M8. Viewing a board that is scrolling text takes its `.text` lease automatically and lets the page retune a scroll this app never started.**
- Where: `App/BoardSyncCoordinator.swift:207-210`; `Features/Text/TextViewModel.swift:729-777, 910-912`; `App/RootTabView.swift:127`.
- Scenario: another phone starts a single-board scroll on B. Look at B (or B connects, or a status arrives). `restoreOnConnect` checks font/meta/frame count but not ownership, calls `arbiter.request(.text, by: .automatic, continuing: true)` and sets `outputConnection = B`, so `controlsScroll(B)` is true. Speed, loop, seek and step then drive the foreign scroll with no "接管控制…". Breaks R13, 3.10 (line 328, row 359), row 24 and row 29.
- Fix: claim only with local evidence of ownership (recorded timeline ids this app uploaded, or `interrupted == .text`); otherwise bind for display only. Gate `seek`/`stepFrame` on `controlsScroll`. Show "正在由其他设备滚动" with "接管控制…" (row 24 confirmation) when the board scrolls and controlsScroll is false.

**M9. Looking at another board pauses a performance or video that is playing locally after its own board dropped.**
- Where: `App/BoardSyncCoordinator.swift:161-164`; `Features/PresetLive/PresetLiveModel.swift:594-609`; `Features/Video/VideoPlayerModel.swift:687-708`.
- Scenario: performance on A; A drops (`output = nil`, audio continues as local preview). Look at B showing a face: `playsElsewhere` is false because output is nil, so `performance.pause()` runs. Video the same. Contradicts the comment at :91 ("Nothing is stopped here").
- Fix: skip the pause on a scope change (`isScopeChange = previousKey != nil && previousKey.link != key.link`), or remember the boards `suspendBoardOutput()` detached and pause only on a report from one of them. Add the test with `.linkLost` then select B.

**M10. With a group target, every page except Text shows and sends to the active board even when it is not in the group (hidden primary).**
- Where: `Services/PageScope.swift:47-49, 63-79`; `Services/BoardOutputArbiter.swift:162-169`; `App/ControlTargetWiring.swift:65-71`; `Features/Connection/ConnectionView.swift:369-375`.
- Scenario: target mirror group {B, C}, then tap board A in Settings › 连接 (only `sessions.select(A)`); also after a launch restore or a group choice with no member connected. Text page and Control Center show the group; Control, LipSync, Performance, Video, BoardStateCard and confirmations show A, and sends go to A only. Old behaviour (base kept primaryID nil in this case) and 6b is meant to finish it, but a 6a-only build exposes the mismatch.
- Fix: add `arbiter.scopeMembers()`; build PageScope.boards and page-initiated `begin`/`peers` from it; keep `members(around:)` only for Watch-picked boards; drop the Text-only special case. Do not fix by calling showMember on every active change (that would undo the user's Settings choice).

**M11. Performance, Video and LipSync status and transport come from the singleton model, not from the scoped board.**
- Where: `Features/PresetLive/PresetLiveView.swift:66-69, 119-136`; `Features/Video/VideoPlayerView.swift:119-122, 161-173`; `Features/LipSync/LipSyncView.swift:88-91, 139-143`.
- Scenario: video on A, look at B (face). The page says "正在输出到面板" for B, which gets nothing; 暂停/停止 act on A's playback outside the scope; the state card's switch is greyed. Lip sync the same ("停止同步" stops A). Breaks 3.10 and risk 15.
- Fix: add `plays(on:)` to the three models; use `playsHere = isPlaying && plays(on: connection)` (and an own relation) for the status line, pause/stop and BoardStateCard; grey the board transport when playing elsewhere. Add a 6a UI test.

**M12. The 板上 preview shows a stale frame for boards in another mode.**
- Where: `Features/Boards/BoardStateCard.swift:139-146, 200-202`; `Services/BoardConnection.swift:858, 1277`; `Features/Control/ControlViewModel.swift:1222-1227`.
- Scenario: look at B while it scrolls, plays lip sync from elsewhere, or shows a face picked with its own buttons. `OnBoardFrames` draws `currentFrame`, set only by the handshake, by `getFrame()` (whose only caller is gated to control mode) and by this app's `setFrame`. There is no frame event. The preview stays frozen. Design 3.10(1): the preview shows what the board outputs now.
- Fix: in `OnBoardFrames`, call `getFrame()` (read-only, no arbiter) on appear and every ~250-500 ms for boards whose mode animates, and on status change otherwise; optionally render text scroll from PreviewSync. Test that it sends GET_FRAME and no arbiter request.

**M13. Looking at another board throws away the unsaved editor draft.**
- Where: `App/BoardSyncCoordinator.swift:87-90`; `Features/Control/ControlViewModel.swift:379-387, 389-424, 433-437`; pinned by `DualBoardHostStressTests.swift:365-368`.
- Scenario: draw on A, look at B, look back at A: `boardDidChange(to: B)` -> `discardDraft` resets frame, undo and the stored draft. Choosing a group goes through `showMember` and does the same. Design 3.10 keeps 编辑草稿 while viewing, 4.3(8) keeps the draft global until step 10, line 330 names this as old behaviour to replace.
- **Owner decision needed:** the code cites a 2026-09-13 owner decision ("An unsaved drawing never follows the user to another board"). Confirm that the 2026-11-12 design wins.
- Fix (if it does): delete the `boardDidChange` call in BoardSyncCoordinator; make `draftBelongs(to:)` not discard (or only adopt an owner when `draftBoardID == nil`); update the stress test and add a draw/look-away/look-back test.

**M14. Group mode controls are gated on the page's current board being connected (leftover primary).**
- Where: `Features/ControlCenter/BoardControlCenterView.swift:114, 862`; `BoardControlCenterAccessory.swift:102-104, 148`; `Features/Control/ControlViewModel.swift:749-751`; `Features/LipSync/LipSyncModel.swift:331`.
- Scenario: group {A, B, C}, A is the active board and drops. Prev/自动/next are disabled, live preview edits are dropped, lip sync says 请先连接璃奈板, while B and C are reachable. §3.6: controls work while at least one selected board is connected; settings already follow that (`peerSettings.isAvailable`).
- Fix: `anyConnected(around:)` on the arbiter; use it for the output controls, live preview and lip sync start; keep `isConnected` for connection-status rows. Unit test with A down, B up.

**M15. A stitched scroll is ended when the last connected member is taken while another member is only dropped.**
- Where: `Services/BoardGroupCoordinator.swift:1090-1103, 2313-2347`; `Services/BoardOutputArbiter.swift:108-116`.
- Scenario: stitch {A, B} playing. B drops (source nil, still in the activity per R9). A face to the group takes A: `stillHeld` counts only `.group` sources, so `markSupersededByControl()` clears everything with no wire stop and no pending stop. B reconnects still scrolling its half; nothing rejoins, re-anchors or stops it, and adoption never fires. Not a regression (base did the same) and steps 7/8 schedule the full fix, but it is wrong under §3.7/R9 now.
- Fix: count a dropped, non-evicted member as still holding the stitch in `stillHeld`; or record a pending stop_scroll per offline member and send it on reconnect if it still reports the old timeline (§3.4 line 217).

**M16. A setting changed while a board was offline is silently dropped after an app relaunch.**
- Where: `Services/PeerSettingsDispatcher.swift:51-52, 199-204, 300-363`; `RinaCore/PeerSettings.swift:156-161`.
- Scenario: independent boards A, B in scope, B offline. Set brightness 150: `intents[B]` is persisted, `Link.pending` is memory only. App is killed and relaunched; B connects reporting 80; a fresh Link has empty pending, so `reportReplacesRequest(150, 80, nil, false)` is true and the intent is deleted. B never gets 150 and no difference chip appears. Within one session it works. Breaks 3.5 设置 row and decision 6.
- Fix: persist `pending` per board with its unitKey (e.g. `sync.pending.v1`), restore it when a Link is first created if the unitKey matches. Keep the first-report-replaces rule. Test with a new dispatcher on the same defaults.

**M17. Editor live preview does not resume on a member that reconnects.**
- Where: `Services/OutputGroup.swift:138, 243-254`; `Features/Control/ControlViewModel.swift:749-768`.
- Scenario: live preview over {A, B}; B drops and returns. `.manual` groups never rejoin, so B is removed from members; `isCurrent` stays true via A, so `beginLiveOutput` never runs again and B keeps its old face. Design 3.5 帧流 row lists live preview among streams where a returning board gets the last frame. `isWhole` exists and is tested but has no caller.
- Fix: in `pushLiveIfNeeded`, rebuild when `liveOutput?.isWhole != true && showsPlainFaces(around:)`. Add a drop/bring-back test.

**M18. Brightness on several boards is set as one absolute value, not moved relatively (F1).**
- Where: `Features/ControlCenter/BoardControlCenterModel.swift:93-101, 236-242`; `Services/PeerSettingsDispatcher.swift:167-184`; `BoardControlCenterView.swift:773-810`.
- Scenario: A at 40, B at 160; drag the slider slightly; both become the slider value. F1 (owner instruction, step 4) requires clamp(v_u0 + Δ) per unit, average thumb, per-unit sliders and 全部同步. F1 was added after the step-4 commits, so this is drift, still binding.
- Fix: as in section 2b F1: a pure `relativeBrightness` in RinaCore, `beginBrightnessGesture` / `setBrightness(delta:)` / `syncAllBrightness(to:)` in the dispatcher, per-unit rows, app-side clamp to reported min/max, Watch crown on the same path.

**M19. A board taken by an on-board button stays in the synced cycle and gets the next frame (R8/F2).**
- Where: `Services/OutputGroup.swift:281-301, 321-357`; `Services/SyncedAutoCycle.swift:192-209`; `Services/BoardOutputArbiter.swift:127-129`.
- Scenario: synced cycle on A and B; press B1 on B (lastReason `gpio_B1_next_saved_face`). Nothing in the app reads gpio; B's lease stays current, the next tick overwrites the press, and 在板上操作 / 已退出同步 never appear. R8, row 33, decision 31 and step 5's own verification test require only B to leave.
- Fix: in `boardReported`, release the lease of a board holding a non-.group grant when a new report shows a gpio_B1/B2/B3 reason with a changed picture or mode (compare with the previous report). Make OutputGroup mark that member as left so `rejoinReturned` does not pull it back. Record an on-board flag for the card. See D2 for the stream limitation.

**M20. A returning member is put back into a frame stream without checking what it now shows.**
- Where: `Services/OutputGroup.swift:281-299`; `Services/BoardOutputArbiter.swift:108-116`.
- Scenario: synced cycle on A and B; B drops; another client starts a text scroll on B; B reconnects. `rejoinReturned`'s only guard (`output.source == nil`) is always true after a drop, so it opens an `.automatic` lease and sends `lastFrame`, overwriting the other device's scroll (SET_FRAME takes over regardless, protocol.cpp:1688-1690). R9, R11 and 3.8 forbid this; BoardSyncCoordinator already avoids it.
- Fix: regrant only if the board's status shows it idle in control mode or still in this stream (no text/scroll/group-timed, no other outputStreamID); skip while status is nil; otherwise treat as taken. Test with the fake B in text mode.

**M21. 'Only send to boards already in this mode' on a board-library face sends the active board's library id to a different board.**
- Where: `Features/Faces/FaceLibraryView.swift:401-407`; `Services/ConfirmationPresenter.swift:73-76`; `Features/Faces/FaceLibraryModel.swift:444-456`.
- Scenario: group {A, B}, A active and scrolling, B on a face. Tap a face from A's library, choose "only the 1 board already in face mode". `shared` is false (one recipient), so B gets `apply_saved_face` with A's index/id: firmware returns 404 "saved face not found" (shown as a stale-list error on A) or B shows its own different face.
- Fix: `shared = !(members.count == 1 && members.first?.connection() === connection)`. Test next to ModeSwitchConfirmationTests row 27.

**M22. Turning the synced auto cycle off asks a mode-switch confirmation about boards it never touches.**
- Where: `Features/ControlCenter/BoardControlCenterView.swift:144-147`; `BoardControlCenterAccessory.swift:475-479`; `BoardControlCenterModel.swift:287-290`.
- Scenario: group {A, B, C}, C scrolling. Start auto on A and B only, then tap the pill to stop. `perform(.auto)` always runs, so the dialog asks "把“C”切换到表情…？"; confirming only stops the cycle and C is untouched. Row 30 and line 216: stopping never asks.
- Fix: when `isAutoModeOn`, call the model directly without `perform`; ask only when turning on. Test: stopping with a text-mode member does not set `pending`.

**M23. Debug commands, including the simulated B4/B5 brightness buttons, take the board's lease with no arbitration or confirmation.**
- Where: `Features/Debug/DebugViewModel.swift:794-800`; `Features/Debug/DebugView.swift:376-392`.
- Scenario: video on A; Settings › Debug › "B4 亮度−": `arbiter.request(.debug, by: .user)` (non-continuing) ends the video lease and `outputEnded(.taken)` pauses the video. R5 says brightness needs no grant; 3.9 line 290 routes debug output on another-mode boards through row 26. Old behaviour (base did the same), now required by the design.
- Fix: send R5 settings buttons (B4, B5, B3B1, B3B2, B6) as plain `connection.command` with no lease; for output commands check mode and raise the row-26 template when more than one board is known. Test: video lease survives B4.

#### Test gaps confirmed on mb (should-fix)

- **T1. The "viewing is not claiming" tests do not run the app's connection sync.** `PageRigTestSupport.swift:84-92` mounts pages plus ControlTargetWiring but not RootTabView's `.task(id:)` / status `onChange`, so `connectionChanged`, `restoreOnConnect`, `boardDidChange`, `takeInterruptedActivity` and the pause paths (M4, M7, M8, M9, M13) never execute in `ViewingDoesNotClaimTests.swift:88-110`. Nothing running is started before the scope change. `BoardSyncCoordinatorTests.swift:50` pins the reset-on-switch. Fix: extract a `BoardSyncWiring` modifier used by both RootTabView and PageRig; start a cycle, a held upload, lip sync and a performance before changing scope and assert nothing ended.
- **T2. The rig freezes the page environment's BoardConnection at mount.** `PageRigTestSupport.swift:92` injects `current` once; the app re-reads `sessions.active.connection` (RinaBoardApp.swift:173). Fix: a wrapper view that injects `sessions.active.connection` in its body.
- **T3. Mode-switch confirmation tests call ConfirmationPresenter with hand-written closures, not the pages' buttons.** `ModeSwitchConfirmationTests.swift:34-43, 134-139, 204-227`. Removing `confirmations.perform` from LipSyncView, VideoPlayerView, FaceLibraryView, ControlView, PresetLiveView or the Control Center keeps everything green. The only end-to-end test (ModeSwitchUITests) covers Text only and skips without emulator logs. Fix: move each page's action into a shared non-View function used by both.
- **T4. Table 3.4 rows 30, 31 and 33 have no decision-table test** although the header says one test per row (`OutputArbitrationTests.swift:4-6`). Row 30 has no Request case at all. Fix: testRow31, testRow33, and a `stopActivity(boards:)` request plus testRow30; or correct the header and test them where they live.
- **T5. Row 13 test requires removing or forgetting one member to stop the whole stitch** (`OutputArbitrationTests.swift:203-217`, code `OutputArbitration.swift:497-501`). Binding row 13, §3.7 and decision 30: the member leaves, the rest keep playing. Spec drift (snapshot's design copy still had the old row); no app caller yet, so step 7 would inherit it. Fix: `Plan(boards: [board], leaving: isLocked ? [board] : [])`; keep `.deleteLayout` stopping.
- **T6. Row 20 test requires moving one member into a new stitch to stop the old stitch for everyone** (`OutputArbitrationTests.swift:283-293`, code `OutputArbitration.swift:474-482`). Row 20 and §3.7: the old group's other members continue. Fix: `leaving` instead of `stopsPlayback`; update testRow20. (The nit "decision table stops the whole old stitch" in the arbitration area is the same issue.)
- **T7. The board-button rule (row 33) is tested only with one board** (`PeerSettingsDispatcherTests.swift:395-417`); nothing simulates gpio_B1/B2/B3 for R8. Current code looks correct; the gap is coverage. Fix: two-board test (B gets no write, keeps intent; summary mixed), and the step-5 R8 test the design names (line 782).

### 3.2 Settings (settings @ e804d1d)

#### Must-fix

**S1. Adding or tapping a board in the add-board sheet changes the control target and cuts off the controlled board's output.** (Also raised as a merge hazard; on the merged tree it moves the scope and turns off live preview, see section 4.)
- Where: `Features/Connection/AddBoardView.swift:53-57, 125-131, 187, 206, 224`; `Features/Connection/ConnectionViewModel.swift:454-457, 487`; `Services/BoardSessionStore.swift:316-322`.
- Scenario: A is controlled and scrolling. Settings › 连接 › 添加璃奈板…, tap B (even a row already marked 已连接; the select runs before the connected guard). `selectSession` calls `sessions.select(B)`, which invalidates A's lease and makes every page control B. Bonjour, manual host and hotspot (`connectHotspot` at :457/:487) do the same. Breaks settings-revamp lines 35 and 198; saved boards already use `connectSavedBoard(selects: false)`. No test covers it.
- Fix: resolve sessions with `backgroundSession` and never select (allow `select` only while the app is on its empty first session, `sessions.active.boardID == nil`, matching ControlTargetWiring's `isUnbound`); add `selects:` to both `connectHotspot` overloads and pass false; optionally `settingsBoard.choose(...)` the new board. Test BLE, manual and hotspot paths keep `sessions.active === A` and A's lease.

#### Should-fix

**S2. A page shown beside the category list without being opened keeps the previous board's details under the new board's title; Save Name can rename the wrong board.**
- Where: `Features/Settings/SettingsView.swift:102, 125`; `Features/Settings/BoardSettingsView.swift:94-97`; `Features/Debug/DebugView.swift:80-83`; `Features/Connection/ConnectionViewModel.swift:197-222`; `Features/Settings/SettingsWorkspace.swift:212-234`.
- Scenario: one-column, open 璃奈板信息 for A, back out, widen (split shows it passively), pick B in 正在设置. The task returns at `guard !isPassive`, nothing clears the details; title says B, data is A's; 保存名称 renames B to A's name. 调试工具 shows A's status/power/raw JSON under B.
- Fix: local-only `clearBoardDetails(unlessFor:)` in the passive branch; `pageShownPassively(sessionKey:)` in DebugViewModel. No request to the board.

**S3. Replies that arrive after the config board changes are written into the new board's page (rename, Wi-Fi scan, provisioning status).**
- Where: `Features/Connection/ConnectionViewModel.swift:266-286, 987-993, 998-1023`; `Features/Settings/SettingsWorkspace.swift:159-161, 212-234`; `Features/Connection/BoardNetworkSettingsView.swift:183-188`.
- Scenario: 保存名称 on A, switch to B before the reply: A's name lands in B's field (or blocks B's real name via the isEmpty guard), and the next save sends A's name to B. A's scan reply refills B's list and the password sheet sends credentials to B. `homeProvisionStage` is never reset.
- Fix: a `boardEpoch` in ConnectionViewModel bumped by `boardScopeChanged()` and `resetBoardDetails()`; guard every post-await write; call it from `boardChanged(to:)`. Keep the saved-board store update unconditional.

**S4. Settings actions that break a playing stitched group run without the required confirmation; the reboot dialog says other boards are unaffected.**
- Where: `Features/Connection/ConnectionView.swift:211-214`; `Features/Connection/BoardLinkSection.swift:107, 125-135`; `Features/Debug/DebugView.swift:251-257, 285-289, 317`; `Features/Settings/SettingsView.swift:481-487`.
- Scenario: B is slot 2 of a playing stitch. 断开, changing 连接方式, sending a non-all-on pattern, 帧数据测试 › 发送, or B6 all act at once; `begin(.debug)` evicts B via the takeover handler. Design §3 line 217, §6 line 453 and rows 15/16/18 require a dialog naming board and group. The 重启 text hides that the picture loses a slot.
- Fix: `SettingsWorkspace.stitchedMembership(of:)` (same reads as Forget at ConnectionView.swift:279-292); gate these actions with a row 15/16/18 dialog; switch the reboot text when the board is a playing member. B6 per R5: send without the debug lease rather than adding a dialog.

**S5. Log lines from the debug page are filed under whichever board is chosen when the reply arrives; changing the config board logs a false connection-state line.**
- Where: `Features/Debug/DebugViewModel.swift:174, 222-223, 462-490`; `Features/Debug/DebugView.swift:28, 86-89`.
- Scenario: run a command on A, switch to B before the reply: the result is filed under B. Switching from connected A to offline B logs "连接状态：未连接" though neither link changed.
- Fix: capture `logBoard` before the first await and pass it to every later log call; pass the connection identity with state changes and skip logging when the identity changed.

#### Nit

**S6. The 主控 badge is still drawn** (`Features/Groups/GroupMemberStatusList.swift:37, 61-75`), though settings design step 1 (line 432) deletes it. It marks whichever member equals `fanOut.primaryID`, not always the first row. Already gone in mb; only matters if settings ships before mb. Fix: delete the block and the `isPrimary` parameter; take mb's file at merge.

### 3.3 Fixes (fixes @ d5adf09)

**F1. (should-fix) The hardware error-path test still expects an empty error text for set_mode.**
- Where: `ios/RinaBoardTests/MacErrorPathHardwareTests.swift:201-206`; firmware `esp32s3_firmware/src/protocol.cpp:1382`; host test `test/host/board_findings_cases.cpp:22-25` expects "invalid mode".
- Scenario: flash the fixes firmware and run `testMalformedAndOutOfRangeCommandsOnBothBoards`: exact compare throws `expected error text "", got "invalid mode"` on every board, and later cases in the sequence never run.
- Fix: `text: "invalid mode"` and update the comment.

### 3.4 Design (binding multi-board design)

**D1. (should-fix) R8's "look only at groupTimed" rule also fires on the app's own pause, step, speed change and re-upload; the §5 pause-before-re-upload workaround triggers it too.**
- Where: firmware `scroll_session.cpp:58-68, 147-148, 230, 269, 395, 423`; app `BoardGroupCoordinator.swift:486-492, 1987-1988, 2247`; design :161 (R8), :511-513 (§5 workaround 1), :786 (step 8).
- Scenario: stitched text plays; user taps Pause (R6 whole group); app sends pause_scroll and scroll_seek; every member reports groupTimed=false; R8 as written marks all members left and Resume refuses to re-anchor. Re-sending text (pause, then upload per §5) marks the member left mid-retransmit. The adoption code already knows paused groups report false.
- Fix: in R8/step 8, count groupTimed=false as a board-side exit only when the activity is playing and this app has not sent pause/resume/step/seek/set_scroll_interval/upload to that member since its last acknowledged group_start (per-member `appLeftGroupTiming` flag). Optionally also require a gpio_ reason or timeline change. Test pause/resume/resend with simulated telemetry.

**D2. (should-fix) Detecting a board-button press during a frame stream from telemetry (R8/F2/decision 31) is not reliable without a firmware change; §5 "no firmware change needed" is wrong here.**
- Where: `led_renderer.cpp:156`; `faces.cpp:123-139, 165-182, 270-278`; `protocol.cpp:444, 1689-1695, 2677-2688`; `buttons.cpp:107-119`; design :161, :507-509.
- Scenario: during lip sync, video or live preview at 10-30 fps, press B1 or B3 on B. The next SET_FRAME (33-100 ms) forces manual, overwrites lastReason and the picture; EV_STATUS goes out at most every 200 ms, so the app usually never sees the press. The multi-second auto cycle mostly works.
- Correction from the challenge: B1/B2 change `autoFaceIndex` in status (protocol.cpp:444, faces.cpp:130), which SET_FRAME never touches, so with 2+ saved faces they are detectable without firmware by comparing autoFaceIndex. B3 leaves no durable trace and needs firmware.
- Fix: firmware `buttonSeq` + `lastButton` in RuntimeState, bumped in `finishButtonAction` for handled gpio actions and published in status; R8/F2 treat a buttonSeq increase as "left"; update §5 and add a 30 fps stream test. If firmware stays frozen: autoFaceIndex for B1/B2 and document B3-during-stream as undetectable.

### 3.5 Needs a board

No challenged finding needed a real board to settle. Open items that only a board can answer:

- Full simulator, Mac lane and real-board suites on the merged branch (gstack success criterion; not run in this review).
- BLE/TCP ordering of pause_scroll, upload and group_start (the only part of probe 1 not covered by source).
- B3 GPIO wiring and debounce (R8 itself is settled from source).
- Per-board BLE frame-rate ceiling for multi-board streams (design step 5, risk 5).
- Step 8's real-board checks (B1/B2/B3 each pressed once, pause before resend, auto-mode restore), and on a board, confirming D2's stream-button behaviour.

### 3.6 Refuted (do not re-raise)

- Settings' layout test (`SettingsConnectionRowTests.testAddBoardSheetStaysUpWhileTheSettingsLayoutChanges`) crashes after the merge for lack of BoardSelectionStore/BoardRuntimeStore: refuted. `selectionStore` is read only for the Control Center row, which is absent on iOS 26 and outside the test's selection; the mode badge reads the runtime store only for online boards. It would trap only on an iOS 17-25 iPhone simulator. Optional hardening: inject both stores.
- "No app-level test that breaking a playing stitched scroll asks first; characterization tests pin silent breaking": refuted for this snapshot. Design step 6a (line 783, owner-decided line 793) treats a playing stitch as an ordinary text-mode board until step 7; ConfirmationPresenter.swift:83-84 marks it temporary; PageRelationTests.swift:69-75 already pins `.stitchConfirm`; the presenter-level tests are in step 7's list.

### 3.7 Unchallenged nits (one line each)

- ConfirmationPresenter leaves unreported boards out of the question but still sends to them (R11 gate missing) — ConfirmationPresenter.swift:74-89. (Related to M6.)
- An automatic request may replace a T0 manual face, against R4 "never same tier" — OutputArbitration.swift:368.
- `knownBoardCount` counts sessions (links), so a one-board user can get multi-board dialogs — PageScope.swift:43-45.
- Restore cannot detect a mirror-group-to-single change made in the old version — BoardSelectionStore.swift:56-76, SelectionMigration.swift:66-69.
- A stitched scroll still running after relaunch is not adopted while any member is offline — BoardGroupCoordinator.swift:617-636.
- The stitch is not re-anchored right away on foreground — BoardGroupCoordinator.swift:1130-1146.
- Per-board Settings pages miss items the design assigns to them — BoardNetworkSettingsView, BoardLinkSection, BoardSettingsView.
- 调试工具 still uses a segmented control instead of sections/sub-pages — DebugView.swift:49-76.
- Some dialogs live in page @State, so a layout change dismisses them; the Wi-Fi mode dialog does not name the board — ConnectionView.swift:24, BoardNetworkSettingsView.swift:14-63.
- The add-board list still marks the controlled board "当前" — AddBoardView.swift:121, 140-141.
- Every log flush copies the whole buffer and re-renders even when no new line passes the filter — DebugLogStore.swift:120-124.
- R8 marks B3 "unverified" but the source settles it: B3 always leaves group timing and erases the timeline — buttons.cpp:107-110, faces.cpp:165-171.
- Optional firmware item 6 (bump stateVersion on leaving group timing) already exists; physical brightness buttons reach the app only after up to 10 s on an idle board — scroll_session.cpp:331-333, state.cpp:142-161.
- A RinaLink "button" B3B1/B3B2 leaves group timing; the physical B3B1/B3B2 does not, despite a comment claiming they match — protocol.cpp:1489-1496, buttons.cpp:132-141.
- Real-board stress tests take leases with `output.claim`, bypassing the arbiter — MacExtraStressHardwareTests.swift:246, 576, 669, 914.
- A settings test writes a raw defaults key nothing observes, so that assertion cannot fail — SettingsBoardStoreTests.swift:140-141.
- The one-known-board UI test skips on any simulator with saved boards — ModeSwitchUITests.swift:32-33, 83-84.
- Member-drop characterization test cannot detect survivors being re-uploaded (corrected to nit; every-order test belongs to step 7) — MultiBoardCharacterizationTests.swift:206-231. Smallest fix: compare survivors' command lists before/after the drop, and BLOB_BEGIN counts after re-anchor and bring-back.

---

## 4. Merge hazards

Trial merges (`git merge-tree`, nothing written): **mb + settings** conflicts in Localizable.xcstrings (149 markers), ConnectionView.swift (4 regions), DebugViewModel.swift (1 region, clearUserFaces), tools/i18n/translations.jsonl (1 region). **mb + fixes** merges clean. **settings + fixes** conflicts only in Localizable.xcstrings from neighbouring lines. No catalog key is added by two branches, changed differently, or removed by one and changed by the other; no AppStorage key collides; no UI-test ID mb removed is used by settings.

| # | Hazard | Severity | Resolution |
|---|---|---|---|
| H1 | settings uses `ControlTargetKey` and `ControlTarget.resolved`, which mb deleted. ConnectionView:22/90, SettingsBoardPicker:92/120 and SettingsBoardStoreTests:64/140 merge without conflict and fail to compile. Re-adding the key compiles but is wrong: mb writes "" for every target except one stitch (SelectionMigration.swift:66-69), so a mirror group shows 控制中 only on the active board. | must-fix | Use `@Environment(BoardSelectionStore.self)` and `selectionStore.resolvedTarget` (as mb's SettingsView.swift:279). In tests build a real BoardSelectionStore, change scope with `selection.target = .group(id)`, assert `selection.target` and `boardSelection.v1` unchanged after `choose()`. Do not restore `ControlTargetKey`. |
| H2 | Clear-user-faces moved from DebugViewModel to SettingsView (settings) while mb routed the old site through the arbiter. Settings' new `SettingsView.swift:563` calls `connection.output.begin(.manual)`, failing `testOnlyTheArbiterTakesOrGivesUpALease`; `OutputRequestSiteTests.swift:223` still calls the deleted `clearUserFaces`; `testEveryRequestSiteIsListed` expects five DebugViewModel `.debug by .user` sites. | must-fix | Take settings' side of the DebugViewModel conflict. In `clearBoardFaces()` use `connection.arbiter.request(.manual, on: connection, by: .user).token`. In `requestSites` drop the fifth DebugViewModel entry and add `"Features/Settings/SettingsView.swift": [".manual by .user"]`. Replace the `clear_faces` step with a test that drives `SettingsWorkspace.clearBoardUserFaces` and asserts `.manual by .user`. |
| H3 | Add-board in Settings still selects its session (S1). On the merged tree that moves the scope, persists it to `boardSelection.v1`, and ControlTargetWiring turns off the editor's live preview. Neither branch introduced it; neither removes it; 6a may ship alone. | must-fix | As S1: `backgroundSession`, select only when `sessions.active.boardID == nil`, `selects:` on connectHotspot, `settingsBoard.choose(...)` after connect. Test that `BoardSelectionStore.selection` and `sessions.active` are unchanged. |
| H4 | ConnectionView conflict: mb's side brings back tapping a row -> `connectSavedBoard` -> `sessions.select` (scope moves) and drops Retry/Connect and the 控制中 hint; settings' side silently drops mb's step-1 mode badge and spoken mode. | should-fix | Take settings' row in all 4 regions, then re-add `let boardID = row.isConnected ? row.session?.connection.boardIdentity : nil`, an `HStack(spacing: 6)` with `BoardModeBadge(boardID:)`, and `.modifier(BoardModeAccessibilityValue(value:, boardID:))`. Keep settings' `open(_:)`. Read the target via `selectionStore.resolvedTarget` (H1). |
| H5 | Localizable.xcstrings: taking settings' file restores 主控 (`testNoBoardIsTheOneTheOthersFollow` fails; fixes also still has 主控). A correct key-level merge applies settings' deletion of 调试, but mb's `BoardModeBadge.swift:46` uses it, so the badge shows Simplified Chinese in en/ja/zh-Hant. | should-fix | Merge key by key: union of all additions; apply mb's 3 deletions (主控, 当前板子不在该组中，操作只作用于 %@, 未能同步表情) and settings' deletions except 调试 (keep mb's entry with translations). Check `grep -c '"主控"'` is 0 and 调试 has three localizations. Resolve settings + fixes the same way. |
| H6 | translations.jsonl: both branches appended at the end of the file. | low | Keep both blocks; no duplicate "k"; keep 调试. |
| H7 | 主控 badge in settings' GroupMemberStatusList (S6). | nit | Take mb's file. |
| H8 | Settings' layout test host lacks BoardSelectionStore (refuted as a crash on the project's iOS 26 destinations). | nit | Optionally inject BoardSelectionStore and BoardRuntimeStore in the host. |

Checked and safe: fixes' scripts (`EXCLUDED_SOURCE_FILE_NAMES="* 2.swift"`, conflict-copy refusal, test names and `TEST_RUNNER_RINA_MAC_BLE_ONLY` still match mb); fixes' RinaErrorText firmware-coverage test should give the same result on the merged tree if fixes is merged whole; fixes' BoardAPConnectionTests, MacBoardHardwareTests and MacSavedFacesHardwareTests use no API mb removed; settings' BoardSplitPage/DuoBoardWorkspace/DebugLogLinks add no environment requirements to mb's PageRig pages. The Mac-only test compile check was a symbol scan, not a type-checked build.

---

## 5. Test gaps worth closing, most valuable first

1. **Scope and tab changes while something is running**, through the real wiring (RootTabView's sync task and status observer, ControlTargetWiring, environment connection following `sessions.active`): start lip sync, a synced cycle, a video, a performance, and a held text upload, then switch tabs and scope. Assert zero writes, no lease change, nothing ended. (Closes T1, T2, M1, M4, M5, M7, M8, M9, M13.) Flip `testLeavingAGroupStopsTheSyncedCycle` and re-examine `testTwoSessionSwitchResetsThenRebindsTimeline`.
2. **Every page's real button routes through ConfirmationPresenter** (T3): mount the view or call the shared action function, assert `pending` is set with zero writes. Also: rows 30, 31, 33 and the F6 never-ask list at decision-table and presenter level (T4), including "stopping auto never asks" (M22).
3. **Automatic and implicit restarts never widen to the scope**: reconnect restore (M2), unmute and interruption end (M3), OutputGroup rejoin of a board now in another mode (M20), automatic text adoption of a foreign scroll (M8).
4. **The §3.7 no-primary invariant**: 3- and 4-board groups, members leave by every route and in every order; survivors get no stop, no re-upload, no leave-caused group_start, frame number keeps moving; the activity ends only with the last member. Fix rows 13 and 20 (T5, T6) first.
5. **R8/F2**: simulated gpio_B1/B2/B3 report makes only that member leave a synced cycle or synced text; next tick skips it; it does not rejoin (M19, T7). Add the D1 cases (pause/resume/resend never mark left).
6. **A user action against a playing stitch asks first** (text page with one member in scope; face page overlapping the stitch) — step 7.
7. **Source-scan tests the design asks for**: Features/Settings never writes BoardSelectionStore; page-appear closures contain no `arbiter.request`.
8. **Relative brightness as a pure function** (F1/M18), including the clamp case.
9. **After the merge**: choosing a config board leaves the scope unchanged, and changing scope leaves the config board unchanged, on the real BoardSelectionStore (H1, H3).
10. **Persistence**: offline setting survives a relaunch (M16).
11. **Fixes hardware test**: update the set_mode expectation (F1) before running the real-board suites.

---

## 6. What looked correct

- **Decision table**: rows 2-4, 7, 8, 10-12, 15-17, 19, 23-28 match the design, including "one intent, one dialog" (a stitch conflict never yields a second modeSwitch conflict; "only these leave" hidden when the request covers the whole stitch). Row 26 one-known-board exemption is correct. `resolve()` re-decides on confirm; ConfirmationPresenter rebuilds the request and rejects a changed scope; one pending dialog, free requests still run; `cancel()` on background; ConfirmationHost shows the dialog once. OutputArbitrationTests compares whole Plan/Conflict values; PageRelationTests matches the 3.10 table.
- **Leases**: BoardPlaybackCoordinator begin/claim/invalidate called only from the arbiter (R10), guarded by OutputLeaseCallSiteTests; `setFrame` throws without a token; no primary-board names in app, tests or packages.
- **OutputGroup**: rejoin uses its original members, skips boards another source holds, keeps a dropped member's slot and gives it the stream again (gated on source==nil and watchEpoch); per-member latest-frame-wins queues; delivery resolves on first success; leases release on link drop and on connect().
- **Selection**: BoardSelection normalise/expand/Codable; SelectionMigration for the four legacy shapes and the shadow write; deleted target group resolves to .single; page-appear and tab-switch paths only read local state; live preview off after any scope change and re-acquired only over plain faces; text speed/loop change only the draft unless controlsScroll; first-connection tab jump only on cold start; PageRelation is a pure function of BoardRuntime.
- **Sync**: SyncTimeline/GroupSchedule maths (wrap, alignment, retime, roll forward never backwards); SyncedAutoCycle survives .linkLost, ends only on .taken, holds in background, jumps to the clock index on foreground; a link drop does not end the stitched scroll; reanchor/rejoin re-check epoch and controlGeneration after every await; stop-versus-rejoin race is safe.
- **PeerSettingsDispatcher**: per-board writes with 3 retries; failed write keeps intent and shows a chip; leaving scope cancels the worker; offline change written on reconnect within a run; stitch keeps group intent; selection change writes nothing.
- **Settings**: config board kept apart from scope (`choose()` stores an id; saved-board dialling uses `selects:false`); destructive dialogs name the board and capture the connection; `boardChanged` drops flags; Forget captures ids and stops a playing group with a stated reason; routes and launch arguments; ⌘, only switches tab; log store caps, monotonically increasing ids, flush filtering, off-main redaction, per-board firmware subscriptions; no duplicate function controls.
- **Firmware (fixes)**: no false-return path leaves ERR text empty; wifi_scan requester set handles join, leave, back-pressure, failure, slot reuse and owed hand-off across BLE and TCP; RinaErrorText covers every firmware literal. One older harmless race (a wifi_scan in the same loop pass restarts the scan; requesters wait one extra scan within the app's 65 s).
- **Wire contract (mb)**: capability names, clock_sample timing, group_start validation and errors, telemetry and preview-sync fields match the decoders; identify is overlay-only; set_scroll_loop keeps group timing. Design assumptions confirmed: group_start clears pause flags and records no restore-auto (R7 needed and implementable); B1/B2 leave group timing; set_color/set_brightness do not; a replacement upload runs on the board timer and keeps pause flags; bootId detects reboot; no owner field (1 BLE + 2 TCP); battery overlay and B4/B5/B3B1/B3B2 animations only system-pause.

---

## 7. Recommended order of work

1. **Fix the owner-rule must-fixes on mb (still step 6a):** M1 (scope stops synced cycle, with the per-board `isCycling` display), M4 (text upload cancel), M5 (lip sync stop on tab leave), M2 (reconnect restore over scope), M3 (unmute/interruption). Flip the tests that pin the wrong behaviour in the same commits.
2. **Make the 6a tests real** (section 5 items 1-2: BoardSyncWiring in the rig, live connection, running activities; page buttons through shared action functions). Expect them to fail before step 1 lands; that is the point.
3. **Finish the remaining 6a should-fixes**: M6, M7, M8, M9, M11, M12, M14, M21, M22, M23. Get the owner's call on M13 (editor draft) before changing it.
4. **Fix settings S1 on its branch, then merge settings into mb** following section 4: H1, H2, H3 code changes, H4 and H5 by hand, key-level catalog merge with the two greps. Then fix S2-S5. Merge fixes (clean) after updating the set_mode hardware test (F1).
5. **Retrofit steps 4 and 5** before the 6b/7 release: F1 relative brightness with app-side clamp (M18), M16 pending persistence, M17 live-preview rejoin, M19 and M20 (R8 for non-stitched activities, rejoin check), M15 stillHeld.
6. **Amend the design**: D1 (R8 exception for the app's own transitions), D2 (button counter firmware item or documented limit), rows 13/20 in the snapshot copy, §3.5 bootId, §5 pause-flag result, F5 step-7 test wording, F7 "caps unknown". Then fix T5/T6 in the decision table.
7. **Correct the gstack report**: reword the "does not stop" defect, fix the probe mapping, replace probes 1-4 with host tests next to `test/host/audit_repairs_cases.cpp:491-558`, add the stream-button probe, restate the problem as what remains at aa06275, add the step 4/5 retrofits and the Retry exception, and do not gate 6b on probes.
8. **Then 6b, 7, 8 as planned**, with the step-7 changes listed under F3, F5, F6 in section 2b, and step 8's real-board checks plus the board-only items in section 3.5.
