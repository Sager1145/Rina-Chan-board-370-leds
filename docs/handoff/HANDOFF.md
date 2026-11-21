# RinaBoard — where work stopped (2026-11-21, ~01:30 EST)

All background work was stopped on the owner's instruction: checks, builds, serial loggers, board emulators.
Nothing is pushed. `main` == `origin/main` == 98f799e5 and has NOT been moved.

Companion files in this folder:
- `REQUIREMENTS.md` — every owner request, verbatim, with status notes (sections J…AB are the recent ones).
- `design-static-edges.md` — reviewed design + owner amendment for the static-text "no cut-off" switches.
- `design-preview-single-multi.md` — reviewed design + owner amendments 1–6 for the shared single/multi-board preview.

## 1. State of the code

- Integration branch: `feature/batch-j`, worktree `/Users/sager/Documents/GitHub/rina-batch-j`, HEAD `4edbb302`
  (plus the commit that adds this folder). It contains everything: all earlier forks, the boot-loader commit from
  `work/2026-11-12-fixes-and-hw-tests`, `perf/tab-slim`, and the docs. `main` can fast-forward to it (297+ ahead, 0 behind).
- Commits since the last fully green run (`c7f13b63`: concurrency 29, core 655, app 1486, Mac 1515, 0 failed):
  58b2935c Bluetooth recovery review fixes · 46ea6ec2 status text centred in group rows · 25bfbb1b docs ·
  273f614e faces empty state / colour menu (iPhone) · da81b3d1 merge boot loader + docs · 73b5bc43 merge perf/tab-slim ·
  5aaf3139 segmented Scrolling/Static switch + gap switch in its own card · 4edbb302 error strip instead of pop-up,
  expression-read logging, Mac test-rig fixes.
- Checks at 5aaf3139: concurrency 29, core pass, iPhone app 1491/0 failed, Mac build OK, Mac tests 1520 with 2 real
  failures (test artefacts, fixed in 4edbb302) + 1 load-sensitive drag timing test.
- Checks at 4edbb302: ONLY targeted Mac classes (127 tests, 0 failed) and concurrency 29. The full four-lane run and
  the Mac build were started and then STOPPED. They must be rerun before pushing.
- Installed Mac app (`~/Applications/RinaBoard-Mac/RinaBoard.app`) = build of 46ea6ec2. It does NOT have: the
  iPhone fixes, the segmented selector, the gap card, the error strip, boot-loader and tab-slim merges.
- Firmware on both boards: merged build 379c977 (rinalink-2.0.0), unchanged. Boards: 80B54EF74801 "Rina-4801",
  80B54EF48E09 "Rina-8E09".
- Uncommitted WIP that was deliberately NOT merged: worktree `.claude/worktrees/multiclient`
  (branch fix/multiclient-audit, 21 modified files, ~1180 lines, old base). Owner to decide.

## 2. Next steps, in order

1. Rerun at HEAD, one at a time: `tools/verify_ios.sh concurrency core mac app` and `tools/build_mac.sh Release`.
   Rerun only failing classes on a quiet machine before calling a failure real (GroupPreviewDragTests is load-sensitive).
2. Install the Mac build (old one to Trash, never delete), relaunch; if macOS shows its Bluetooth prompt the owner
   must click Allow. Check on screen, screenshot each step: segmented Scrolling/Static switch; "Ignore the gap" as its
   own card; error strip (hard to trigger: needs a failed read/send); group rows; Settings › Setting Up page.
3. Owner's instruction "commit push main merge everything": fast-forward `main` to `feature/batch-j` and
   `git push origin main`. Known obstacle: `.git` holds iCloud conflict copies of refs (`refs/heads/… 2`), which made
   `git fetch` fail with "bad object refs/heads/feature/global-multiboard 2". Do not delete them without the owner's
   say (standing rule: never delete "* 2" files); if push fails for that reason, report it.
4. `git worktree prune` for six stale records under /private/tmp (their folders no longer exist).
5. Implement the static-text switches per `design-static-edges.md` INCLUDING its amendment (needs firmware:
   optional clip on scroll_seek, wider viewportX bound, capability `scroll_clip`, required; no old-firmware support).
   Flash both boards (app partition only, 0x10000; never uploadfs / erase). Test on real boards.
6. Implement the shared preview per `design-preview-single-multi.md` INCLUDING amendments 1–6, unit by unit (U1…).
7. Still open from before: "Failed to read board expressions" root cause (logging is in 4edbb302: subsystem
   com.rinachan.board, category Faces — read it on the next occurrence; known related bug: a bad download is cached
   before it is parsed, BoardConnection.swift ~1331); Bluetooth UUID-recovery path untested on real boards;
   drag-reorder + Show numbers not re-tested on the latest build; iPad never walked; real-Wi-Fi tests paused by owner;
   notice strip covers the top of the board art (owner informed, by design unless they choose a reserved strip).

## 3. Environment traps

- macOS keeps revoking the Claude app's access to ~/Documents: Bash and subagents get "Operation not permitted",
  and Xcode's actool fails even from the Terminal panel. Workaround used: a plain copy of the worktree outside
  Documents (`…/scratchpad/batchj-copy`, in /private/tmp — NOT durable), build and test there, copy changed files
  back and commit through the Terminal panel. Better: owner re-grants Documents access (System Settings ›
  Privacy & Security › Files and Folders), or work in a worktree outside ~/Documents and /tmp.
- One heavy build at a time; another project's builds also run on this Mac (load reached 150).
- Mac tests launch the app as test host with the same bundle id; its Bluetooth is not allowed — harmless.
- Standing rules: no Wi-Fi passwords or system settings by the assistant; nothing pushed unless asked; never delete
  "* 2.*" conflict files; no Codex for second opinions; subagents never drive the installed app; screenshot every
  test step and inspect it; full-screen control is requested each time and released.
