# Owner decisions, 2026-11-13 ("全部使用推荐")
Confirmed as built:
- Video/performance refuse to start while lip sync holds the microphone (record in R13).
- Auto start on boards the running cycle does not cover is refused.
- Auto off takes only the boards in scope out of the cycle.
- A board still unread after 2 s is included in the output.
- Watch following the phone shows the phone's group.
- Takeover dialog wording as written (接管这块面板的滚动？).
Earlier open items, recommended option taken:
- Decisions 30/31/32: a / a / a.
- Order of work: follow the independent review's order; no probe-first gate. Button-reason strings and the button-press-during-stream unknown are checked in the real-board round.
- M13: the 2026-11-12 design wins: the editor draft is kept while viewing another board. Remove boardDidChange call in BoardSyncCoordinator, draftBelongs does not discard, update DualBoardHostStressTests.
- Live preview: off after a scope change. Debug tools: one long page. 多板组: in Settings as saved-layout management.
- Four merge behaviours kept as they are.
To do after the Mac fix run (one writer at a time): implement M13; amend design docs + gstack report; commit docs.

## New requirement (owner, 2026-11-13 late)
"在一个板子处于不同模式时，需要给出明确提示，在每一个页面中都要显示当前选择的板子所处的模式。"
- Every page shows the mode of the currently selected board (or each unit, for a multi-unit scope).
- When that mode differs from the page's own mode, the page says so clearly (not only a small label).
- To build after the Mac fix run (same worktree, one writer); verify on real boards.
- Owner: "在只连接着一块板子时，切换模式不需要二次确认。但是依然需要显示模式。" With exactly one CONNECTED board, a mode switch needs no second confirmation; the mode display stays. Check the rule counts connected boards, not known/saved boards.
- Owner (screenshot of the "璃奈板 … 未连接" BoardModeLine row): "现在两侧的column有重复的显示项目" / "不要重复放置此类window item". In the two-column layout (iPad, Mac) the board name+mode/state row must appear ONCE, not in both columns. BoardModeLine is mounted in BoardStateCard (page column) and in the control centre (board column). Rule: any board-status item is shown once per window; when the control centre column is visible it owns the row, and the page column keeps only the mismatch notice + its action. On iPhone (control centre is a pop-up) the page shows it. Add a test/scan for single placement per layout.
- Owner: "make this app compatible with at most 5 boards at once, with any combination." Up to 5 boards connected at once; any mix of single boards, synced selections and stitched sets (e.g. 5 singles; 2-stitch + 3 singles; 3-stitch + 2-stitch; 5-stitch; mixed BLE/TCP). Every limit, layout (switcher, per-unit sliders, mode line, stitch layout editor), and test must hold at 5. Only 2 real boards exist: 3..5 verified with fakes/simulated transports.
- Owner: "在macos上优化设置页面的显示方式，并且修复出现的interfacebug，比如显示的column可能会出现闪烁，可能会出现宽度不恒定等问题". macOS Settings: improve presentation; fix column flicker and non-constant column width (two-column Settings: menu left, detail right). Verify by screenshots on Mac at several window sizes and while switching categories/boards and during connection-state changes.
QUEUE for the app worktree (one writer): (1) mode-display run [running] -> (2) single placement of board status row -> (3) macOS Settings layout + flicker/width -> (4) 5-board compatibility audit/fix -> Mac build/install -> flash -> real-board test.

## Left open by the mode-display run (review round 3, HEAD 7879d18)
- should-fix: R3 tests in DualBoardHostStressTests / ControlDraftBoardSwitchTests call boardDidChange (now a no-op for viewing) -> drive real BoardSyncCoordinator.synchronize instead.
- OWNER: with ONE connected board that is a member of a stitch / timeline run by ANOTHER device, a tap now switches it with no dialog (ConfirmationPresenter.swift:104). Ask: keep (literal rule) or still ask in that case.
- nits: control-centre mismatch notice is footnote-size (make prominent); phone accessory hides mode when tab bar minimised; "N 块面板" counts units not boards.
- Owner (seen during round 1 on Mac): "切换模式的popup也需要有一个更合适的大小". The mode-switch confirmation on Mac Catalyst renders as a tall, mostly empty sheet (~335x370pt with text in the middle). Size it to its content (native alert/confirmationDialog sizing; compact width, no blank area), on Mac and iPad; check every ConfirmationPresenter / stitch-break / takeover dialog.
## Round 1 hardware findings (frozen build 2128bbf)
- PASS connect 2 boards: no mode change, no writes to the non-viewed board.
- PASS next/prev/auto on 48E09: logged with client + origin; 74801 silent.
- PASS Text tab opening sends nothing; mismatch notice shown ("is cycling faces automatically", Auto 3 s).
- PASS two connected boards: text send asks first; after confirm blob upload + MODE auto->manual reason=scroll_start restore_auto=1; 74801 silent.
- PASS choosing the Settings board sends nothing to it.
- UI: mode row duplicated in both columns (known, queued). Dialog oversized (above).
- UI: Expressions preview stays empty (0/370) "Synced" while the board shows a saved face.
- LOG nit: BUTTON line face=7->8 is 0-based while FACE apply idx=9/11 is 1-based.
- TEST LIMIT: the Target switcher is a pop-up menu; background control cannot open it and full-screen control was not approved, so target switching / groups / stitch not exercised yet.
- PASS one connected board: button reads "Switch to Faces and Show" (no ellipsis), no dialog, SCROLL stop + OUTPUT text->control logged with origin ble#0:set_frame.
- BUG (blocks stitch tests on Mac): Settings > Board groups says "Tap the plus at the top right to create one" but there is NO plus/create control on Mac Catalyst. Groups cannot be created on Mac.
- NEXT QUEUE after the running interface run: (a) Mac group-create control; (b) confirmation dialog sized to content; (c) a non-pop-up way to switch target on Mac (menu-bar "Board" menu with each board/group + keyboard shortcuts) which also makes background testing possible; (d) R3 tests through real sync path; (e) control-centre mismatch notice prominent; (f) preview "Synced" with empty draft while board shows a face.
## Round 1b (full-screen control, frozen build 2128bbf)
- PASS switch target to other board: only get_faces (read) sent; nothing to the board left.
- PASS two boards in different modes at once (74801 auto cycle, 48E09 text scroll); each got only its own commands.
- PASS group creation (Target menu > New board group…): nothing sent. CORRECTION: Mac CAN create groups via the Target menu; the Settings > Board groups empty state text ("Tap the plus at the top right") is wrong on Mac and offers no create control there.
- PASS choosing the group as target sends nothing; notice lists the board not in Text; send asks about that board; after confirm both get the same timeline, GROUP start at_us/lead logged, grp=1 on both.
- PASS selecting one stitch member alone: only get_faces; stitch continues.
- PASS taking a member out (faces send): dialog shown; 74801 GROUP exit reason=stop; 48E09 received nothing and stays grp=1.
- OBS: app re-anchors a stitched scroll every ~30.8 s (group_start reanchor=1) and it arrives late (lead_ms -30..-137), i.e. up to ~1 frame behind at 10 fps.
- OBS: 74801 was in auto before the stitch; after leaving the stitch it is manual (auto not resumed: MODE auto->manual origin set_frame).
- UI: Add-board list in the group editor closed by itself once after a few seconds.
- UI: Target row opens the menu only when the pink label is clicked, not the whole row.
- UI wording: group notice reads "1 board(s) not in Text mode: <board A> Text · <board B> Auto" (lists the board that IS in Text; "board(s)").
- UI: the stitch-leave dialog is the generic mode-switch dialog (no "only this board leaves / stop all" choice): step 7 not built.
- State left: 48E09 still playing the stitched scroll alone; 74801 manual, blank face sent.

## Owner 2026-11-14: "全部使用推荐" for the 16 recommendations
1 stitch dialog: only-this-board-leaves (default) / stop whole stitch / cancel; one-tap rejoin on the card.
2 auto NOT resumed when a board leaves a stitch by an explicit face send; auto resumes only when the stitch itself ends and the board was in auto before.
3 one connected board that is in a stitch/timeline run by another device STILL asks.
4 re-sync sent with ~400 ms future start (same lead as first start).
5 native alert sizing for every confirmation via the shared presenter. 6 status row once (running). 7 real "New board group" button in Settings>Board groups. 8 add-board sheet must not dismiss on status refresh (+test). 9 whole Target row opens menu. 10 menu-bar "Board" menu with boards/groups and Cmd1-5. 11 notice lists only boards not in the page's mode, proper singular/plural. 12 preview defaults to On Board when draft empty; "Synced" only after a real send. 13 control-centre mismatch notice prominent. 14 BUTTON log face numbering 1-based. 15 four firmware log nits. 16 R3 draft tests through real sync path.
Order: 5,7-13,16 -> 1 with 2-4 -> 14-15 + one re-flash -> final build + round 2.

## Owner 2026-11-14 (during round 2)
- REPORT: "stitch mode没有正常切换。第二块板子没有亮。需要修复这个问题。并且给出更加明确的切换提示和方案，包括多块板子拼接时，每一块板子的提示" -> find why board 2 stayed dark; clearer switch prompt/plan incl. a per-board line for every board when stitching several boards.
- RULE: while text is scrolling, reordering board positions (dragging boards in the preview) is forbidden: the drag is allowed to start but the board snaps back; positions can change only after Stop. The hint is NOT a pop-up: it is an inline note under the preview.
- Owner: "设置页面，进入submenu以后也要有正确的两栏菜单。" On Mac/iPad Settings, opening a sub-page (e.g. Board groups > a group, any pushed detail) must keep the two-column layout (category menu stays on the left). Seen: the group detail page takes the full window width and hides the left menu.
- DIAGNOSIS of "second board not lit": firmware renders correctly when a member joins (status lit=44-46, presentedFrame advancing, groupTimed=1, also with the member in firmware auto mode). The dark board came from the APP: (1) when the group is the target but a member is in another mode / left the stitch, the stitch plays on the other member only ("1 / 2 boards acknowledged") until the user presses "Switch to Text and Send…", which re-uploads to everyone; (2) "Show only on the 1 already in Faces mode" and the Expressions send pushed an EMPTY draft (0/370 lit) to the board, turning it dark. Fix: per-board lines in the stitch panel (each board: in stitch / in <mode> / offline / uploading %) with a per-board one-tap "Join stitch" that joins at the current position without restarting the others; never silently send an empty face (ask or disable Send when the draft is empty); group header must say "mixed" when members differ (it said "Stitched, 2 boards" / "Auto 3 s").
- App display bug: single target = a member playing the stitch -> Text page preview is empty, "Idle", 00:00.
- Owner: "板子切换位置的ui，需要做一个类似于apple原生桌面app排列时的样子，很有弹性的拖动和排序。" Board reordering UI: like rearranging app icons on the Apple home screen/Launchpad: pick up (lift/scale), other boards slide out of the way with spring animation, drop settles with a spring; interruptible. While text is scrolling: drag allowed but the board springs back, with an inline note under the preview (no pop-up); reorder only after Stop.
- Round 2 obs: Pause OK on both (same idx, seek aligns). Resume inconclusive (stop followed within 1 s) -> retest. After Stop: both boards restore a saved face; 74801 was in firmware auto before the stitch but ends manual (MODE auto->manual origin=restore_timer) -> violates rule 2 (auto should resume when the stitch itself ends). App shows "Taking over the previous group scroll" + the "not in Text mode" notice right after Stop.
- Drag during scroll today: order unchanged and nothing sent, but no inline hint under the preview.
- Round 2 PASS: group "show only on boards already in Faces" choice; switch all; group face send; synced next/auto (frames to both every 3.0 s, ~20 ms apart); cycle survives scope + tab changes (M1 on hardware); auto off on one board leaves the other cycling; stitch start with member in firmware auto (lit, presented frames); pause (same idx) and resume (future start, same frame) on both; stop clears both.
- Round 2 NOT YET: disconnect/reconnect a member mid-play, Live/video on a group, mirror mode, group brightness/colour, rapid switching, button press during stitch (owner pressed B1/B2 on 74801 while idle: logged as gpio).
- Group header shows "Auto 3 s" / "Stitched, 2 boards" when members differ -> should say mixed.
- Owner: "第一页没有正确提示板子处于其他模式。每一种模式都要有明确用户提示。" + "给出推荐的方案进行修复". Seen on Expressions with the stitch playing: notice exists but (a) On Board preview is a dark, almost empty grid, (b) wording "2 board(s) not in Faces mode: A Stitch · B Stitch", (c) header "Stitched, 2 boards" only, (d) no banner when the mode "matches" (idle/auto count as Faces) so nothing says what the board is doing. Recommendation given 2026-11-14 (mode banner always visible, per-mode wording table, per-board lines, preview placeholder, consequence-named buttons, page x mode test matrix).
- Owner 2026-11-14: mode-banner recommendation (8 points) APPROVED ('按推荐').
- Owner: "确保只有text scrolling有拼接板子的预览，但是其他模式没有。" -> spec A9.
- Owner: "set a default gap of 10px" -> new stitched groups default to a gap of 10 columns between adjacent boards (today 0). Spec B9.
- GAP TEST (frozen build): control is a -/+ stepper, range 0...8 columns (BoardGroup.maxGap = 8; StitchedScreenLayout rejects >8). While playing: + does nothing, note "The layout can't be changed while playing. Stop first.", nothing sent. After Stop: 0 -> 4; next send: bitmap 864 -> 900 bytes, 339 -> 347 frames on both boards, same timeline, both lit; content between boards is skipped. The preview draws the two boards at the same spacing for gap 0 and gap 4 (gap not visualised). CONFLICT: owner default 10 > max 8 -> raise the maximum (recommend 0...22, one board width) in app + layout validation; check firmware/bitmap limits.
- Owner: "现在第一页的预览没有同步。需要有一个手动同步按钮，放在第一行。确保只有text scrolling有拼接板子的预览，但是其他模式没有。" -> spec A10 (manual Sync button in the first row of 表情; preview must reflect the board), A9 repeated.
- Owner: "board group时，需要有清晰标注，每块板子哪一项里面都要有board group的名称。禁止同名board group" -> spec F1, F2 (follow-up pass).
- Owner (again): "mac上面的设置页面也需要正常宽度和两栏的显示" -> Mac Settings: normal, constant column widths and two columns on every page incl. sub-pages (interface run item 2 + F3).
- Owner (screenshot of control centre section "Board group control" with rows Name: Board groups / Mode: Stitch): "状态显示，不要写control，而且一行就可以显示完" -> spec F5.
- Owner: "the background stars are not flowing" -> spec F6. Cause (from code, not yet confirmed by experiment): RinaStarfield runs only while scenePhase == .active (RinaStarfield.swift:101); on Mac the window is inactive whenever another app is frontmost (it was "Kimi Code" when checked), so stars freeze although the window is fully visible.
- Owner: stars "should always animate, they are not related to board function, just a static property of the app" -> F6 revised.
- Owner: "保存弹窗有严重的卡顿和多余ui element问题" -> spec F7 (reproduced on Mac with a group target).
- Owner: "iphone ui有过大的错误" / "iphone ui有大量错误". First look (fix-pass build, iPhone 17 simulator, not connected, zh-Hans): preview takes ~45% of the screen and draws under the status bar/Dynamic Island; floating control-centre card covers page content (手动绘画 row, text editor, Settings list) and content peeks under the tab bar (no bottom inset); "未连接" shown three times (under preview, banner row, second row); first row has four cramped buttons; tab says 设定 while the page title says 设置; control-centre card also floats over Settings. Full audit started.

## Fix pass B1-B9: what was built, and what was not (2026-11-14)
- B5 (re-sync with a ~400 ms future start) was NOT built, on purpose. Firmware (`scroll_session.cpp` group_start, `group_math.h`) applies a group_start on arrival and shows `startFrame` until `atUs`: a future `atUs` sent to a board that already plays makes it jump about 4 frames ahead and freeze for the lead, every 30 s. The negative `lead_ms` (-30..-137 ms) in the log is by design: the re-sync is dated at the last frame boundary at or before now, and the firmware computes the frame from absolute time, so it is exact however late the command arrives. The 400 ms lead stays for a fresh start and for resume, where the boards are not moving. Pinned by `testReSyncOfAPlayingStitchIsNeverDatedInTheFutureAndKeepsTheFrame` and `testUpdatePlaybackNeverSendsAFutureAtUs`. To make boards line up better, the lever is the clock-offset estimate, not the lead. OWNER: confirm.
- B9: default gap 10, maximum 22 (assumption: one board width; also the largest per-gap value valid with 5 boards, 5x22 + 4x22 = 198 <= the 200 column firmware limit). Text capacity at 5 boards and gap 22 is 2697 columns (2809 at gap 8); a longer text is refused with the existing "too wide" error. Existing groups keep their saved gaps. The gap control is still a stepper (owner calls it a slider).
- B2: joining is offered while the stitch plays; joining a paused stitch is not offered.
