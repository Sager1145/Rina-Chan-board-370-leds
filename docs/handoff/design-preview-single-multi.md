# Final design: one shared preview with a single-board view and a multi-board view on every tab (Faces, Text, Speak, Live, Video)

I only read the repo copy. I edited nothing and built nothing. Paths below are relative to `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/ios/` unless marked as firmware.

## 0. What the code shows

### Proven (I read the code myself)

**Pinch and zoom**
- **Fresh pinch vs. re-anchor.** A fresh pinch starts from the scale on screen. A change of fingers mid-pinch only re-anchors and keeps `isTransforming` set. So "lifted" means every finger is up. `BoardPreviewZoom.swift:331-341`
- **Rubber band.** Below 1× the scale is rubber-banded and springs back to 1× on release. `:368-386`, `:399-415`
- **A cancel looks like a release.**
  - `touchesCancelled` calls `lift()`, which sets `.ended`, not `.cancelled`. `:752-753`, `:769`
  - `handleFingers` and `handleIndirectPinch` treat ended and cancelled the same. `:568-582`, `:602-615`
  - `detach()` calls `onEnd` asynchronously. `:548-566`
  - The `isTouchingBoard` backstop calls `endTransform()`. `:222-228`
  - So nothing today can tell a real release from a cancel.
- **The second finger always starts a transform.** The two-finger recognizer engages when the second finger lands, even in the middle of a paint stroke. `:726-731`
- **Mouse wheel.** Wheel zoom needs ⌘ or ⌥, is clamped to 1…4 straight away, and one wheel step is `exp(-delta·0.01)`. `:275-289`, `Packages/RinaCore/Sources/RinaCore/BoardZoomMath.swift:15-19`, `:43-62`
- **Zoom state is private.** `scale` is private `@State` inside the modifier. `BoardPreviewZoom.swift:113`
- **Zoom by page.** Only Faces passes `.pinchable`. `ControlView.swift:175`. Speak, Live and Video use the default `.fixed`, which has no zoom. `BoardPreviewRow.swift:25`

**Drawing on Faces**
- Faces draws through `sessions.active.connection`, the control target's link, whatever board is shown. `ControlView.swift:10`, `:157-175`
- Faces stops page scrolling with a `Binding` and `.scrollDisabled`. `ControlView.swift:27`, `:71`

**Which board the preview shows**
- 板上 shows `connectedBoards(scope).first` (`BoardStateCard.swift:968`). Its status line does the same (`ControlView.swift:307`).
- For a board that is not in a face mode, 板上 shows a placeholder, not a frame. `BoardStateCard.swift:971-976`

**Control target and scope**
- `resolvedTarget` is `.single` for whichever board is active. `BoardSelectionStore.swift:83-86`
- The scope's boards come from the active board. `PageScope.swift:154-169`
- So switching boards under a single target does not change `resolvedTarget`, but it does change `scope.boards` ids. `BoardPagePreview` already resets on those ids. `BoardStateCard.swift:806-810`
- `PageScope.boards` is deduplicated so that preview samples do not redraw. `PageScope.swift:7-9`, `:166`
- A not-yet-identified board gets the stand-in id `"current"`. `PageScope.swift:208-216`

**Frames the app already has**
- Every frame the app sends ends in `currentFrame = packed`. `BoardConnection.swift:1204`
- Setting `currentFrame` also records the status version known at that moment. `:123-129`
- `clearBoardSnapshot` blanks the frame. `:765-773`
- The firmware bumps the state version on every published frame. Firmware `esp32s3_firmware/src/led_renderer.cpp:158`
- `BoardOutputSource` is one of `manual, automatic, text, lipSync, performance, video, debug, group`. `BoardPlaybackCoordinator.swift:3-9`
- `TextViewModel` is app-wide (`RinaBoardApp.swift:44,127`) and has a public `controlsScroll(on:)` (`TextViewModel.swift:759`) and `previewFrame` (`:407`).

**Today's Text group preview**
- Text bypasses `BoardPagePreview` for groups. `ScrollTextView.swift:162-196`
- A mirror group shows one board drawn from the group coordinator. `GroupScrollPreview.swift:138-139`, `:281-298`
- The tests depend on that: `RinaBoardTests/TextGroupPreviewTests.swift:71,81`, `RinaBoardTests/PreviewConsistencyTests.swift:112-121`
- The whole-preview notice is gated on `showsGroupPreviewNotice` (J9). `ScrollTextView.swift:183-187`, `BoardStateCard.swift:4-28`
- `TimelineView` wraps the whole row. `GroupScrollPreview.swift:240-249`
- A drag is cancelled only when `group.members` changes. `:206-208`
- The row switches to a horizontal scroll below 70 pt per board. `:310-330`
- The reorder handle is attached to group members only. `:359-368`
- Accessibility id is `group.preview.member.<id>` and the label carries `BoardGroupStatusFormatting`. `:432-433`
- UI tests count that id prefix and match those labels. `GroupDragHardwareUITests.swift:103`, `GroupPreviewSimulatorUITests.swift:88-93`, `SaveDestinationsUITests.swift:33-37`

**Reordering**
- A touch needs a 0.25 s hold. A pointer needs a 4 pt move. A second finger fails the gesture. A quick lift fails it. `BoardReorderGestureRecognizer.swift:12-37`, `:75-110`

**Other layout facts**
- The status line is a separate `status:` slot that each page builds. It is not inside `BoardPagePreview`. `BoardSplitPage.swift`, `ControlView.swift:60-63`
- On iPad two-column and Duo layouts the preview is pinned outside any `List`. On iPhone and narrow Mac windows it is a row in a `List`. `BoardSplitPage.swift:118-215`
- The notice is a strip at the top of the preview, not a full cover. `BoardStateCard.swift:580-611`
- The status fallback is `BoardModeBadge.text(for:) ?? "未连接"`. `BoardStateCard.swift:1175`

**Existing rules, menus and code the plan touches**
- The A9 tests: `ModeBannerTests.swift:153-161`, `BoardStatusPlacementSourceTests.swift:67-73`
- A `#Preview` uses `.editable(`. `LEDBoardPreview.swift:719`
- Mac menus are `Commands` structs that take a model. `BoardMenuCommands.swift`. `AppRouter.selectedTab` says which tab is visible. `AppRouter.swift:5`
- `UIApplicationSupportsIndirectInputEvents` is not set anywhere in the repo.

### Inferred, to check on a device
- That the app's own `setFrame` makes the board read the frame back once a second. The version bump is proven; the order between the reply and `EV_STATUS` is not.
- That Catalyst's default Format › Font menu takes ⌘- and ⌘+.
- That iPadOS trackpad pinch and click reach `indirectPinch` and `.indirectPointer` without the indirect-input key. This affects Faces today too.
- That iPadOS 26 shows the app's `Commands` in its menu bar.

## 1. The shared container

**`BoardPagePreview` becomes the only preview container**, used by Faces, Text, Speak, Live and Video.
- Text's group branch moves inside it.
- `GroupScrollPreview` is renamed to `MultiBoardPreview` with `git mv`. Only the container builds it.
- The mirror and stitched one-board picture becomes `GroupOneBoardPicture(group:member:)`. It keeps the `previewGroupOneBoard` probe and is Text's single-view picture whenever `previewGroup != nil`.

**Views:** `multi` and `single`. In single view, "zoomed" is still the private `@State scale` of the zoom modifier, so every entry into single view starts at 1×.

**Fixed size**
- The picture box is always `Color.clear.boardPreviewRow(showBoardImage:maxHeight:)` (`BoardPreviewRow.swift:430`). Single view puts its picture in that box. Multi view puts the tile row in the box's `.overlay`. The height is therefore the same for any board count, caption or notice.
- `BoardRowLayout` takes `min(maxHeight, proposal.height − 2·liftMargin)`.
- The 板上/草稿 row stays. When it has no picker, it becomes a `PreviewSourceRowSlot` holding exactly one line, in this priority:
  1. the locked note,
  2. "松手查看全部面板" (while a step-out is armed),
  3. "仅预览 · 不是控制对象" (when the previewed board is outside the target),
  4. `GroupPreviewDarkNote`,
  5. "双击面板查看".

**Shared status line.** A new `BoardPagePreviewStatus(page:) { pageStatus }` wraps each page's status line. In multi view it replaces the line with a neutral "全部面板 · 已连接 n/m". All five pages wrap their `status:` with it. (Review 3, point 5)

### Gesture: stepping out to the multi view

This is a pure struct in RinaCore:

```
struct BoardStepOutGesture {
  begin(scale, available, deliberate)      // fresh gesture only (!isTransforming)
    eligible = available && scale <= 1 + restTolerance(0.01) && deliberate
  update(requested, shown)                 // every sample, finger segments included
    if shown > 1 + revoke(0.15) { eligible = false }
    armed = eligible && requested <= 0.80
  end(committed: Bool, available: Bool) -> Bool   // then resets
    return armed && committed && available
}
```

- **What counts as deliberate.** `TwoFingerTransformRecognizer` exposes `firstTouchTimestamp` and `firstTouchMoved`, meaning the first finger moved more than 10 pt before the second landed. The gesture is deliberate when the second finger lands within 0.15 s of the first, or when the first finger had not moved. A trackpad pinch is always deliberate. This stops a resting palm during a stroke from stepping out. (Review 1, point 3)
- **What counts as committed.**
  - `touchesCancelled` sets `.cancelled` when the gesture was began or changed.
  - `onEnd(committed:)` passes `true` only from a real `.ended` of the finger recognizer or the trackpad pinch.
  - `detach()` and the `isTouchingBoard` backstop pass `false`.
  - `onDisappear` never steps out.
  - (Review 1, point 1)
- **When the view switches.** The switch to multi view happens on the next run-loop turn after `end` returns true, never during a pinch. By then the recognizer has ended, so the `detach` that follows sees no live gesture.
- **Behaviour.**
  - A continuous pinch-out while zoomed starts above 1×, so it is not eligible and springs back to 1×. This is today's behaviour exactly.
  - Lift all fingers, then pinch out at 1×, and release below 0.8: the view goes to multi.
  - Spreading back above 0.8 before release cancels.
  - Pinching in past 1.15 in the same gesture revokes it.
- **Armed cue.** A selection haptic (it respects `hapticsEnabled`) and the source-row line "松手查看全部面板".
- **New constants in `BoardZoomMath`:** `stepOutRequestedScale = 0.8`, `stepOutRevokeScale = 1.15`, `restTolerance = 0.01`.
- **Availability.** An env value `\.boardPreviewStepOut`. It is nil when fewer than 2 boards are known, in Debug, and outside the container.

### Gesture handling on each page
- **Faces 草稿 editor, when the previewed board is in scope.** It keeps `.editable` and `.pinchable` (magnify, pan, draw). `BoardPreviewZoom` calls the hook. The container is told `draftHandlesStepOut: true`, so it adds no second tracker.
- **Every other single picture.** This covers Faces 板上, an out-of-scope Faces board, and Text, Speak, Live and Video. These get a new, smaller `LEDBoardZoom.stepOut`:
  - It reuses `TwoFingerTransformTracker`, with no scroll recognizer and no one-finger gesture.
  - It only shrinks the picture under the rubber band and feeds `BoardStepOutGesture`.
  - It never magnifies or pans, and has no reset button.
  - So one finger still scrolls the page and single view looks exactly as today.
  - (Review 3, point 6)
- **Page scroll during the pinch, on `stepOut` pages.**
  - In `onEngage`, which runs while the second finger's touch is still being delivered, `TrackerView` finds the enclosing `UIScrollView`.
  - If that scroll view's pan is already began or changed, the step-out is marked not eligible and the scroll is left alone.
  - Otherwise it sets `panGestureRecognizer.isEnabled = false`, and turns it back on in `finish` and `detach`.
  - This replaces the draft's preference, which would arrive late and possibly not at all. (Review 1, point 4)

### Leaving the multi view
- **Double-tap a tile to open it.** A `UITapGestureRecognizer` goes on `BoardReorderHandleView`, which is now attached to every tile.
  - `numberOfTapsRequired = 2`, `numberOfTouchesRequired = 1`.
  - `cancelsTouchesInView = false`, `delaysTouchesBegan = false`, `delaysTouchesEnded = false`.
  - Default exclusivity, with no simultaneous delegate: a reorder that reaches `.began` fails the tap, so a lift-and-drop never opens a board.
  - `reorderRecognizer.isEnabled` is true only on reorder-group tiles while not starting.
  - Open is ignored while `drag != nil`.
  - Known gap: a slow double-tap (each press 0.25 s or longer) lifts the board and does not open it. The accessibility default action covers that case. (Review 1, point 7)
- **Single taps do nothing.** Tiles are inert `LEDBoardPreview`, so nothing in multi view toggles LEDs.
- **Pinch-in on a tile** is not in v1 (owner decision 12).

### Mac
- **Trackpad pinch** uses the same path through `indirectPinch`.
- **Mouse wheel never steps out.** Wheel zoom stays clamped as today.
- **Double-click a tile** to open it.
- **New "显示" menu**, a `PreviewMenuCommands` struct next to `BoardMenuCommands`. It is built from `AppRouter.selectedTab` and `BoardPreviewLayoutStore`, not from `FocusedValue`. (Review 1, point 5; Review 3, point 7)
  - Items: "全部面板" (resets any zoom and goes to multi) and "单板" (opens the previewed or first board). Both are idempotent, so key repeat is harmless.
  - Both are ignored while a gesture or a drag is in progress.
  - Default shortcuts are ⌥⌘- and ⌥⌘=, kept only if a dump of the main menu on Catalyst shows them free. Otherwise there is no shortcut in v1. ⌘- and ⌘= are avoided. (Review 1, point 6)
- **Catalyst-only right-click menu** on the single picture: "查看全部面板".

### VoiceOver and keyboard
- **Single picture:** named action "查看全部面板".
- **Each tile is one element.**
  - Label: "板 N，名称，模式".
  - Group tiles keep `BoardGroupStatusFormatting` and add the mode.
  - Default action: open the board.
  - 向左/向右移动 and the adjustable action are kept on reorderable tiles only.
- **On every switch:** post an announcement ("全部面板，N 块" or "名称，单板") and move `AccessibilityFocusState`.

### Animation
- `.smooth(duration: 0.35)`.
- **Open.** The single picture animates from the double-tapped tile's measured frame to identity. Tile frames come from a tile-frame preference measured in a coordinate space named on the container's box, so frames inside the sideways `ScrollView` are correct on screen. This replaces the draft's computed `tileRects`. (Review 2, point 9)
- **Step out.** The rubber-banded picture (about 0.92) fades while the row fades in from a scale of 1.04.
- **Reduce Motion:** a 0.2 s crossfade only.

## 2. The previewed board (preview-only choice)

**`BoardPreviewLayoutStore`** (`@Observable`, app-level, in memory, keyed by `ContentPage`).
- Each entry holds `{ layout: single|multi|nil, previewedTile: PreviewTileID?, scopeKey }`.
- The stored key is `scope.boards.map(\.id)` plus `resolvedTarget`. A read with a different key returns the default. Because the check happens on read, offscreen tabs reset correctly too. (Review 2, point 2)
- While a gesture or drag is in progress, the container keeps the last layout it used and applies a new key on release. A swap is never counted as a step-out. (Review 1, point 9)
- The store never writes `BoardSelectionStore` and never calls `sessions.select`.

**Default layout:** `PagePreviewKind.resolve`. Text with a stitched target, or with a viewed board that plays a stitch, opens in multi. Everything else opens in single.

**`PreviewTileID`:** a session id or record id. It maps to `physicalBoardID` only for lookups, and is deduplicated per session, so the `"current"` stand-in and the saved record never make two tiles. (Review 2, point 6)

**What single view shows**
- **`previewedTile == nil`, or a board in `scope.boards`:** the page's picture exactly as today.
  - Faces: the 草稿 editor or 板上. 板上, its status line (`ControlView.swift:307`) and 同步 use the previewed board, not `.first`.
  - Text: `GroupOneBoardPicture` for a group, otherwise `TextPreviewBoard`.
  - Speak, Live, Video: their own picture.
- **A board outside the scope:** that board's tile picture at full size, read-only (`.stepOut`), with "仅预览 · 不是控制对象" in the source row.
  - On Faces the editor is not offered, so nothing drawn can go to a board other than the one on screen. (Review 2, point 1; Review 1, point 10)
  - It is not paused by the target's notice. The notice itself still shows, because warnings follow the target.
  - 同步 also reads this board. (Review 2, point 8)
- **The previewed board goes offline:** keep it and show the "未连接" placeholder. Never switch silently to another board.

**Warnings, notices and switch prompts:** unchanged. They come from `scope.banner(for: page)` and are drawn as the same top strip in both views. On Text, the notice policy is passed into the container (`noticeShows: scope.showsGroupPreviewNotice` while the J9 rule stands), so U2 changes nothing visible. (Review 3, point 3)

## 3. Multi-view content

### Which boards, in which order
This is a pure `PreviewBoardSet.order` in RinaCore.
1. **The reorder group first:** the targeted group, otherwise the viewed board's engaged group. It is drawn in live-snapshot or member order, and only these tiles can be reordered.
2. **Then every other saved board** in saved order (offline boards drawn dark), and then connected boards that are not saved.

- There is a two-column gap between the two segments and a one-column gap inside a segment.
- The second segment takes slots `groupCount + i`.
- `BoardReorderDrag` receives only the group's ids and frames. (Review 3, point 9)
- A drag is cancelled when the tile id list changes. (Review 2, point 7)

### Names and modes
A new deduplicated `PreviewBoardDirectory` (`@Observable`) is built the way `PageScope.refresh` is (observation tracking, assigned only on a real change). It covers every session plus the saved records, so tiles never read `runtimes` or `preview` directly. (Review 2, point 3)

### Tile frame
A pure `PreviewTileSource.resolve` in RinaCore picks the source for each board.

| Board | Source | Extra BLE |
|---|---|---|
| offline / unknown | empty board, caption "未连接" / "读取中" | none |
| member of the group this app plays, `cellIsLive` | coordinator window, with a `TimelineView` inside that tile only | none |
| `textScroll` where `textModel.controlsScroll(on:)` is true | `textModel.previewFrame`, on every page (Review 2, point 5; Review 3, point 8) | none |
| `output.source` ∈ {automatic, lipSync, performance, video, debug} | `connection.currentFrame` | none |
| face modes (`idle`, firmware `auto`, `manualFace`, including this app's `.manual`) | `currentFrame` plus a version-gated `getFrame`, at most once a second per board, with on-entry reads staggered | only when a face changes |
| anything else (another device's run, a firmware text scroll from before) | empty full-brightness board and caption | none |

- `OnBoardFrameSync.run` is generalised to a set of board ids and a connection lookup that does not depend on scope, skipping the streaming sources above. (Review 2, point 4)
- Drawing on Faces never happens while multi view is on screen, so drawing adds no reads.
- Each tile is its own `Equatable` view that reads only its own connection. (Review 2, point 10)
- Bloom is on only for 2 or fewer boards.
- The launch hold blanks every tile.

### Caption under each tile
Two lines with a fixed height:
- Line 1: the number capsule and the name.
- Line 2: the mode, from `BoardModeBadge.text(for:) ?? "未连接"`. For a group member with `uploading`, `error`, `unsupported` or `playingInOtherSet`, `BoardGroupStatusFormatting` is shown instead.

### Identifiers and pause
- Accessibility ids: `group.preview.member.<id>` for reorder-group tiles only, and `board.preview.tile.<id>` for the others. (Review 3, point 2)
- Pause in multi view: none, which is the J9 reversal (owner decision 1). `GroupTileHolds`, `GroupTilePausedNotice`, `pausesGroupMember`, `showsGroupTileNotice`, `PreviewPause.isMemberPaused` and `GroupPreviewNotice` are deleted only after the owner agrees.
- Single view keeps today's `PreviewPause`.

## 4. Rules that must keep holding
- **Size:** one reference box. Notices and notes are overlays. The source row is always the picker or a slot of the same height. Captions have a fixed height.
- **Reorder:** the recognizer is unchanged, the B6 lock is kept, and commits go to `groupCoordinator.moveMember` inside the container. `onMoveError` keeps Text's message. Other pages show the error in the source-row slot for 3 s.
- **Drawing:** among the `Features/**/*View.swift` page files, only `ControlView.swift` contains `.editable(` or `.pinchable(`. `LEDBoardPreview.swift` is excluded (`:719`). (Review 3, point 10)

## 5. Implementation plan

Each unit can ship on its own. Run `swift test` on RinaCore and the hosted tests after each unit. Take a screenshot at every UI-walker step and inspect it.

| Unit | Work | Done when |
|---|---|---|
| **U1 (RinaCore)** | `BoardStepOutGesture` (committed and deliberate inputs), `PreviewLayoutState` reducer (default, step-out, open, menu, key change, defer while interacting), `PreviewBoardSet`, `PreviewTileSource`, the `BoardZoomMath` constants | Unit tests pass: continuous 2×→0.5× does not step out; lift then 1×→0.7× steps out; 0.7→0.9 cancels; 1.3 then 0.5 is revoked; segment change keeps state; `committed:false` never steps out; non-deliberate landing never arms; default per page; lazy reset; set order and dedupe; every `BoardMode` and source case |
| **U2 (container, no behaviour change)** | `git mv` to `MultiBoardPreview` taking a tile list plus an optional reorder group; `GroupOneBoardPicture`; the store; `BoardPagePreview` with the reference box and the notice-policy parameter; `BoardPagePreviewStatus`; Text routed through it; `BoardRowLayout` proposal cap | Existing drag, consistency, `TextGroupPreviewTests` and walkers pass with only constructor updates; equal-frame test (`previewPicture` and `previewSourceRow` the same in single and multi for 1, 2, 3 and 6 boards, photo on and off, phone cap, accessibility sizes); A9 scan updated to "only `BoardStateCard.swift` builds `MultiBoardPreview(`" |
| **U3 (tile content)** | `PreviewBoardDirectory`, tile view with sources, generalised `OnBoardFrameSync`, captions, ids, offline tiles, segments and slots, cancel on tile-list change | Tile tests (modes, offline, ids, labels keep the group status); layout test "drag inside the group with 2 other tiles"; simulator fixtures show two boards' real faces; perf probe: N=3 with video streaming stays within today's frame budget, otherwise throttle tiles to 30 Hz |
| **U4a (step-out, Faces and every page)** | `onEnd(committed:)` and `touchesCancelled → .cancelled`; deliberate-landing exposure; hook in `.pinchable`; `LEDBoardZoom.stepOut` with synchronous scroll-pan disable; armed cue; transition; `BoardStepOutGesture` wired | Faces walker: 1× pinch to 0.5 gives multi; zoom to 2×, draw, continuous pinch to 0.3 stays single at 1×; lift, pinch again gives multi; Text, Speak, Live and Video still scroll with one finger on the board; Control Center cancel during an armed pinch stays single |
| **U4b (opening a board)** | Handle on every tile, double-tap, `previewedTile` in `OnBoardPreview` / `PagePreviewChoice` / `ControlView:307` / 同步, the out-of-scope read-only single view, the open animation (Review 3, point 4) | Hosted: two quick taps open and do not lift; a 0.3 s hold lifts and does not open; hold then still release does not open; pointer double-click with 2 pt jitter opens; walker: a single tap in multi leaves the lit count unchanged; double-tapping an out-of-scope board on Faces shows read-only 板上 and drawing is impossible |
| **U5 (Mac and accessibility)** | `PreviewMenuCommands`, Catalyst context menu, VoiceOver actions, focus, announcements, Reduce Motion, the menu-dump shortcut check | Mac walker works with a mouse only and with a trackpad; Accessibility Inspector audit is clean; shortcuts work with the Text `TextEditor` focused |
| **U6 (J9 removal, after the owner agrees)** | Delete the pause and per-tile notice code and its tests | `PreviewPauseTests` and `ModeBannerTests` updated |
| **U7** | Localization (en, ja, zh-Hant); update the design doc (A9 and J9 superseded) | Done |

**Hardware:** run `GroupDragHardwareUITests` reorder in multi view on Faces and on Text. On an iPad with a Magic Keyboard, check the trackpad pinch and double-click (`UIApplicationSupportsIndirectInputEvents` is absent).

### Risks
- A9 and J9 are documented, tested rules, and this plan reverses them.
- Tracker recognizers are added to the window on four more pages.
- Disabling the scroll view's pan is UIKit coupling. If no `UIScrollView` is found, it falls back to doing nothing.
- With N face boards the app reads up to N frames a second, and only while they change.
- Redrawing N tiles while video streams costs more (measured in U3).
- The order between the board's reply and `EV_STATUS` is inferred.
- Shortcut conflicts and iPad indirect input are unverified.

## 6. Owner decisions, with my recommended default

1. **J9 reversal:** multi view never pauses tiles and has no per-tile notice. Default: **yes**, done in U6. Single view keeps today's pause.
2. **A9 superseded:** every page has a multi view. Default: **yes**. Text with a stitched target opens in multi; every other page opens in single.
3. **Layout memory:** default **per tab, in memory**, reset when the scope changes.
4. **A previewed board outside the control target:** default **read-only, with the caption "仅预览 · 不是控制对象"**. There is no "设为控制对象" button, because that would make the preview choice change the target.
5. **Offline saved boards in multi view:** default **shown dark, captioned "未连接"**.
6. **Reordering boards outside the group:** default **not in v1**.
7. **Content this app cannot draw** (another device's run, an older firmware text scroll): default **empty board plus caption, with no 1 Hz sampling** (keeps the rule at `BoardStateCard.swift:880-883`).
8. **Read-only pages:** default **pinch only steps out, no magnification**.
9. **Mac:** default **no step-out from the mouse wheel**. Menu, right-click, trackpad pinch and double-click instead. Shortcuts ⌥⌘- and ⌥⌘= only if they turn out to be free.
10. **Single target with 2 or more known boards:** default **multi view available**.
11. **Multi-view status line:** default **"全部面板 · 已连接 n/m"**.
12. **Pinch-in on a tile to open it:** default **not in v1**.
13. **The global target counts as "this page's control centre":** default **yes**. A per-page target would be a separate change.
14. **The notice in multi view:** default **the same top strip over the row**.

## 7. Review points rejected or replaced, and why

- **Review 1, point 2 (mouse-wheel and ⌘- step-out safeguards).** The analysis is correct, but it no longer applies. Wheel step-out is removed, and the menu command is explicit and idempotent, so there is no continuous path into multi view.
- **Review 1, point 5, first half (a zoom command channel).** Not needed. There is no "step the zoom down" menu item any more. "全部面板" leaves single view, and that discards the zoom state. The `FocusedValue` half is accepted.
- **Review 1, point 8 (pinch-in picks the wrong tile).** No longer applies: pinch-in is out of v1.
- **Review 1, point 11 (`.viewable` traps page scroll on Mac).** No longer applies to the read-only pages, because `.stepOut` never pans. On Faces it is today's behaviour.
- **Review 1, point 4, "the preference may never arrive".** Not tested and not needed. It is sidestepped by disabling the scroll view's pan synchronously; the lag half is accepted as stated.
- **Review 3, point 8 mechanism (a per-page `ownFrames` override).** Replaced by the app-wide `TextViewModel` source. A page override would fix only the Text page, but the request needs every page's multi view to show the text.
- **Review 2, point 9, "limit tiles and add a +N tile".** Replaced by measured tile frames in the container's coordinate space, which keep the existing sideways scroll correct.
- **Review 2, Low, "fall back to the first board when the previewed board goes offline".** Rejected in favour of the review's other option, the "未连接" placeholder. Switching silently to another board would make the picture and the user's choice disagree.
- **Review 2, Low, "throttle to 15 Hz".** Deferred to a measured threshold in U3 (30 Hz cap only if over budget), rather than chosen in advance.
- **The draft's `tileRects`, `.viewable`, wheel accumulator, ⌘-/⌘=/⌘0 and `accessibilityZoomAction`.** Dropped. Each had either an unverified behaviour or a simpler replacement already covered above.
## AMENDMENT (owner, 2026-11-21) — replaces the default-layout rule in §2 and decision 2/6
Owner: "Text mode still defaults to multi view when multiple boards are connected".
PagePreviewKind.resolve: the Text page opens in MULTI whenever two or more boards are connected (any target: single
board, synced group or stitched group). Every other page opens in single. Per-tab memory still applies after the user
changes it; a scope change resets to this default.

## AMENDMENT 2 (owner, 2026-11-21) — transition robustness (a done-criterion of U4a/U4b)
Owner: "make sure the transition between single board and multi board view is smooth, and cannot be interupted or
malfunction while the animation is playing, try clicking or scrolling or switching to another tab."
- The single<->multi transition is one animation with one source of truth (the layout state); while it runs the
  preview takes no input (taps, double-taps, pinch, reorder long-press are ignored, not queued), and it always ends
  in exactly the target layout, never a mixed frame.
- Leaving the tab, a sheet opening, the app going to background, the scope changing or a board disconnecting during
  the animation must leave the layout at its target, with no half-scaled tile and no stuck "transitioning" flag
  (the flag is cleared by completion AND by onDisappear / a timeout guard).
- Page scrolling during the transition must not tear the animation (the preview is a list row on a phone).
- Reduce Motion: a cross-fade.
- Tests: a reducer test that input during a transition is dropped; a hosted test that samples frames through the
  animation (monotonic, ends at the target frame); UI walker stress steps: during the animation tap the preview,
  double-tap, scroll the page, switch tab and return, open the control centre sheet; screenshot after each, on
  iPhone simulator and on the Mac.

## AMENDMENT 3 (owner, 2026-11-21) — drag vs double-tap, and opening a board selects it
Owner: "is someone tries to drag another board, disable double click. do a good algorithm to distinguish between drag
and tap. if for some reason, a board is dragged away and someone triggers double tap, then let that other board spring
back to its own position before entering single board mode. when entering single board mode, also select that board in
the crontrol center. but exiting does not select other boards, and selecting a board in the control center does not
automatically enter single view."
- While any tile is being dragged (reorder recogniser began/changed, or its drop animation is running), double-tap is
  disabled on every tile.
- Drag vs tap: one classifier for a touch on a tile (movement slop, hold time, velocity, second-tap interval and
  distance between the two taps); a touch that became a drag can never count as a tap; the two taps must land on the
  same tile within the system double-tap interval and a small radius. Pure struct in RinaCore with tests.
- If a double-tap is nevertheless recognised while a tile is displaced: first cancel the drag (no reorder committed),
  let the tile spring back to its own slot, and only when it has settled start the multi -> single transition.
- Entering single view by opening a board ALSO selects that board in the control centre (the control target becomes
  that single board). This REPLACES §2's "preview-only choice / read-only, not the control target" for opened boards
  and decision 4: the opened board is the target, so Faces can draw on it and warnings describe it.
- Exiting to multi view changes no selection. Selecting a board or group in the control centre never changes the
  view (single stays single, multi stays multi); in single view the picture follows the control target as today.

## AMENDMENT 4 (owner, 2026-11-21) — caption highlight for the control target
Owner: "give a little bit of highlight in the text under the board, in both multi and single board mode, to indicate
which board is selected in control center"
- The caption under a board (name + mode) is lightly highlighted (accent tint on the text, semibold; not colour alone:
  also an accessibility trait/value "已选中") when that board is in the control centre's selection: the single target,
  or every member of the targeted group.
- Both views: every tile's caption in multi view, and single view also has the caption line under the board.
- The caption must not change the preview's size (fixed-height caption slot), and the highlight must not shift text.

## AMENDMENT 5 (owner, 2026-11-21)
Owner: "remove the zoom to enlarge into single board funciton, but keep the zoom out to enter multiboard mode function"
- Multi view has NO pinch-in-to-open (decision 12 is now permanent, not "not in v1"). A pinch on the multi view does
  nothing. Entering single view: double-tap (and the Mac menu / right-click).
- Pinch-out at rest in single view still steps out to multi (unchanged).
- Reading to confirm with the owner: magnifying a board inside single view on Faces (existing zoom for drawing) stays.

## AMENDMENT 6 (owner, 2026-11-21) — springs at both zoom limits in single view
Owner: "add some spring action to the pinching when in single board mode, including when zooming out from drawing
enlarge, it should not enter multi mode if starting from zoomed in, so add a little bounce when fully zoomed out into
single board mode as well. also add a spring when soomed in fully. use default swift and ios code for theese if they
exist."
- Confirms: the magnify zoom inside single view (Faces) stays.
- Lower limit (1x): a pinch-out that started zoomed in rubber-bands below 1x while the fingers are down and, on
  release, settles to 1x with a small bounce. It never steps out to multi (already the rule).
- Upper limit (max zoom): pinching past the maximum rubber-bands above it and springs back to the maximum on release,
  with the same small bounce. (Today the scale is hard-clamped at the top: BoardZoomMath / BoardPreviewZoom.)
- Use the system's own motion: SwiftUI's built-in spring presets (.bouncy / .snappy / .spring(duration:bounce:)) for
  the settle, and the standard UIScrollView-style rubber-band curve for the over-pull (the existing below-1x band,
  mirrored at the top). No hand-rolled physics. Reduce Motion: settle without bounce.
- Research first (research-learn-implement): check whether a native zoom container (UIScrollView zoom bouncing,
  bouncesZoom) can provide both limits for free given the drawing gestures; use it if it can, else the presets above.
- Tests: BoardZoomMath unit tests for the upper band (monotonic, bounded), a hosted test that a release above max
  ends exactly at max and a release below 1x from a zoomed start ends at 1x in single view.
