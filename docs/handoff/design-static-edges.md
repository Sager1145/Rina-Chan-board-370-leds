# FINAL design: whole-character edges in Text Static mode (LEFT, and LEFT+RIGHT)

Repo root (read-only copy): `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy`. The `path:line` references below are relative to that root. Nothing was edited and nothing was built.

## 0. Evidence

### Proven in code
- **The firmware can only darken a whole board region outside the text.** A cell is dark only when `col = f − V + X + (xStart+lx)` falls outside `[0,W)` (`esp32s3_firmware/src/group_math.h:91-99`, `scroll_session.cpp:19-43`). So RIGHT (blanking part of one board) needs a firmware change. LEFT does not.
- **viewportX bound is a check only.** `scroll_seek` and `group_start` reject anything outside `0…V−22` (`protocol.cpp:1704-1708`, `:1471-1472`). Storage is `uint16_t scrollViewportX` (`state.h:74`), and the render uses int64 math. The bound guards nothing else.
- **`scroll_seek` without `viewportX` keeps the last value.** A seek also sets user-pause and re-renders straight away (`scroll_session.cpp:323-360`).
- **`resume_scroll` does not re-render straight away.** It only restarts the tick clock: `lastScrollFrameMs = millis()` (`scroll_session.cpp:240-241`).
- **`scrollSessionRewindIfEnded` calls `scrollSessionSeek(0)`** (`:377`).
- **The firmware already ships optional capability tokens** (`group_60fps`, `apply_face_frame`; `protocol.cpp:863-875`). The app requires only `identify, clockSample, scrollView, groupStart` (`BoardGroupCoordinator.swift:427`).
- **Every bitmap goes through `ScrollRasterizer.buildTextBitmap`.** That covers `makeTimeline` (`ScrollRasterizer.swift:199`) and `GroupScrollBitmap.build` (`GroupScrollBitmap.swift:33`). Advances are applied in its loop (`:109-139`), and `charSpacing = 0` (`:59`).
- **Whitespace is a 6-column space glyph.** Every whitespace scalar (including U+3000 and newline) becomes `.space`, 6 columns (`ArkPixelFont.swift:118-121`, `ScrollRasterizer.swift:60`).
- **Whitespace-only text is rejected**, so the text always has an inked character (`GroupScrollBitmap.swift:25`, `ScrollRasterizer.swift:192`).
- **Font facts (`ark12.json`), from the draft's script and reviewer 1.** Advances are only 0, 6 or 12. No glyph draws outside `[x0, x0+advance)`. Zero-advance glyphs draw nothing.
- **The single-board slider breaks the LEFT rule.** It is shown in Static mode (`ScrollTextView.swift:521-528`). Drag commit and the VoiceOver adjust (`:1063-1067`) call `TextViewModel.seek(toFrame:)` (`TextViewModel.swift:811-831`). That clamps by column and sends no clip.
  - Groups have no progress bar (`ScrollTextView.swift:255-259` comment).
- **Group adoption only recognises gapless static.**
  - `heldDisplay` returns `.scrolling` unless the group is stitched, has a gap, and every board's `viewportX` matches its gapless edge (`BoardGroupCoordinator.swift:619-627`).
  - The held start then re-seeks to the edges of that display (`:974-981`).
  - Adoption checks only `frameCount`, not `fontId` or `generatorVersion` (`:818-822`; grep finds neither in the coordinator). Single-board restore checks both (`TextViewModel.swift:915-916, 925`).
- **Places that use `viewportX(for:)` / `currentViewportXs()`.**
  - Uploads: `:928`, `:1512`, `:1693`.
  - `group_start`: `:1031`, `:1433`, `:1607`, `:1970`, `:2016`, `:2462`.
  - Held seeks: `:976-980`, `:1718-1722`, `:2294-2303`, `:2681-2689`.
  - Snapshot: `:2141-2142`.
- **Preview key includes per-board edges.** `GroupScrollPreview.contentKey` contains `viewportXs` (`GroupScrollPreview.swift:104-106`). Today those depend only on the display. Under LEFT they would change on every move, and the member holds would be dropped each time.
- **The "held" check is plain equality.** `held` is `engine.display == model.groupDisplay` (`ScrollTextView.swift:364`). Any mismatch makes the first move start from home.
- **No owner decision about the frame buttons exists.** There is no recorded decision to remove 上一帧/下一帧 (grep of `docs/`). The draft's "owner asked to remove redundancy" has no source and is dropped.

### Inferred, not tested
- Old firmware ignores an unknown `clipRight` field, because the reads are lenient `cint`.
- Moving the adoption display decision into `startGroup` after the bitmap build (≈`:818`, before `:851`) is safe for the other callers of `adoptRunningScroll`.

## 1. Semantics

**Character edges.**
- `E = [e0=0 < e1 < … < en=W]`: the start column of each character plus the text width. Zero-advance scalars are merged into the character before them.
- `blank[i]` is true when columns `[E[i], E[i+1])` have no lit pixel in any row. Spaces are blank.
- A valid start is an index i with `blank[i] == false`. That gives the first valid start `F` and the last valid start `L`.
- `nextValid(i)` is the first valid start ≥ i, or n if there is none.
- E and `blank` are the "cut-off markers". They live on the app side only (§3). The uploaded bytes do not change.

**One board starting at a valid start s.**
- Let `j = max{ i ≥ s : E[i] ≤ E[s]+22 }`.
- Defensive case: if `j == s` (a glyph wider than 22, which this font does not have), use `j = s+1` and clip 22.
- Next board start:
  - `REPEAT_CUT_CHARACTER = true` (recommended, §6 D1): `next(s) = nextValid(j)`.
  - If REPEAT is false: `next(s) = nextValid(E[j]==E[s]+22 ? j : j+1)`.
- Clip:
  - LEFT only: `clip(s) = 22`.
  - LEFT+RIGHT: `clip(s) = (j == n) ? 22 : E[j] − E[s]`.
  - A cut blank character has no ink, so the clip only matters for inked characters.

**N boards (stitched).**
- `s_0` is the only free choice. Each following start is `s_{k+1} = next(s_k)`.
- Once some `s_k == n`, the remaining boards are empty.
- Mapping, all boards on one shared frame:
  - `frame = V + E[s_0]`
  - `X_k = E[s_k] − E[s_0]`, or `W − E[s_0]` for empty boards
  - `clipRight_k` as above, 22 for empty boards
- So `0 ≤ X_k ≤ W` always holds.
- Gaps play no part under LEFT. The 忽略板间间隔 toggle is greyed while LEFT is on and keeps its stored value.

**Mirror and one board.** Both use N = 1. Every member gets `X = 0` and the same clip. V is 22.

**Static range under LEFT.**
- `s0Max = min{ valid s_0 : ∃k<N, next(s_k) == n }`. This always exists, because `s_0 = L` qualifies (a glyph of 12 or less fits).
- `next` only grows as `s` grows, so a linear scan is correct.
- Range in frames: `[V+E[F], V+E[s0Max]]`. The existing `frame > lowerBound` and `frame < upperBound` checks keep working.

**Firmware bound.** Skipping blank characters can push `X_{k+1} − X_k` to 24 or more, which is above `V−22` for gap-free groups. So the `scroll_seek` bound widens to `0 ≤ viewportX ≤ frameCount−1` (§4). With that change both REPEAT values fit, so the REPEAT choice is a semantic question only.

**Moves under LEFT.**
- `.home` goes to `F`.
- A character move is ±1 over valid starts, clamped to `[F, s0Max]`. It uses the real 6- or 12-column step.
- The frame buttons (上一帧/下一帧) are disabled (§6 D3).

**Snapping a held frame f** (for `.keep`, or when LEFT is turned on).
- Round down: `max{ valid s : E[s] ≤ f−V }`. If that set is empty (for example right-aligned short text with `f < V`), use `F`.
- Then clamp to `s0Max`.
- Turning only RIGHT on or off never moves text. It only changes the clip.

**Single-board slider under LEFT.**
- Drag and commit, the unbracketed commit, and VoiceOver all round to the nearest valid start (ties go to the lower start) and clamp to `[F, sMax]`.
- The result is sent through `hold(at:)`, so it carries the clip.
- The scrub preview draws the snapped frame with that clip.

**Switching modes needs no re-upload.**
- Static → Scrolling:
  - One board: `resume_scroll`. The firmware resets the clip to 22 and re-renders straight away.
  - Group: `group_start` with layout edges at `pausedFrame`.
- Scrolling → Static: hold at the LEFT home with the flow views.
- The bitmap, frame count, `timelineId` and `generatorVersion` (`rina-textgen-7.0.0`) are unchanged.

**Toggles.**
- RIGHT is shown as `left && right` and is disabled while LEFT is off.
- Turning LEFT off also clears the stored RIGHT, so the RIGHT-only state can never exist.
- Both toggles are greyed with "需要更新固件" when a target board lacks the `scroll_clip` capability (§6 D4).

## 2. Protocol and firmware

**New optional field `scroll_seek.clipRight` (0…22).**
- A cell whose window column `xStart+lx` is at or past `clipRight` is dark.
- Leaving the field out means 22.
- Any other value gets `ERR 400 "clipRight out of range"`, `++commandsRejected`, and nothing changes.

**Wider `viewportX` bound on `scroll_seek` only.**
- New rule: `0 ≤ viewportX ≤ scrollFrameCount−1` (`protocol.cpp:1704-1708`).
- The `group_start` bound (`:1471-1472`) stays as it is, because group starts always send layout edges.
- Update the comment at `scroll_session.h:90`.

**Firmware changes:**
- `state.h:74`: add `uint8_t scrollClipRight = 22;`.
- `group_math.h`: add `inline bool scrollCellClipped(uint16_t boardX, uint8_t clipRight) { return boardX >= clipRight; }`.
  - Use it in `scrollSessionRenderFrameLocked` (`scroll_session.cpp:31`). Columns increase, so `break`.
  - All render paths (tick, seek, overlay unpause) go through this function, so they all respect the clip.
- One helper, `setScrollClipLocked(uint8_t)`, called under the scroll lock:
  - `scrollSessionSeek(frame, viewportX, clipRight = 22, hold)` always sets the clip. The default keeps the `scrollSessionSeek(0)` at `:377` and the host tests at `audit_repairs_cases.cpp:611-618` resetting it.
  - Set to 22 in reset (`:176`), upload install (`:554`), `scrollSessionStep` (`:289`), `scrollSessionStart` (`:424`) and `scrollSessionGroupStart` (`:655`).
  - In `setFirmwareScrollPauseFlag`, when `userFlag && !paused` (resume), set 22. If the clip was below 22, render and present the current frame straight away. Otherwise a clipped frame stays up for up to 2 s.
  - A system pause or unpause (overlay) must not touch the clip.
- Add `clipRight` to `ScrollMetaOut` (`scroll_session.h:42`), `scrollSessionCopyMeta` (`:580`) and the `get_scroll_meta` reply.
- Add `caps.add("scroll_clip")` (`protocol.cpp:~866`). It means "clipRight plus the wider seek bound".

**Docs:**
- `docs/RINALINK_PROTOCOL_V1.md`:
  - `scroll_seek{frameIndex,viewportX?,clipRight?,hold?}`, with the new bound.
  - The §7.1 render rule.
  - The caps list.
  - `get_scroll_meta`.
- `docs/CONNECTION_API.md`: the same entries.
- `BOARD_GROUP_SPEC.md` §1.4: add a note on per-board static views.

## 3. RinaCore

- **`ScrollRasterizer.swift`:**
  - Add `public let characterEdges: CharacterEdges` to `ScrollBitmap` (`:5`). The `init` default is `CharacterEdges(columns: [0, width], blank: [false])`, so synthetic bitmaps and `ScrollPlayback.canvas:112` keep working.
  - In the existing loop of `buildTextBitmap` (`:126-138`), record `x` before each glyph and skip zero-advance duplicates.
  - After blitting, compute `blank[i]` from `rows` over `[E[i],E[i+1])`.
  - There is no new API, and the `GroupScrollBitmap`, `ScrollTimeline` and `PlayState` signatures do not change.
- **New `StaticCharacterFlow.swift`** (pure functions):
  - `struct CharacterEdges { columns: [Int]; blank: [Bool] }`
  - `struct BoardView: Equatable { viewportX: Int; clipRight: Int }`
  - `static let repeatsCutCharacter = true`
  - `views(edges:start:boards:clipsRight:) -> [BoardView]`
  - `firstStart`, `lastStart(edges:boards:)` (this is `s0Max`), `frameRange(edges:boards:virtualWidth:)`
  - `snappedDown(edges:frame:virtualWidth:)`, `nearest(edges:frame:virtualWidth:)`
  - `targetFrame(from:fromHome:characters:edges:boards:virtualWidth:) -> Int`. This is the single move function used by both the single-board model and the group engine.
  - `start(atFrame:)` returns nil when the frame is not a flow frame.
- **`ScrollPlayback.swift:76`:** `frame(of:at:viewportX:clipRight: Int = MatrixGeometry.cols)`. Window column `x ≥ clipRight` is dark. Add the same parameter to `ScrollTimeline.frame(at:)`.
- **`RinaCommand.swift:32, 161`:** `scrollSeek(frameIndex:viewportX:clipRight:hold:)`, with `clipRight: Int? = nil`. Encode it only when it is below 22. Update the existing pattern matches.
- **`Messages.swift:578`:** add `ScrollMeta.clipRight: Int?`.
- **`Messages.swift:~922`:** add `BoardCapability.scrollClip = "scroll_clip"`. It is optional and not added to `requiredCaps`.

## 4. App

**`TextViewModel.swift`:**
- Add `staticWholeLeft` (key `textStaticWholeLeft`) and `staticWholeRight` (key `textStaticWholeRight`), both default false. Use the same `UserDefaults` pattern as `ignoreGroupGap` (`:336-341`).
  - The `didSet` of LEFT clears RIGHT when LEFT goes false.
- Add `enum StaticEdgeMode { columns, characters(clipsRight: Bool) }` and `edgeMode`.
- `groupDisplay` (`:344`):
  - static with LEFT: `.staticCharacters(clipsRight: staticWholeRight)`
  - static without LEFT: `.staticColumns(ignoresGaps: ignoreGroupGap)`
  - otherwise `.scrolling`
- `staticRange` (`:354`) uses the flow range under LEFT.
- `canMoveStatic` and `moveStatic` (`:358-383`) take a `StaticTextMove`. Under LEFT they call `StaticCharacterFlow.targetFrame`. Column moves return false or do nothing.
- `hold(at:)` (`:400`): under LEFT, it computes the view from the frame and sends `clipRight`. On success it sets `boardClipRight`.
- `boardClipRight: Int`:
  - Starts at 22.
  - Set by a successful hold, and on restore (`:901-990`) from `meta.clipRight ?? 22`.
  - Reset to 22 after resume, step, a non-hold seek or an upload.
  - `previewFrame` (`:413`) and the scrub preview draw with it.
- `applyDisplayMode` (`:388`) and the held upload (`:636-638`) use the flow home. The held upload computes its clip from `built.bitmap`, because `self.timeline` is set only later (`:645`).
- `seek(toFrame:)` (`:811`): in static mode under LEFT, snap to the nearest start (`nearest`), clamp it, and route it through `hold(at:)`.
- Changing a toggle while this page holds the text calls `hold(at: snappedDown(current))`.

**`BoardGroupCoordinator.swift`:**
- `GroupTextDisplay` (`:9`) becomes an enum: `.scrolling | .staticColumns(ignoresGaps:) | .staticCharacters(clipsRight:)`.
  - Computed `isStatic` and `ignoresGaps` keep the current readers.
  - Keep `staticText(ignoringGaps:)` as a factory for `.staticColumns`, so the 31 test call sites stay valid.
- `StaticTextMove` (`:21`) gets a `characters` field, and `then` adds both fields. Add a `.characters(_:)` constructor.
- Replace `viewportX(for:)` and `viewportXs` (`:1251-1270`) with:
  - `layoutViewportX(slot:)`, used for uploads `:928/:1512/:1693` and every `group_start` (`:1031, 1433, 1607, 1970, 2016, 2462`).
  - `boardViews(display:frame:order:mode:layout:edges:) -> [id: BoardView]`, used for the four held seeks (`:976-980`, `:1718-1722` whose target tuple gains the clip, `:2294-2303`, `:2681-2689`) and for the snapshot.
  - `boardViews` takes the frame and edges explicitly. At `:976` there is no `PlayState` yet, so pass `bitmap.characterEdges`.
  - Mirror uses N = 1 for every member.
  - Done when grep finds no `viewportX(for:` or `currentViewportXs`.
- `SeekPlan.staticMove(move, display)`, `target()` (`:2609`), `showStatic(group:display:move:)` (keep the `ignoringGaps:` overload as a one-line forwarder) and `staticRange(group:display:)` (`:2574`). Under `.staticCharacters` they use `StaticCharacterFlow`.
- Adoption:
  - `adoptRunningScroll` and `adoptRunningScrollIfNeeded` (`:551`, `:655`) get `preferredDisplay: GroupTextDisplay? = nil`, which becomes part of the coalescing key. `ScrollTextView.adoptIfOrphaned` passes `model.groupDisplay`.
  - `Adoption` (`:689`) carries the metas and `preferredDisplay`. Also require `fontId` and `generatorVersion` to equal the rasterizer's.
  - Inside `startGroup`, after the frame-count check (`:818`) and before `:851`, `heldDisplay` decides:
    1. Not paused, or a different member order: `.scrolling`.
    2. Otherwise, if `preferredDisplay` is static and every slot's `(viewportX, clipRight ?? 22)` equals what that display gives at the shared `frameIndex`, use it.
    3. Otherwise try in order: `.staticCharacters(clipsRight: any clip < 22)` (any mode, flow frame required), then `.staticColumns(true)` (stitched with a gap > 0), then `.scrolling`.
- `PlaybackSnapshot` (`:2105`) gets `clipRights: [Int]` and `display`.

**`GroupScrollPreview.swift`:**
- `:265`: pass `clipRight: snapshot.clipRights[index]`.
- `:106`: key on `groupID|sourceText|frameCount|display` instead of `viewportXs`. The display value has no frame in it, so a change of display still drops the holds, and a move no longer does.

**`BoardGroupPlayback.swift:154`:** forward the new `showStatic` signature.

**`ScrollTextView.swift`:**
- One section inside `playbackSection` (`:241-253`), outside the group/single `if`, shown when `displayMode == .staticText`:
  - Toggle LEFT, id `text.static.wholeLeft`.
  - Toggle RIGHT, id `text.static.wholeRight`, `.disabled(!left || !capable)`.
  - 忽略板间间隔, stitched only, `.disabled(left)`. This moves out of `groupGapSection` (`:389-406`).
  - One footer.
- For one board, put this section above the progress-bar section.
- The buttons send `.characters(±1)` or `.columns(±1)` (`:359-386`, `:993-1006`).

**`StaticTextControls.swift:43-46`:** add `frameMovesEnabled`, false under LEFT.

**`Localizable.xcstrings`:**

| zh-Hans | en | ja | zh-Hant |
|---|---|---|---|
| 左边缘不截断文字 | Whole characters at left edge | 左端で文字を切らない | 左邊緣不截斷文字 |
| 右边缘不截断文字 | Whole characters at right edge | 右端で文字を切らない | 右邊緣不截斷文字 |

Footer (zh): "每块板从一个完整的字开始，板间间隔不起作用；打开右边缘后，放不下的字只在下一块板显示。逐帧移动在左边缘打开时不可用。" Translate it into the other three languages, and add "需要更新固件" in all four.

## 5. Ordered plan (each step ends at a gate)

1. **Core edges.**
   - Work: `ScrollBitmap.characterEdges`, filled in the rasterizer.
   - Gate: the existing rasterizer and golden tests pass unchanged (the bytes are identical), and new `CharacterEdgesTests` pass:
     - "AB中文CD" gives `[0,6,12,24,36,42,48]`.
     - On a corpus with ZWJ, VS16, spaces and zero-advance scalars: `last == width`, ink stays inside its range, and `blank` is true exactly for spaces.
2. **Core flow.**
   - Work: `StaticCharacterFlow` and `ScrollPlayback` `clipRight`.
   - Gate: tests for one board and N = 2/3 with gaps 0 and greater than 0. They cover:
     - LEFT clip 22, and RIGHT clips.
     - Exact fit (synthetic edges).
     - Short text: one position, dark boards.
     - "Hello world" never starts a board on the space.
     - Leading and trailing spaces.
     - `s0Max` monotone.
     - `0 ≤ X_k ≤ W`.
     - Snap with `f < V` gives `F`.
     - Nearest snap.
     - The playback clip on centred short rows.
3. **Firmware.**
   - Work: `clipRight`, the wider seek bound, the helper, the resume re-render, meta and caps.
   - Gate: host tests:
     - `group_math_test.cpp` covers `scrollCellClipped`.
     - `scroll_fixture.h` adds the clip model, with a short row.
     - A new `scroll_clip_test.py` (source grep) checks the 400 replies, the reset sites, meta, caps and the bound.
   - Hardware gate: `scroll_seek{clipRight:12,hold:true}` blanks columns 12-21, and `resume_scroll` clears it straight away.
4. **RinaCore protocol.**
   - Work: `RinaCommand.clipRight` (encoded only when below 22), `ScrollMeta.clipRight`, `.scrollClip`.
   - Gate: `RinaCommandTests` and the decode test.
5. **One board.**
   - Work: settings, move type, `TextViewModel`, slider snap, `boardClipRight`, controls, toggles, strings.
   - Gate: `StaticTextModeTests`:
     - LEFT home.
     - A 6- or 12-column character step.
     - Frame moves disabled.
     - A seek sent with `clipRight`.
     - RIGHT shown off and disabled while LEFT is off, and LEFT off clears RIGHT.
     - The slider snaps.
     - `.keep` snap.
     - Send in static mode: upload, then a clipped seek.
     - Switching modes sends commands only.
     - The restore preview uses `meta.clipRight`.
     - Extend `testSelectorAndGapSettingAreRemembered` to both keys.
   - Gate: `TextSelectorLayoutTests` (RIGHT disabled while LEFT is off).
6. **Group.**
   - Work: the enum, `boardViews` and `layoutViewportX`, `target`/`staticRange`, adoption, snapshot and preview key.
   - Gate: `BoardGroupTests` and `Fix44GroupTests`:
     - Per-board `(X, clip)` on one shared frame.
     - Uploads and `group_start` use layout edges.
     - Resume uses `pausedFrame`.
     - No re-upload when switching.
     - Mirror uses N = 1.
     - A rejoining board gets the same view.
     - The gap toggle has no effect under LEFT.
     - Adoption recognises LEFT and LEFT+RIGHT for mirror and for gap-0 stitched groups, prefers the page's display, and rejects a font mismatch.
     - The `contentKey` is stable across moves.
   - Gate: grep finds no `viewportX(for:`.
7. **Hardware.**
   - Order: one board, then a 3-board stitched group with gaps, then a gap-0 group, then mirror.
   - For each: LEFT, LEFT+RIGHT, character moves to both ends, the slider, Static↔Scrolling, relaunch adoption with no jump, and old firmware greying the toggles.
   - Screenshot every step. Check the preview matches the boards and RIGHT is greyed while LEFT is off.

## 6. Owner decisions (recommended default first)

- **D1. LEFT only: what the next board starts with.**
  - Default: it starts with the character that was cut, shown whole (REPEAT). Every character is readable on some board, and RIGHT then only blanks the partial copy.
  - The other choice is to start with the character after the cut one, which can then be read nowhere.
  - Show a two-board mockup ("…中(10 columns) | 中…").
- **D2. Board starts on spaces and blank characters.**
  - Default: never start a board on a blank character, including leading spaces at home. This matches "从第一个column开始".
  - It needs the wider firmware seek bound (§2).
- **D3. 上一帧/下一帧 while LEFT is on.**
  - Default: disabled, with a footer line. A one-column move would break the LEFT rule.
- **D4. Capability gating.**
  - Default: both toggles need `scroll_clip`, and are greyed with "需要更新固件" otherwise. Without it, RIGHT fails silently on old firmware, and group LEFT gets 400 errors.
  - It is not added to `requiredCaps`.

## 7. Review points accepted
- **R1#1 / R3#1:** slider. Accepted, using the snap variant.
- **R1#2:** adoption guards. Accepted.
- **R1#3:** empty snap set. Accepted.
- **R1#4 / R2#3:** prefer the page's display in adoption. Accepted.
- **R1#5 / R3#3:** spaces. Accepted as D2, plus the wider bound that both reviews missed.
- **R1#6:** preview clip from the board. Accepted as `boardClipRight`.
- **R1#7 / R2#4:** call-site list. Accepted: uploads and `group_start` use layout edges, and only held seeks and the snapshot use flow views.
- **R1#8:** font check in adoption. Accepted.
- **R2#1:** edges on `ScrollBitmap`. Accepted.
- **R2#2:** display enum. Accepted.
- **R2#5:** one target function. Accepted.
- **R2#7:** clip helper. Accepted.
- **R3#2:** RIGHT shown on while greyed. Accepted, and the stored RIGHT is cleared when LEFT goes off.
- **R3#4:** frame buttons. Accepted as D3.
- **R3#6:** confirm REPEAT with a picture. Accepted as D1.
- **R3#7:** one section and shorter English labels. Accepted.

## 8. Review points rejected or changed
- **R2#3 "drop `clipRight` from `get_scroll_meta`".** Rejected. It is the only way to tell LEFT from LEFT+RIGHT for a board held by another device, and the single-board preview needs it.
- **R2#6 / R3#5 "gate only RIGHT".** Changed. With D2, a group under LEFT sends `viewportX` above `V−22`, which old firmware rejects, so both toggles are gated.
- **R2's "key `contentKey` on layout edges".** Changed to key on the display value. Layout edges would stop holds being dropped when the gap toggle changes, which today's code does on purpose.
- **R3 minor "set the switches to match the adopted display".** Rejected. It would silently change the user's stored settings. It stays a known risk, and the gap toggle behaves the same way today.
- **Draft §2 reason 3 ("only REPEAT fits the bound").** Withdrawn. The wider bound makes REPEAT a semantic choice only.
- **Draft's "owner asked to remove redundancy".** Withdrawn, because no source exists.
- **Draft's `buildTextLayout` and `ScrollTimeline.edges`.** Removed in favour of R2#1.

## 9. Risks
- **Adoption can still disagree with this phone's switches** when another device held the boards differently. The page then shows the text as not held, and the first tap moves it, as the gap toggle does today.
- **A font change** (overhanging glyphs, or glyphs wider than 22) invalidates the blank and clip rules. The step 1 corpus test catches this.
- **Single-board `resume_scroll`** depends on the new straight-away re-render, otherwise a clipped frame stays up for one interval. Firmware host test and hardware step 3 cover it.
- **The wider seek bound** lets a bad client set a board dark through `viewportX`. That is only a display issue.

## Key files (absolute)
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/ios/Packages/RinaCore/Sources/RinaCore/ScrollRasterizer.swift`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/ios/Packages/RinaCore/Sources/RinaCore/ScrollPlayback.swift`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/ios/Packages/RinaCore/Sources/RinaCore/RinaCommand.swift`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/ios/Packages/RinaCore/Sources/RinaCore/Messages.swift`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/ios/RinaBoard/Services/BoardGroupCoordinator.swift`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/ios/RinaBoard/Services/BoardGroupPlayback.swift`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/ios/RinaBoard/Features/Text/TextViewModel.swift`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/ios/RinaBoard/Features/Text/ScrollTextView.swift`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/ios/RinaBoard/Features/Text/StaticTextControls.swift`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/ios/RinaBoard/Features/Groups/GroupScrollPreview.swift`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/esp32s3_firmware/src/scroll_session.cpp`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/esp32s3_firmware/src/protocol.cpp`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/esp32s3_firmware/src/group_math.h`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/esp32s3_firmware/src/state.h`
- `/private/tmp/claude-501/-Users-sager-Documents-GitHub-Rina-Chan-board-370-leds/fe25e6f6-5d02-4a1d-ada0-f65dfad75dd2/scratchpad/batchj-copy/esp32s3_firmware/src/scroll_session.h`
## AMENDMENT (owner, 2026-11-21) — replaces D1 and the LEFT-only clip rule

Owner: "这个character cutoff的判断需要根据实际板子宽度，和character的宽度进行。即使右侧没打开，如果有50%左右的文字被cutoff了，依然需要移动到下一块板子"

For a board of width B columns (the board's real width, never a hard-coded 22) starting at valid start s, let c be the
character crossing the right edge (E[c] < E[s]+B < E[c+1]), width w = E[c+1]-E[c], cut = E[c+1]-(E[s]+B).
- LEFT+RIGHT: c is never shown here: clip = E[c]-E[s]; next board starts at nextValid(c).
- LEFT only: if cut/w >= cutMoveThreshold (one constant, 0.5): c MOVES: clip = E[c]-E[s] (not shown here), next board
  starts at nextValid(c). Otherwise c stays, shown cut at the edge as today (clip = B), and the next board starts at
  nextValid(c+1).
- No character crossing the edge: clip = B, next = nextValid(j).
So REPEAT_CUT_CHARACTER is gone: a character is shown on exactly one board. LEFT alone therefore also needs the
firmware clip (scroll_clip), not only RIGHT.
