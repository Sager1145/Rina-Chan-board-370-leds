# Consolidation S1: decisions recorded, owner questions open (2026-11-14)

Applied as written in the consolidation plan: D-a (a mirror group shows one board on the text page), D-b
(status once per window; the narrow Mac window keeps the mode at the top), D-c (an empty draft asks nothing and
never pushes a blank face), D-h (the blue banner offers 接管…, through the shared confirmation), D-i (来自面板,
面板已改变), D-j (joining a board that runs another device's timeline asks first), D-k (restart wording, real counts).

## Recorded without code

- D-d: the save sheet and fitted dialog sizing keep the system form-sheet size below iOS 18 / macOS 14. Accepted.
- D-e: B5 dropped. Firmware applies group_start on arrival, so a future-dated re-sync would freeze boards. Two tests
  pin the current behaviour.
- FU-5: the controller-level mixed-results save test needs a seam in MultiBoardFaceSaveCoordinator. Left to the
  coordinator's own tests; no seam added.
- D-h, "who": the status JSON carries no client or device name (RendererStatus and PreviewSync have only
  scrollTimelineId), so the banner says "另一台设备". It names the device once the firmware reports one.

## OWNER-CONFIRM

- B8, second clause: after Stop on the text page, idle and auto boards get the orange banner, because PageRelation
  counts idle and auto as the face group. Recommendation: close it as superseded by A1 (every mode gets a clear
  prompt, and after Stop the boards really do show a restored face or an auto cycle; the old complaint was the
  wrong "board(s) not in Text" wording, which A1 replaced). PageRelation.swift is deliberately unchanged, since
  changing it would change confirmation semantics in OutputArbitration.
- Footer owner wording: the preview footers no longer say 未连接 (the banner and the control centre do). The
  footers still show BoardOwnerStatus ("演出 · 播放中", with a counter) when this app's own output source runs,
  because that is the app's output state, not the board's mode. Say if that line should go too.
- Hardware: the preview-out-of-sync report on real boards needs the real-board round. Code-level causes fixed here:
  a version marked seen before its read succeeded, a nil version read once, a draft taken from a board read counted
  as sent, 已同步 with no staleness. Not proven on hardware.
