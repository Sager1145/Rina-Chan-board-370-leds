# Consolidation pass (2026-11-14) — after merging the three branches
Inputs (read them): 
- Spec incl. sections F, G, H: /private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/fix-pass-spec.md  (newer than the copy in docs/designs; copy it over docs/designs/2026-11-14-fix-pass-spec.md and commit)
- Owner words + hardware findings: /private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/owner-decisions-2026-11-13.md (copy over docs/designs/2026-11-14-owner-decisions-and-hardware-findings.md, KEEP the implementers' notes that exist only in the worktree copy by merging, and commit)
- Full results of the three finished runs, with every review finding, file:line and suggested fix (JSON): /private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/tasks/wvp36l3jz.output (interface run: status-row, mac-settings, five-boards), /private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/tasks/w7ew4sbg0.output (fix pass: mode-banner, stitch, dialogs-menus), /private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/tasks/wcu9ajgh6.output (follow-up: save sheet, stars, group names). Read "review.findings", "review.itemsNotMet", "impl.notDone", "impl.ownerDecisions".

## Decisions taken (defaults; the owner said to use recommendations)
D-a 文字 page: side-by-side preview ONLY for a stitched set. A mirror/synced group shows ONE board on 文字 too (owner: only text scrolling has the stitched-board preview).
D-b iPad/Mac: status and per-board lines once per window. The control-centre column owns them; the page column keeps only the mismatch notice + its action button (no per-board list there). Narrow Mac window (single list): the mode banner is at the TOP of the page, not only at the bottom.
D-c 即时预览 turned on with an empty draft: no confirmation is asked first; the switch stays off with the inline empty-draft reason. With 即时预览 on, clearing/erasing to empty never pushes a blank face (hold the last non-empty frame, show the reason).
D-d Save sheet on iPadOS 17 / macOS 14 keeps the system form-sheet size (accepted). Same for C1 fitted sizing below iOS 18.
D-e B5 dropped: firmware applies group_start on arrival, so a future-dated re-sync would freeze boards; current re-sync stays.
D-f iPhone Settings tab: the floating control-centre card is hidden in 设置 (Settings has its own board picker).
D-g One term: 设置 (tab label and title).
D-h A1 blue banner: says which device/app runs the timeline when known (else "另一台设备"), with a 接管… button that goes through the shared presenter.
D-i "Synced/已同步" only after a real send of the current draft; a draft loaded from a board read is labelled "来自面板" (not sent). The status must go stale ("面板已改变") when the board reports a change.
D-j One-tap 重新加入/加入拼接 on a board that is in ANOTHER device's stitch/timeline asks first (B4).
D-k Leave/stop dialog wording uses the real count ("这 2 块面板离开") and the action name matches what happens (restart whole stitch vs leave).

## Sections
S1 Merge debt and must-fixes: make the merged tree green on sim AND Mac lanes (known: PreviewConsistencyTests.testEveryPageButTextDrawsOneBoardForASingleSyncedOrStitchedScope fails on Mac Catalyst only); H1 (empty reserved rows on every platform, and its should-fixes); every should-fix and "not met" from the three result files that is not in S2/S3 (mode-banner A1/A3/A4/A6/A10/C7 items, English wording, picker covering the grid, stitch B1/B4 findings, C4 tests, save-sheet fake checklist, star rig test per-tag counter, iPhone sheet resize while typing); H3 status-once.
S2 New owner items: F1 group name on every item of a grouped board; F3 Settings sub-pages keep two columns on Mac/iPad (group detail page etc.); F5 control-centre group status in ONE row without the word control; A3 per-board actions (加入拼接 / 重新加入 / 上传中 %) on the per-board lines; A8 page x state matrix test.
S3 iPhone audit and fix (section G of the spec): simulated boards via tools/run_simulator_group_boards.py; screenshots (xcrun simctl io <udid> screenshot) of every tab, sheet and dialog on a small iPhone, iPhone 17 and a Pro Max, default and large Dynamic Type, zh-Hans and en; READ the screenshots; list each defect with cause; fix test-first; re-screenshot. Known: G1-G6.
S4 Five boards (H2): two stitched sets playing at once (unit-scoped playback instead of one activeGroupID/isPlaying), the two limit bugs, five-unit combination tests with five fake boards, layouts at 5 on iPhone/iPad/Mac, Watch snapshot, per-unit brightness with Match All at 5.
