# Fix pass after the interface run (owner-approved, 2026-11-14)
Source of truth for wording of owner requests: owner-decisions-2026-11-13.md (same folder).

## A. Mode banner (first; others build on it)
A1 Every page (表情, 板上表情 sheet, 文字, 口型, 演出/视频, editor) shows ONE always-visible mode banner at the top of the page column: neutral when the board matches the page ("正在显示表情 · 手动", no button); orange when in another mode (what it is doing, what this page's action will do, one button); orange "混合" with one line per board for a multi-board scope with different modes; blue+lock when driven by another device (who, takeover button); grey when not connected (connect entry).
A2 One shared wording table for every state: idle, manual face, auto cycle (firmware), synced cycle, text scroll, stitched scroll, lip sync, performance, video, another device's timeline, not connected. e.g. "正在与另外 1 块面板拼接滚动文字".
A3 Multi-board scope: one line per board: name, mode chip, per-board action (in stitch / in <mode> → "加入拼接" / offline / uploading %).
A4 "On Board" preview never blank: while scrolling/video/performance show the synced frame (by frame index) or a mode placeholder with progress.
A5 Buttons name the consequence ("切换到表情并显示…"; in a stitch: "让此面板离开拼接并显示…").
A6 Send disabled with a reason when the draft is empty (never push a blank face).
A7 Control-centre column: mode chip per board; group summary "混合" when members differ (not "Stitched, 2 boards"/"Auto 3 s"). Status items appear once per window (already done in 5f507cd/7b97bef).
A9 Only the 文字 page shows the stitched multi-board preview (boards side by side as one wide display). Every other page (表情, 口型, 演出, 视频, editor) shows a SINGLE board preview even when the target is a group or a stitched set (the content goes to every board identically); the per-board lines of A3 carry each board's state instead. Today 表情/口型/演出 show the two-board stitched preview with a group target. Test: preview kind per page for single, synced and stitched scopes.
A10 表情 page: the preview is not in sync with the board (shows an empty/stale drawing marked Synced while the board shows something else). Add a manual 同步 button in the FIRST row of the page's buttons (with 发送 / 板上表情 / 保存): it reads what the board shows now (read-only GET_FRAME for each board in scope) and puts it in the On Board preview; it never writes to a board. The status text under the preview says truthfully whether preview and board match (同步 / 未同步 + when last read). Auto-refresh the On Board preview after connect, after a send, and when the board reports a change (status/preview-sync event), without polling full frames during scroll.
A8 Tests: page x state matrix (6 pages x 11 states) for banner text + button; real-board pass.

## B. Stitch
B1 Stitch-leave dialog: "仅此面板离开" (default) / "停止整个拼接" / "取消"; one-tap "重新加入" on the board card afterwards.
B2 Per-board "加入拼接": joins at the current position without restarting or re-uploading the others.
B3 Auto resumes only when the stitch itself ends and the board was in auto before (today: ends manual, MODE auto->manual origin=restore_timer). Not resumed when a board leaves by an explicit face send.
B4 One connected board that is in a stitch/timeline run by another device still asks.
B5 Re-sync (reanchor) sent with ~400 ms future start (today arrives 30-137 ms late).
B6 While text scrolls: dragging a board in the preview is allowed but it springs back; reorder only after Stop; inline note under the preview (no pop-up).
B7 Reorder UI like rearranging icons on the Apple home screen: lift, neighbours slide with springs, drop settles with a spring, interruptible.
B8 Single target that is a stitch member: Text page preview must show the stitched playback (today empty, "Idle", 00:00). After Stop no "Taking over the previous group scroll" / "not in Text mode" notice.

B9 Default gap between adjacent boards in a new stitched group is 10 columns (today 0); existing groups keep their saved gap. The current maximum is 8 (BoardGroup.maxGap, StitchedScreenLayout 0...8): raise it to 22 (one board width) in app, layout validation and tests, and confirm the bitmap/firmware limits hold for 5 boards at the maximum gap. The preview must draw the gap (boards spaced by the gap columns). Gap control: owner calls it a slider; today it is a -/+ stepper (blocked while playing, correct).

## C. Dialogs, menus, Settings
C1 Every confirmation uses native alert sizing through the shared presenter (today a tall, mostly empty sheet on Mac).
C2 Settings on Mac/iPad: sub-pages (e.g. Board groups > a group) keep the two-column layout; today the group page takes the full width.
C3 Settings > Board groups: real "New board group" button; remove "tap the plus".
C4 Add-board sheet must not dismiss on a status refresh (+test).
C5 Whole Target row opens the menu.
C6 Menu-bar "Board" menu: every board and group, Cmd-1..5.
C7 Preview "Synced" only after a real send; default to On Board when the draft is empty.

## D. Tests / firmware
D1 R3 draft tests through the real BoardSyncCoordinator path.
D2 Merge feature/serial-logs (ee63b68) and re-flash both boards once before the final round.

## E. Final round on two real boards (all multi-board functions)
Everything in rounds 1-2 again on the final build, plus: member disconnect/reconnect mid-play, Live and video on a group, mirror mode, group brightness and colour, physical button during a stitch, rapid target switching.

## F. Follow-up pass (added after the fix pass started)
F1 Group labelling: whenever a board belongs to the board group that is the current target / is engaged, EVERY item that shows that board (per-board lines, mode banner lines, control-centre member rows, Target menu, Board menu, Settings board list and picker, group editor, confirmation dialogs, state card, Watch) carries the board group's NAME next to the board name (e.g. "RinaBoard-…48E09 · 客厅拼接 1/2"). The group itself is always shown by its name, never a generic "Board groups".
F2 Board group names are unique: creating or renaming to an existing name (case- and whitespace-insensitive) is refused inline in the editor with a clear message; the default name for a new group is auto-numbered ("面板组 1", "面板组 2"…). Existing duplicates are renamed on load with a numeric suffix. Today a new group is named "Board groups" by default.
F3 Settings sub-pages keep the two-column layout (C2), after the Mac Settings run lands.
F4 Gap maximum: 22 assumed (owner has not answered).
F5 Control centre, group target: the section titled "Board group control" (面板组控制) with two rows "Name" and "Mode" is a status display, not a control: remove the word control from the heading and show it in ONE row (group name on the left, mode e.g. "拼接"/"镜像" on the right; with F1 this is the same row that carries the group name), no separate Name/Mode rows.
F6 Background stars ALWAYS animate on every platform whenever the app is on screen: they are a fixed property of the app, unrelated to board state, connection, mode, page, sheet, dialog or which window is active. Remove the scenePhase == .active condition (RinaStarfield.swift:101), the boot-loader pause and any per-page pause that can leave visible stars still; never restart or jump the star clock on tab/page/target changes. Only two exceptions remain: the system Reduce Motion accessibility setting and the -disableStarAnimation screenshot switch. Test: the running condition is a pure function with exactly those two inputs; a rig test that a tab switch, a sheet and an inactive scene keep the timeline unpaused.
F7 Save dialog (表情 > 保存). Seen on Mac with two boards: TWO sheets in sequence. Sheet 1 "保存到哪些面板": toggle "所有已连接面板", caption "已选择 1 / 2 个面板，稍后连接的面板不会自动加入", heading "选择保存面板", one toggle per board with sub-label "保存新副本", buttons Cancel / "Resume" (wrong word for 继续). It dismisses fully, there is a visible moment with no sheet, then sheet 2 "保存到 1 个面板" presents with the name field and Cancel / Save. Both sheets are large and mostly empty; several strings are untranslated in the English UI (the 61 missing catalogue keys). The dismiss-then-present is the lag.
Fix: ONE sheet, sized to its content, no second presentation: name field first (focused, text selected), then the board choice ONLY when more than one board is connected (hidden for one board), as a compact list of boards with a checkmark each; "all connected boards" is simply all ticked (no separate master toggle and caption); one primary button "保存" (disabled with an inline reason when the name is empty/too long or no board is ticked), Cancel. Per-board result shown inline in the same sheet (saved / replaced / failed + reason) and the sheet closes on success. No work on the main thread while typing (the lag): no status refresh may rebuild the sheet, validation is O(1), board list is stable. Translate every string (en/ja/zh-Hant) and run the catalogue sync for the 61 missing keys. Tests: one presentation only; typing does not re-create the sheet content; one-board case has no board list; multi-board results.

## G. iPhone audit and fix pass (owner: "iphone ui有大量错误")
Run after the three current runs (machine load average was ~775 with three runs building). Method: simulated boards (tools/run_simulator_group_boards.py) so every state is reachable; screenshots of every tab, sheet and dialog on iPhone SE-size, iPhone 17 and Pro Max, at default and large Dynamic Type, in zh-Hans and en; each defect with screenshot, cause (file:line) and fix; then fix test-first and re-screenshot.
Already seen (fix-pass build, iPhone 17, not connected):
G1 The board preview takes ~45% of the screen height and draws under the status bar / Dynamic Island. Cap its height (≈30% of the screen, less in landscape) and keep it inside the safe area.
G2 The floating control-centre card covers page content (手动绘画 row on 表情, the text editor on 文字, the list on 设置) and content shows under the tab bar: pages need a bottom inset equal to card + tab bar, and the card must not cover controls.
G3 "未连接" appears three times on one screen (under the preview, banner row, second row "未连接面板"): one statement only.
G4 First row of 表情 has four cramped buttons (发送 / 同步 / 板上表情 / 保存) with small text: lay out for compact width (two rows or icon-only with labels below) with full-size tap targets.
G5 Tab label 设定 vs page title 设置: one term.
G6 The control-centre card floats over 设置, which has its own board picker: decide placement (collapsed handle only, or hidden in Settings).

## H. Left open by the finished runs (to fix in the consolidation pass after merging)
From the interface run (feature/global-multiboard @ 041e152; full detail: tasks/wvp36l3jz.output):
H1 MUST Mac Settings: reserved reason/retry rows render as EMPTY grouped rows on every platform incl. iPhone/iPad. Also: failure reason cut to 2 lines; tapping a board in 连接 on iPhone changes page with no animation; detail-column margin may leak into sheets; hidden buttons still focusable/pressable; 蓝牙信号强度 shown for Wi-Fi/hotspot boards; tests don't cover reserved rows or the Mac path. Not visually checked in a real Mac window yet.
H2 MUST Five boards largely unmet: two stitched sets cannot play at once (BoardGroupCoordinator has one activeGroupID/isPlaying); no five-unit combination tests; no layout work/tests at 5 on iPhone/iPad/Mac; Watch snapshot; per-unit brightness with Match All at 5. Done: at most five live boards, a sixth refused with a message at every dial path. Bugs: slot reservations double-count a live dial (fifth refused with four connected); switching a board to its hotspot joins the SoftAP before the gate refuses; untranslated '璃奈板' in the refusal; stale '已达连接上限' status; long refusal text clipped on iPhone.
H3 Status once per window: preview footer still says 未连接 next to the mode line / control-centre row on five pages; Settings per-board pages say 未连接 2-3 times and repeat the board name; narrow Mac window shows the mode only at the bottom of the list; split 表情 page shows two mismatch notices.
From the follow-up run (feature/followup-save-stars-names @ f8965e4): save results view shows a fake board checklist when the journal is unreadable; star rig test cannot fail (global frame counter); inline reason line resizes the iPhone sheet while typing; save sheet not content-sized on iPadOS 17 / macOS 14 (recommend: accept).
Timing tests (AcceptancePerformanceTests) fail under heavy machine load: run lanes one at a time.
