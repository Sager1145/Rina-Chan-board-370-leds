# Real-board test plan — firmware 98f799e with the Mac app (2026-11-12)

Scope: both physical boards (`80B54EF48E09`, `80B54EF74801`) running firmware built
from `main` at `98f799e` (env `esp32s3-rmt-dma`), driven by the Mac Catalyst app's
production models and by the real app UI. Functional coverage of every feature
family, then stress.

## 0. Preflight (done before testing)

| Step | Result |
| --- | --- |
| Build `esp32s3-rmt-dma` at `98f799e` | OK, image SHA-256 `0b8cfe03…5ca2ca` |
| Back up NVS/otadata, LittleFS and the old app image from both boards | OK |
| Write only the app image at `0x10000` (no `uploadfs`, no erase) | OK, hash verified on both |
| Boot check over serial | Both: 11 faces, manual, face 7, brightness 50, `#f971d4`, interval 3000 ms, AP only (no station Wi-Fi), RMT+DMA ready |
| Persistent serial capture on both boards for the whole run | Running |

Baseline above is the state every phase must restore.

## Rules for every phase

- One owner of the hardware at a time; phases run strictly one after another.
- Serial ports are owned by the loggers (opening a port resets the board). Agents
  read the logs and queue console commands through the logger.
- No `uploadfs`, no flash erase, no Wi-Fi credentials, no System Settings changes,
  no Bluetooth toggling, no commits. Product code is not modified; only test code.
- After each phase: boards back at baseline (checked over serial), BLE disconnected,
  no macOS pairing for either board.
- A failing suite is re-run once to tell flaky from deterministic.
- Every failure is recorded with the suite log and both serial logs, then diagnosed
  (firmware / app / test harness / environment) and the diagnosis is challenged by
  a second reviewer.

## Phase A — test code (no hardware)

Existing suites cover a lot; three gaps are filled with new test-only code:

1. **BLE-only switch for the full feature suite.** `MacFeatureHardwareTests`
   refuses to start unless both boards are on station Wi-Fi. Add an opt-in
   `RINA_MAC_BLE_ONLY=1` that skips that requirement and the TCP carrier steps.
2. **`MacExtraStressHardwareTests`** — the stress the existing suites lack (Phase D).
3. **`MacErrorPathHardwareTests`** — negative tests for the new error-message
   support and the firmware's stricter validation (Phase C).

Then one compile pass of the Mac test host.

## Phase B — functional, over Bluetooth

| # | Suite | Covers |
| --- | --- | --- |
| B1 | `tools/test_mac_boards.sh` | Gate: Bluetooth permission, scan, connect both, identity, status, power, frame, brightness step + restore, terminal disconnect |
| B2 | `MacSavedFacesHardwareTests` (2 tests) | 128 mixed faces write/read/reconnect/restore; two-board save coordinator, committed-disconnect retry, overwrite |
| B3 | `MacFeatureHardwareTests` with BLE-only switch | Per board: editor/controls/faces CRUD/import/export, rename + Wi-Fi scan, text upload/play/pause/seek/step/speed, audio performance, video decode/quantize/playback, microphone lip-sync, debug/telemetry. Both boards: group mirror/stitched/gap/slot swap, timed pause/step/resume/stop, group controls and media. Reboot persistence. |

## Phase C — error paths (new in these commits)

Real-board checks that each rejected request produces the firmware's error, the
app's localized message, and leaves the board running:

- Wi-Fi credential validation: password shorter than 8 / longer than 64, SSID over
  32 bytes (dummy values, never a real password) → immediate rejection.
- Out-of-range commands: brightness, interval, `group_start`, `identify`, scroll
  bitmap width/frames, `startFrame`, invalid `targetMode`, unknown command.
- Faces: missing id, stale `expect`, `createOnly` conflict, oversize reply path
  of `face_upsert`.
- Blob framing: wrong total size, short chunk, out-of-order offset → resync.
- Coverage count: which firmware errors show localized text vs raw English.

## Phase D — stress, over Bluetooth

| # | Suite | Load |
| --- | --- | --- |
| D1 | `tools/test_mac_stress.sh` | 50 frames per board, 50 group frames per mode, settings bursts, 20 selected-board switches, readback each step |
| D2 | `MacScrollStressHardwareTests` | 40 target switches × 10-frame bursts, group bursts, every scroll rate single/mirror/stitched, measured physical FPS and sync |
| D3 | `MacExtraStressHardwareTests` | (a) command flood: hundreds of unpaced mixed commands, final state verified; (b) mode thrash: manual ↔ auto ↔ text scroll ↔ live frames ↔ group, 100+ switches; (c) max-rate frame stream for 60 s with drop/ack accounting; (d) upload interruption: cancel/restart scroll uploads mid-blob; (e) connect/disconnect churn ×30 including mid-command; (f) face CRUD churn; (g) both boards loaded at once with different workloads; (h) heap/min-free/refresh-fail trend before vs after (leak check) |

Pass criteria for stress: no panic/reset/watchdog in serial logs, `refreshFail`
unchanged, heap returns to within a small margin of baseline, every final-state
readback matches, board stays connectable.

## Phase E — real app UI

Build the Release Mac app, drive it as a user: discover and connect both boards,
then each tab — Control (draw, faces, brightness, color, auto), Text (send, speed,
pause), Live/Video, Groups (create, mirror/stitched), Settings, Debug — with
fast tab/mode switching at the end. Board state confirmed over serial. App is
quit afterwards.

## Phase F — closing checks

- Both boards at baseline over serial; no pairing left; loggers' full logs scanned
  for panics, resets, brownouts, refresh failures, heap trend.
- Failure triage and challenge; coverage vs this plan; gaps listed.

## Not covered without your input

- **Wi-Fi/TCP carrier** (mixed BLE+TCP, both TCP, carrier switching during group
  playback, Home Wi-Fi join success): the boards have no station network and the
  password must be typed by you. `tools/test_mac_features.sh` runs this once both
  boards are provisioned.
- Board hotspot join from the Mac (needs Location permission).
- Physical buttons, battery/charging behaviour and what the LEDs actually look
  like — these need eyes and hands on the boards.
