# RinaLink v1 — transport-agnostic control protocol (BLE + TCP)

Status: **v1 — implemented in firmware `rinalink-2.0.0`** — supersedes the HTTP/REST WebUI API (`/api/*`).
The firmware no longer serves any web content. One binary message format is carried
over three transports; the iOS app picks the transport, the firmware dispatches every
message through one `protocol.cpp` command handler.

## 1. Transports

How to find, connect to and identify a board over each carrier (advertisement
bytes, GATT UUIDs, MTU, ports, Bonjour TXT, hotspot, timeouts, worked
examples) is specified in **[CONNECTION_API.md](CONNECTION_API.md)**. This
document keeps the messages and their semantics.

| Transport | Carrier | Discovery |
|---|---|---|
| **BLE** | GATT service `52494E41-0001-4C49-4E4B-000000000001`, RX / TX / INFO | Scan for the service UUID; the name is in scan-response manufacturer data |
| **Wi-Fi STA** | TCP :5370 on the user's LAN | Bonjour `_rinalink._tcp.local`, TXT `uuid`, `name` |
| **Wi-Fi hotspot** | TCP :5370 on the board's SoftAP | Address from `wifi_status.apIp` |

Wi-Fi run mode is persisted in NVS: `off | ap | sta | sta_or_ap` (default `ap` until
credentials exist, then `sta_or_ap`: try STA for 15 s, fall back to AP). BLE is
independent and always advertising when no BLE central is connected.

**Board identity.** A board's only identity is its **`uuid`**: a UUIDv5 of the
12 uppercase hex digits of its Bluetooth MAC under the namespace
`6bd243d5-8351-510a-b9d3-93d0c30045cb`, lowercase and hyphenated (board
`80B54EF74801` is `5c56f1c7-f2fa-52e4-b174-eeae7faf4069`). The firmware derives
it; clients only read it, from BLE INFO, `get_info`, the full `GET_STATUS` reply
and the Bonjour TXT record, and verify it after every connect. The board
**name** is display only: changing it changes nothing else. Hostname
`rinaboard-<hex>`, Bonjour instance `RinaBoard-<HEX>` and SSID
`RinaChanBoard-<HEX>` carry the hardware hex so they are unique, but they are
addresses, never identity. Details: CONNECTION_API.md "Identity and names".

### 1.1 BLE

See [CONNECTION_API.md §3](CONNECTION_API.md#3-bluetooth-le). INFO
(`…0004`, read) is `{"proto":1,"device":"RinaChanBoard-V2","name":"<name>","fw":"<ver>","mtu":<n>,"tcpPort":5370,"uuid":"<uuid>"}`;
there is no `wifi` object here — use `CMD wifi_status` (§4). Clients enable TX
notifications and verify a `PING` reply before reporting the board ready; the
firmware sends no events until TX notifications are on, so read state
explicitly afterwards (`GET_STATUS` / `GET_FRAME` / `GET_PREVIEW_SYNC`).
One central at a time; TCP and BLE may be connected simultaneously and the
firmware pushes events to every connected client.

### 1.2 TCP

See [CONNECTION_API.md §4](CONNECTION_API.md#4-wi-fi-station-tcp). Same framing
as BLE, no slicing. Keep-alive: the client sends `PING` every 5 s if idle; the
firmware drops a socket idle for 20 s. Max 2 TCP clients.

## 2. Message framing (identical on both transports)

```
offset  size  field
0       1     magic      0xA5
1       1     type       message type (§3)
2       1     seq        request sequence id (client-chosen, echoed in the reply; events use 0)
3       1     flags      bit0 = MORE (reply continues in the next message of the same seq/type)
4       2     length     payload length, little-endian, 0..4096
6       n     payload
```

Maximum payload 4096 B, measured after JSON/UTF-8 encoding, including every field,
quote, separator, and escape. Clients must reject an oversized encoded request
before writing any bytes. Larger bodies (saved-faces JSON, scroll frame sets) go through
the **blob** messages (§3.3), which are chunked by design and acked per chunk so BLE
flow control is implicit. Replies always carry the request's `type | 0x80` and `seq`.
A single reply whose serialized JSON exceeds 4096 B (e.g. `GET_SCROLL_META` with a
large `sourceText`) is split across multiple frames of the same `type | 0x80` and
`seq`, with the MORE flag (bit0) set on every frame but the last; clients must
concatenate payloads across MORE-flagged frames before parsing.
Errors reply with type `0xFF` and JSON `{"ok":false,"error":"...","code":<int>}`
(codes mirror the old HTTP statuses):

| code | meaning |
|---|---|
| 400 | bad request |
| 404 | not found |
| 409 | conflict |
| 413 | too large |
| 500 | internal failure |
| 503 | service unavailable. LittleFS is not mounted, for saved-face mutations (`face_rename`, `face_reorder`, `face_delete`, `face_upsert`, `faces_clear_user`) and for `GET_FACES`. Also `apply_saved_face` when the request includes an `id` and the saved-face list cannot be loaded (`"saved faces unavailable"`). |
| 507 | no memory |

Both transports carry a byte stream: a successful send must deliver the complete
frame, or close the carrier on a partial write. After a valid header, payload bytes
may contain `0xA5`, so a truncated payload followed immediately by another frame
cannot be distinguished from a single fragmented frame. Do not scan that payload
for apparent new packets; recover at a timeout or a new carrier connection.
The firmware attempts to reply ERR 413 with the request's own sequence to a
header declaring a payload larger than 4096 B and closes that carrier; clients
may observe the close without the reply. A BLE write that does not fit the
inbound buffer also closes the carrier.

Sequence 0 is reserved for events. The 255 request sequence IDs must not be shared
by outstanding requests; clients must report busy when none is available. Replies
must match both the expected type and the sequence. In particular, `SET_FRAME` and
`GET_FRAME` replies share type values with events, so type alone is insufficient.
RinaLink v1 carries no session nonce: a delayed same-type reply is indistinguishable
after its sequence is reused. Carrier teardown and rejection of callbacks from old
connections are part of recovery, not a substitute for a wire-level session ID.

## 3. Message types

### 3.1 Control (JSON payloads, UTF-8)

| type | name | request payload | reply payload |
|---|---|---|---|
| 0x01 | `CMD` | `{"cmd":"…", …fields}` — exact same command set as the old `/api/command` (§3.4) | generic success: `{"ok":true,"autoFaceIndex":n,"autoFaceId":"…"?}` (`autoFaceId` only when a saved face is in range). `reboot`, `subscribe`, and `log_subscribe` reply `{"ok":true}` only. Commands with their own replies are unchanged. `apply_saved_face` is §3.4 |
| 0x02 | `GET_STATUS` | `{}` or `{"lite":true}` | old `/api/status` JSON (full, with top-level `uuid`) or the `renderer`+`power` subset when `lite` |
| 0x03 | `GET_POWER` | — | old `/api/power` JSON |
| 0x04 | `GET_SCROLL_META` | — | scroll source/timeline metadata plus the current cursor, active/pause flags, `scrollLoop`, and the text/view geometry `bitmapWidth`, `virtualWidth`, `viewportX` |
| 0x05 | `GET_PREVIEW_SYNC` | — | lightweight actually-presented frame telemetry (also pushed as event 0x90; the pull form exists for reconnect anchoring and BLE clients that disable notifications) |
| 0x06 | `PING` | — | `{"ok":true,"uptimeMs":n}` |

`GET_SCROLL_META` includes `firmwareScrollUserPaused`,
`firmwareScrollSystemPaused`, and `scrollLoop` in addition to the historical
scroll-meta fields. Its `frameIndex` is the current firmware cursor sampled
atomically with those flags; clients that need the last frame physically latched
by the LEDs use `GET_PREVIEW_SYNC` after restoring/rasterizing the source text.

`GET_PREVIEW_SYNC` includes `scrollAdvanceSeq`, `presentedAtUs`, and
`sampledAtUs`. `scrollAdvanceSeq` is a boot-lifetime unsigned 32-bit sequence
that advances only when an automatic `scroll_tick` context reaches a successful
LED latch. Compute its delta with modulo-2^32 unsigned subtraction after checking
the timeline identity; unlike the ring frame index, it still counts multiple
complete wraps between samples. `presentedAtUs` and `sampledAtUs` are unsigned
64-bit microseconds from the same ESP monotonic boot clock, so
`sampledAtUs - presentedAtUs` is the age of the presented position when the
reply was assembled. `presentedSeq` still counts every valid presentation,
including starts, seeks, and manual frames, and must not be used as a scroll
advance count. The active/pause flags and `scrollLoop` are freshly sampled
control state; presentation identity and timing remain tied to the last
successful LED latch.

`GET_STATUS.version` is a runtime state-change counter, not the protocol version.
Use `CMD get_info`'s `proto` (or BLE INFO's `proto`) for the protocol version.
Lite status replies and `EV_STATUS` omit full-snapshot fields; clients merge them
into the current connection's snapshot rather than clearing omitted fields.

The `GET_STATUS.renderer` object and `GET_PREVIEW_SYNC` also expose the current
`outputMode` (`control`, `text`, `lipSync`, `performance`, or `video`),
`outputStreamID`, and `outputPositionMs`. Unlike `lastReason`, this ownership
metadata survives brightness/colour changes and link loss. Native face/mode
takeovers and firmware scrolling replace it, so a reconnecting app must read
the board before restoring local playback. The fields are optional for clients
supporting older firmware and reset when the board restarts.

Phone-driven streams attach `<reason>:<UUID>:<positionMs>` to `SET_FRAME`:
`lipsync`, `live_preset`, and `video` are the supported reason prefixes. The
position is the media offset of that frame (zero for microphone input), not a
clock that advances while the phone is disconnected. The phone retains the
same UUID when restoring that stream and only resumes matching local material.
The board does not store audio or video files. Legacy unqualified frame reasons
remain supported, but cannot identify the original media across clients.

### 3.2 Frames (binary payloads)

| type | name | request payload | reply |
|---|---|---|---|
| 0x10 | `SET_FRAME` | `u8 playback` (0 idle, 1 paused, 2 scroll, 3 auto) · `u8 reasonLen` · `reason[reasonLen]` · `47 B packed frame` | `{"ok":true}` |
| 0x11 | `GET_FRAME` | — | `47 B` current frame (binary) |

Packed frame: 47 bytes = 370 bits, logical LED index, LSB-first per byte, tail bits
zero (validated exactly as `validatePackedFrame`). Reasons prefixed `custom_` /
`parts_` / `debug_` force mode→manual (not persisted), unchanged from HTTP.

### 3.3 Blob upload / download (chunked, acked)

Used for **scroll frame sets** and **saved-faces JSON**.

| type | name | request payload | reply |
|---|---|---|---|
| 0x20 | `BLOB_BEGIN` | JSON `{"kind":"scroll_bitmap"|"faces","totalBytes":n, …meta}` — scroll_bitmap meta: see §7.1; `faces` meta additionally accepts `{expectedGen?,expectedBootId?}` (§10) | `{"ok":true,"chunkMax":<bytes>,"offset":<resume offset>}` |
| 0x21 | `BLOB_CHUNK` | `u32 offset LE` · bytes | `{"ok":true,"offset":<next>}` |
| 0x22 | `BLOB_END` | JSON `{"start":bool}` (scroll_bitmap) / `{}` (faces) | scroll_bitmap: §7.1; faces: `{"ok":true,"v":n,"bytes":n,"gen":n}` after validate + atomic write + install of that in-memory document (§10) |
| 0x23 | `BLOB_ABORT` | — | `{"ok":true}` |
| 0x24 | `GET_FACES` | `{"offset":n,"gen"?:n}` | `u32 gen LE` · expanded saved-face JSON bytes from `offset`, MORE flag set while more remain; last message has MORE=0 |

`BLOB_BEGIN`'s reply `offset` is always 0 — it never resumes a prior session (a
fresh upload always starts at offset 0). `GET_FACES` replies are prefixed with the
current `saved_faces.json` generation counter; if the request includes `gen` and it
no longer matches (the file changed mid-transfer), the board replies `0xFF ERR`
with `code:409` instead of a data frame, so a multi-chunk download never silently
splices together two different documents.

Limits: ≤ 3072 scroll frames, stored `sourceText` ≤ 4096 UTF-8 bytes,
≤ 128 faces, and saved-face JSON ≤ 256 KiB. The complete `CMD` or `BLOB_BEGIN`
metadata must also fit the 4096-byte payload limit. Thus a text string at the
storage limit cannot necessarily be sent: for example, the
`{"cmd":"start_scroll","sourceText":"…","intervalMs":100}` wrapper leaves
4041 bytes for unescaped text, and additional fields or JSON escapes reduce that
space. `face_reorder` likewise must fit as a complete JSON request, even for a
library within the face-count limit.
`chunkMax` is 4032 B on TCP, `min(2048, 8·(MTU−3))` on BLE.
A second `BLOB_BEGIN{"kind":"scroll_bitmap"}` from another client while one scroll upload
is already in progress is rejected with `0xFF ERR code:409`.
Scroll uploads stage their bytes separately from the active text.
`BLOB_END` publishes under one scroll lock: a failed validation replies
`ERR 500 "failed to store scroll bitmap"` and leaves the previous text's width,
bitmap bytes, view, meta, index, generation, and pause flags untouched. On success the
staged bitmap is copied into the live bitmap buffer and width, view, frame count,
meta, index 0, the generation bump, and the group-timing exit apply together. Abort or
disconnection before END leaves the previous text intact. The kind `scroll` (packed
47-byte frames, `append`) does not exist: `BLOB_BEGIN` with it replies `ERR 400
"unknown blob kind"`.

### 3.4 `CMD` command set

`set_color{hex}`, `set_brightness{raw}`, `set_mode{mode}`, `set_auto_interval{ms}`,
`set_scroll_interval{intervalMs|fps}`, `start_scroll{intervalMs|fps,sourceText?,loop?}`
(here and in `scroll_bitmap` `BLOB_BEGIN` meta, an explicit `intervalMs` wins; `fps` alone
sets the interval to `round(1000/fps)`, and only a request with neither keeps the
current interval — clients should send both),
`scroll_step{direction}`, `scroll_seek{frameIndex,viewportX?,hold?}`, `set_scroll_loop{loop}`,
`pause_scroll`, `resume_scroll`, `stop_scroll{restoreAuto?,clear?}`,
`pause`, `resume` (these set `paused` / `playback` for auto-face cycling and
do not pause firmware scroll — use `pause_scroll` / `resume_scroll` to pause
and resume scroll; `resume` also clears an existing firmware-scroll user pause),
`apply_saved_face{index,id?,reason?,playback?,expectedGen?,expectedBootId?}` (`id`, when
non-empty, pins the apply to that saved face and ignores `index` — 404 if the
id is not found; without `id`, behaves as before; `expectedGen`/`expectedBootId`
(v1.3, §10) are validated before any side effect: 409 `faces_conflict` /
`boot_mismatch`, no scroll/mode change). Success is
`{"ok":true,"autoFaceId","autoFaceIndex","frameEncoding":"packed-lsb-first","frameHex"}`:
`autoFaceIndex` is the slot after `index % count`, and `frameHex` is 94
lowercase hex chars of that saved face's packed bytes, not the frame currently
latched on the LEDs. A 404 has no frame. Generic success (commands with no
dedicated reply) is only `{"ok":true,"autoFaceIndex","autoFaceId?"}` —
`autoFaceId` is omitted when no saved face is in range. `reboot`, `subscribe`,
and `log_subscribe` reply `{"ok":true}` only — not that generic
`{ok, autoFaceIndex, autoFaceId?}` document. `SET_FRAME` success is
`{"ok":true}`. Error replies are unchanged. `button{button}`,
`terminate_other_activities{targetMode?}`, `reset_battery_min`, `reset_battery_max`,
`battery_overlay{singleShot?}` — plus new device commands:
`reboot`, `get_info` (fw/build/led backend/heap/psram/name), `set_device_name{name}`,
`set_hint_led{led}`, `wifi_*` (§4).

Compatibility: `proto` stays 1. Generic CMD success and `SET_FRAME` replies were
slimmed. Generic success no longer carries `v`, `cmd`, `color`, `brightness`,
`mode`, `playback`, `paused`, `autoIntervalMs`, `frameBytes`, `frameEncoding`,
`queueCount`, `lastReason`, `lit`, `autoFaceName`, or the scroll snapshot
(`scrollFps`, `uiFps`, `firmwareScrollActive`, `firmwareScrollPaused`,
`firmwareScrollUserPaused`, `firmwareScrollSystemPaused`, `restoreAutoAfterScroll`,
`scrollLoop`, `groupTimed`, `scrollFrameCount`, `scrollFrameIndex`,
`scrollIntervalMs`, `scrollTimelineId`, `scrollUploadComplete`,
`scrollHasSourceText`). `SET_FRAME` no longer carries that status echo or
`queueDepth` (queue depth lives on `GET_STATUS` as `renderer.frameQueueDepth` / `renderer.frameQueueCount`, not `queueDepth`). Clients must only rely on
`ok`, `autoFaceIndex`, and `autoFaceId`. `get_info` cap `apply_face_frame`
advertises that an `apply_saved_face` success reply includes `frameHex`.

**`set_hint_led{led, mirror}`** — draws logical LED `led` (0…369) at half the
board colour on top of whatever frame is showing, lit or not; `-1` clears it.
`mirror` is optional (default `-1`, meaning none); when given as a valid LED
index other than `led` itself, that second LED is also drawn at half colour
the same way, for the left/right-eye mirror mode — `mirror == led` is treated
as no mirror, and `mirror` is ignored (no second LED) whenever `led` is `-1`.
It changes no frame state, only what is latched. The hint belongs to the
client that set it and is cleared when that client disconnects. The app uses
it to mirror an Apple Pencil hovering over the face editor, so it is sent
often: the reply is `{"ok":true,"shown":<bool>}` rather than the status
document, and it does not bump the state version. `shown` is `true` only when
the hint is actually lit after the call. The hint is only ever drawn while the
board's current output is the control output (faces, auto-cycling and the
app's live edits; not a text scroll, lip sync, performance or video): a
`set_hint_led{led}` with `led >= 0` while some other output owns the frame is
accepted (`ok:true`) but declined (`shown:false`) and does not touch the
renderer, and any hint already lit is dropped the moment another output takes
over. It is also dropped if the owning Wi-Fi (TCP) client goes 12 s without
sending any inbound data, even if the connection itself is still open (BLE
clients are unaffected by this timeout; their hint is only cleared on
disconnect). An out-of-range `led` or `mirror` gets `ERR 400`; firmware
without the command answers `ERR 400 unknown command: set_hint_led`. Firmware
that predates `mirror` ignores the field entirely and shows only `led`.

**`scroll_seek{frameIndex,viewportX?,hold?}`** — jumps the loaded scroll timeline to an absolute
frame, clamped to `0…frameCount−1`, and presents it immediately. Without `hold`, a
playing scroll keeps playing from there, holding the new frame for one full interval. A
paused one stays paused. With no active session it latches paused on that frame,
the same as `scroll_step`. `hold:true` (default false) always latches the session
user-paused on that frame, also when it was playing (`playback:"scroll_step"`). The
optional `viewportX` moves this board's view in the virtual screen before the frame is
rendered; it must be `0…virtualWidth−22` of the loaded text, else `ERR 400
"viewportX out of range"` (counted in `commandsRejected`) and nothing changes. The
presented sample carries `source:"scroll_step"`, so clients snap to it instead of
phase-correcting. With no timeline loaded it does nothing, and with `hold:true` it is
`ERR 409 no_timeline` (the `viewportX` range is not checked then).

**`set_scroll_loop{loop}`** — enables or disables looping of the current/next
scroll timeline; default is `true`. It is a RAM-only preference that survives
uploads and `stop_scroll`/`start_scroll` (not persisted across reboot).
`start_scroll` accepts an optional `loop` field that sets it in the same call.
`start_scroll` on an empty timeline (no loaded frames) still replies generic
success (`ok:true`) but does not start playback, and it leaves group-timed
mode. `BLOB_END {"start":true}` in that same empty-timeline case also does not
start: the scroll END reply is still `ok:true` and reports `started:false`.
With loop off, the scroll advances normally but holds on its last frame instead
of wrapping to frame 0: it goes into a paused state (`firmwareScrollPaused:true`,
status `playback:"scroll_paused"`), with the current `scrollLoop` value reported
in status. Calling `resume_scroll` or `resume` while sitting on the last frame
with loop off restarts playback from frame 0.

Legacy `start_scroll` uses elapsed time to advance the logical frame cursor.
If rendering or scheduling misses intervals, it skips expired frames and presents
the newest due frame once per tick, preserving wall-clock phase without a replay
burst. Non-looping playback still latches its final frame and holds paused.
Actual presented FPS remains limited by rendering and scheduling;
`scrollAdvanceSeq` counts successful presentations, not skipped logical steps.

**`set_device_name{name}`** — sets the board's display name. An
empty or omitted `name` clears the override and restores the default
`Rina-XXXX` (last 4 hex of the hardware id). The name is trimmed (ASCII
whitespace), then limited to **27 UTF-8 bytes** (27 ASCII characters, 9
Chinese/Japanese characters, 6 emoji): exactly what the BLE scan response
carries whole, so the broadcast name is never cut. The board rejects a longer
name with `ERR 400` and stores nothing: `name too long (max 27 bytes)`, or
`name is not valid UTF-8` for bad UTF-8 or a control character. Takes effect
immediately — the firmware re-advertises and updates the Bonjour TXT `name`
without a reboot — and is persisted to `runtime_settings.json`. A stored name
over 27 bytes is cut at a character boundary when loaded. Nothing else changes
on rename (uuid, GAP device name, hostname, SSID).

Reply: `{ "ok":true, "name":"<effective>", "customName":<bool>, "persisted":<bool> }`.
`persisted:false` means the name is live over BLE but the flash write failed, so
it will not survive a reboot — surface that rather than reporting plain success.

`get_info` additionally reports `uuid` (the board's identity, §1), `name`
(current name), `defaultName` (`Rina-XXXX`, what clearing the name restores)
and `customName` (whether an override is set). `name`, `defaultName` and
`customName` are display data only; identity comes from `uuid` alone.

### 3.5 Events (board → client, `seq`=0, unsolicited)

| type | name | payload | cadence |
|---|---|---|---|
| 0x90 | `EV_PREVIEW_SYNC` | old `/api/preview_sync` JSON | on every presented-frame change, rate-limited to 10 Hz (TCP) / 4 Hz (BLE) |
| 0x91 | `EV_STATUS` | `GET_STATUS lite` JSON | whenever `stateVersion` changes, ≤ 5 Hz |
| 0x92 | `EV_POWER` | `/api/power` JSON | 1 Hz, or immediately on charging-state change |
| 0x93 | `EV_WIFI` | §4 status JSON | on Wi-Fi state change |
| 0x94 | `EV_LOG` | `{"level":"I","tag":"…","msg":"…"}` | only after `CMD log_subscribe{on:true}`; replaces the debug page's log viewer |
| 0x95 | `EV_WIFI_SCAN` | `{"ok":true,"networks":[{"ssid","rssi","secure":bool}]}` | sent once when an async `wifi_scan` (§4) completes; delivered to the requesting client, or to all connected clients if the requester has since disconnected |

Clients enable/disable event classes with `CMD subscribe{preview:bool,status:bool,power:bool,log:bool}`; defaults: preview+status+power on, log off.

`/api/power` / `EV_POWER` also report the auto-learned battery calibration:
`battCalibMaxV`, `battCalibCutoffV` (span the LUT is normalized to), `battCalibMaxLearned`,
`battCalibCutoffLearned` (whether each was learned vs. still default), and
`batteryAdcSaturated` (true when the last battery ADC reading is at/near the ADC ceiling).

## 4. Wi-Fi provisioning & management (`CMD wifi_*`, normally over BLE)

| cmd | payload | reply |
|---|---|---|
| `wifi_status` | — | `{"ok":true,"mode":"off|ap|sta|sta_or_ap","staConnected":bool,"ssid":"…","ip":"…","rssi":n,"apActive":bool,"apSsid":"RinaChanBoard-80B54EF48E09","apIp":"10.244.142.9","hostname":"rinaboard-80b54ef48e09","tcpPort":5370,"clients":n}` |
| `wifi_scan` | — | async: `{"ok":true,"scanning":true}` immediately on CMD reply type `0x81` (or `0xFF` `code:500` if a scan could not be started); the result (≤ 20 networks, sorted by RSSI) arrives as `EV_WIFI_SCAN` (§3.5) when the scan completes. If a scan is already in progress, replies `{"ok":true,"scanning":true}` and the caller becomes the new requester for the in-flight scan's `EV_WIFI_SCAN`. |
| `wifi_scan_result` | — | `{"ok":true,"scanning":bool,"networks":[…]}` — the last completed scan's results (or empty if none yet), without starting a new scan |
| `wifi_set_credentials` | `{"ssid":"…","password":"…"}` | `{"ok":true}` — stored in NVS namespace `rinawifi` |
| `wifi_clear_credentials` | — | `{"ok":true}` |
| `wifi_set_mode` | `{"mode":"off|ap|sta|sta_or_ap"}` | `{"ok":true}` — persisted; applied immediately |
| `wifi_connect` | — | `{"ok":true}`; result arrives as `EV_WIFI` |
| `wifi_set_ap` | `{"ssid":"…","password":"…"|"","ip":"…"}` (`ip` optional) | `{"ok":true,"apIp":"…"}` — SoftAP name/password and optional private /24 gateway. IP changes require BLE. With `ip` present and both credential fields empty, only the address changes. Omitting `ip` preserves the address and the legacy credential behavior. Defaults: `RinaChanBoard-<ID>` / `rinachan`; an empty password opens the AP during credential edits. |

`wifi_set_credentials`, `wifi_set_hotspot_credentials`, `wifi_set_mode`, and
`wifi_set_ap` failures reply on the CMD reply type (`0x81`) as
`{"ok":false,"error":"…"}` with no `code`, unlike `0xFF` errors.
`wifi_set_ap` may include `apIp` on that failure reply. A scan that cannot
start is `0xFF` with `code:500`. An unknown `wifi_*` command is `0xFF` with
`code:400`.

Flow in the app: BLE connect → `wifi_scan` → `wifi_set_credentials` →
`wifi_set_mode sta_or_ap` → wait `EV_WIFI staConnected` → app switches to TCP via
Bonjour or the reported `ip`. "Hotspot" flow: `wifi_set_mode ap` (or the default) →
app reads `apIp` over BLE, joins the selected board's SoftAP, then connects to that address on TCP port 5370. `apIp` reports the configured address even when the AP is off; `ip` separately reports the router-assigned station address.

On first boot, firmware derives a private gateway from the board ID's final 24 bits and persists it in `rinawifi.apip`. The same production image works on both boards: `80B54EF48E09` defaults to `10.244.142.9`, and `80B54EF74801` to `10.247.72.1`. See `src/ap_address_policy.h` for the reserved-host mapping and DHCP pool selection. Different full IDs with the same 24-bit suffix share a default, so manufacturing should check reported addresses and use the manual override if needed. Valid overrides use canonical RFC1918 IPv4 with last octet 1–254. A changed address restarts the AP to renew client DHCP; BLE remains available. Factory reset restores the derived default.

## 5. Firmware layout after the refactor

```
src/protocol.h/.cpp        one dispatcher: decode frame → handler → encode reply/events
src/transport.h            ITransport (send(bytes), onReceive callback), client registry, event fan-out
src/transport_ble.cpp      NimBLE service/characteristics, MTU slicing/reassembly
src/transport_tcp.cpp      WiFiServer :5370, 2 clients, idle timeout, mDNS
src/wifi_manager.h/.cpp    NVS creds + mode, STA/AP/APSTA state machine, scan, EV_WIFI
(blob sessions live inside protocol.cpp as `BlobSession`, one per client)
```
Removed: `web_api.*`, `data/index.html|app.js|styles.css`, `data/resources/fonts/*`,
`data/resources/loading|pictures`, `scripts/gzip_webui_assets.py`,
`scripts/patch_webserver_timeout.py`, `HTTP_MAX_*` flags, `RINACHAN_AP_ONLY`.
Kept on LittleFS: `resources/saved_faces.json`, `runtime_settings.json`, `battery_calib.json`.
Partition table changes: app0 grows to 4 MB (BLE+Wi-Fi image), LittleFS shrinks to the remainder.

## 6. What moves into the iOS app

- Scroll-text rasterizer (ark12 bitmap font → 22×18 frames), previously in `app.js`; `ark12.json` ships in the app bundle.
- Parts library (`EXPRESSION_PARTS`), LED coordinate map, color presets, default face rendering.
- Preview PLL / speed lock, timeline UI, all editors.

## 7. v1.1 additions — streaming optimisations and the Wi-Fi setup page

### 7.1 `BLOB kind:"scroll_bitmap"` (the scroll text)
The scroll content is the **text bitmap alone**: `W` columns × 18 rows, row-major,
`stride = ceil(W/8)`, no blank run-in or run-out columns. The board keeps the bitmap and
renders each frame on demand from the frame index and its view. Upload size is
`18 × ceil(W/8)` bytes (< 1 KB typical).

- `BLOB_BEGIN` meta: `{"kind":"scroll_bitmap","width":W (1…3049),"rows":18,"totalBytes":18*stride,
  "virtualWidth"?:V,"viewportX"?:X,"intervalMs"|"fps","timelineId","fontId","generatorVersion","sourceText"?}`.
  `stride = ceil(W/8)`. Reply `{ok, chunkMax, offset:0}`. Width outside 1…3049 is `ERR 400
  "scroll_bitmap width out of range"`; `rows` other than 18 and a `totalBytes` other than
  `18*stride` are `ERR 400`. `virtualWidth` V (22…200, the whole stitched screen; default 22)
  and `viewportX` X (0…V−22, this board's left edge in the virtual screen; default 0) are
  optional but only together, else `ERR 400 "scroll_bitmap viewportX/virtualWidth must both be present"`;
  out of range gives `ERR 400` with `"scroll_bitmap virtualWidth out of range"` /
  `"scroll_bitmap viewportX out of range"`. `W + V + 1 > 3072` is `ERR 413 "too many scroll frames"`.
  `W` may be smaller than `V`.
- `BLOB_CHUNK`: raw bitmap bytes, row `y` occupies bytes `[y*stride, (y+1)*stride)`,
  pixel `x` of row `y` = bit `(x & 7)` (LSB-first) of byte `y*stride + (x >> 3)`.
- Position rule, identical on board and client:

      frameCount = W + V + 1                  (frame index f in 0…W+V)
      text column shown at board grid cell x (0…21) = f − V + X + x   (signed; dark when < 0 or ≥ W)

  Frame 0 and frame `W+V` are fully dark; frame `V` shows text column 0 at the left edge of
  the virtual screen. There is no rotation: every board of a group shows frame `f` of the
  same text at the same instant, each through its own `X`. The column is mapped to LEDs through
  the board's LED index map (rows are centred in the 22-column grid).
- `BLOB_END {"start":bool}`: publishes the bitmap (see §3.3) and, when `start` is true,
  starts playback at frame 0. With `start:false`, a session that was playing is latched
  user-paused on frame 0 without presenting a frame (`playback:"scroll_paused"`), so the
  old motion never runs over the new text; the display keeps its last frame until a
  `scroll_seek`, `group_start` or `start_scroll`. A session that was not playing keeps its
  pause flags. Reply: `{"ok":true,"frames":W+V+1,"started":bool,"timelineId","uploadComplete":true,
  "scrollIntervalMs","uiFps","scrollFps","width":W,"virtualWidth":V,"viewportX":X}`.

### 7.2 Incremental saved-face commands (replace whole-document re-uploads)
All operate on `saved_faces.json` on the board (read → modify → validate → atomic write →
hot reload → faces `gen`++), and reply `{ok, v, gen, count}`; errors 400/404/409/413/500.
Names in rename/upsert requests must be 1–64 UTF-8 bytes.
Edits that would exceed the 256 KiB serialized document limit fail before replacing
the current file. A partial write never replaces the previous valid file.
| cmd | payload | rule |
|---|---|---|
| `face_rename` | `{id, name}` | name ≤ 64 UTF-8 bytes; 400 for `type:"default"` |
| `face_reorder` | `{ids:[…]}` | must list every face exactly once; assigns `order` 1…n |
| `face_delete` | `{id}` | 400 for `type:"default"` or when it would remove the last default |
| `face_upsert` | `{face:{id?, name, type:"custom"|"parts", frameHex (94 hex) or frameBytes[47], call?, expect?:{name, frameHex or frameBytes}}}` | new id → appended with `order = max+1`, `savedAt` set; existing id → frame/name/call/type replaced, `updatedAt` set; defaults cannot be overwritten; when `expect` is given on an existing id, the write is rejected 409 unless the face's current stored name and frame still match `expect` (optimistic concurrency for two clients editing the same face) |
| `faces_clear_user` | — | deletes every non-default face |

`face_upsert` additionally replies with `face`: the written record as stored (after the
board's parts/custom canonicalization), in the same expanded form as a `GET_FACES` entry,
so it always has `frameBytes`. A client whose shown library has generation `g` may apply
this record in place of a readback when the reply's `gen` is exactly `g+1` on the same
`bootId`; any other `gen`, or a reply without `face` (older firmware), means another
write may have happened, so read the library back.
`GET_FACES` (with `gen`) remains the bulk download; `BLOB kind:"faces"` remains for import.


#### Board-owned storage and display-safe transfer (2026-10-15)

`get_info.caps` advertises `faces_parts_v4`, `faces_conditional_v1`,
`faces_snapshot_v1`, and `faces_conditional_read_v1`. Unknown capability tokens
must be ignored. `GET_STATUS` also reports `bootId` and `facesGeneration`.

With `faces_conditional_v1`, every incremental mutation accepts the optional pair
`expectedBootId` (string) and `expectedGen` (uint32). Both must be supplied together;
a stale pair returns 409 before any write. `face_upsert` also accepts
`createOnly:true`, requiring a stable client-supplied ID and returning 409 if that
ID already exists. Existing content-based `face.expect` remains available.
`BLOB_BEGIN kind:"faces"` accepts the same version pair; it is checked at both
BEGIN and END, so a different writer cannot be silently overwritten during an
upload. Legacy requests without guards retain unconditional semantics.

A parts face may omit pixel fields only with
`partsCatalog:"rina_expression_parts_370_runtime_v4"`, `partsVersion:4`, and
`call:{leye,reye,mouth,cheek}` containing valid stable IDs. The firmware resolves
these from its generated read-only catalog. Full bitmaps remain accepted. A
full bitmap with parts metadata is compacted only when its recomposed pixels
match exactly; otherwise its bitmap is preserved as a custom face. Unknown
ID-only catalogs/parts are rejected. Custom pixels remain 47 bytes, LSB-first,
with the final six unused bits zero.

The canonical LittleFS file may contain references, but ordinary `GET_FACES`
always returns complete expanded `frameBytes` for compatibility. All pages for
a generation come from one shared immutable PSRAM snapshot, at most 256 KiB;
subsequent pages do not reopen flash. A changed requested `gen` returns 409.
New readers may send `{offset:0,gen:G,bootId:B,ifUnchanged:true}`. When both boot
ID and generation match, the reply is exactly the four-byte generation prefix,
MORE=0; only a client holding the matching verified document may reuse it.
Otherwise a different generation returns 409, or a different boot ID causes a
normal complete read. Do not interpret an empty page as a cache hit without
having made the conditional request.

The App holds only a bounded read cache, coalesces concurrent reads, and clears
formal list visibility on disconnect. Saving prepares a complete runtime table
before the atomic file replacement and publishes it only after success. Reading,
receiving a blob, and publishing the library never submit a display frame. The
current framebuffer is retained; firmware auto switching and GPIO/serial actions
continue to use the materialized runtime table. Flash operations remain mutually
exclusive with RMT transmission; a commit may delay a refresh, not interleave its
flash operation with LED output.

### 7.3 Wi-Fi setup page (the only web UI left)
A ~10 KB single page embedded in flash (PROGMEM, no LittleFS assets), served on
`http://<board-ip>/` (port 80) whenever Wi-Fi is up; in hotspot mode the captive DNS maps
`rina.io` to the board so `http://rina.io/` works. It exists so a phone or laptop without
the app can put the board on a network. It exposes only:
`GET /api/wifi/status`, `POST /api/wifi/scan` (starts an async scan → `{scanning:true}`),
`GET /api/wifi/scan` (last result), `POST /api/wifi/credentials {ssid,password}` (stores
them, sets mode `sta_or_ap`, connects), `POST /api/wifi/mode {mode}`,
`POST /api/wifi/ap {ssid,password}`. Nothing else (no frames, faces or commands) is
reachable over HTTP. All handlers run in `loop()` and delegate to the Wi-Fi manager.

## 8. v1.2 — iPhone Personal Hotspot profile (auto-connect when no Wi-Fi is around)

The board keeps **two** station credential sets in NVS: `home` (router) and `hotspot`
(the phone's Personal Hotspot). Whenever it needs a station link it runs a scan and joins
the first configured network that is visible, preferring `home`; if neither is visible it
falls back to its own SoftAP (`sta_or_ap`) and re-scans every 60 s. This lets the board
follow the phone anywhere: at home it uses the router, outdoors it joins the phone.

iOS cannot read the Personal Hotspot password, and the hotspot name is only available as
the device name, so the app pre-fills the name, asks for the password once, stores it in
the Keychain, and provisions the board over BLE.

| cmd | payload | reply |
|---|---|---|
| `wifi_set_hotspot_credentials` | `{ssid, password}` | `{ok}` — stored under NVS keys `hssid`/`hpass`. Failure is a CMD reply (`0x81`) `{"ok":false,"error":"…"}` with no `code` (§4), not `0xFF`. |
| `wifi_clear_hotspot_credentials` | — | `{ok}` |
| `wifi_status` | — | gains `homeSsid`, `hotspotSsid` (names only, never passwords), `activeProfile: "home"|"hotspot"|"none"`, `scanPending: bool` |

Selection algorithm (`wifi_manager`): on every STA attempt → async scan (≤3 s) → if
`homeSsid` visible join it; else if `hotspotSsid` visible join it; else (mode `sta_or_ap`)
keep/raise the SoftAP and retry the scan every `WIFI_STA_RETRY_MS`. A profile that fails
to associate 3 times in a row is skipped for one retry cycle. `EV_WIFI` is pushed on every
transition and carries `activeProfile` and the station `ip`.

App flow ("iPhone 热点" section of the Connection tab): user turns on Personal Hotspot →
app (connected over BLE) sends `wifi_set_hotspot_credentials` + `wifi_set_mode sta_or_ap` +
`wifi_connect` → waits for `EV_WIFI staConnected && activeProfile=="hotspot"` → opens TCP
to the reported `ip` (the phone is the hotspot gateway, so the board is directly reachable;
Bonjour also works on the hotspot interface) and remembers `hotspot-tcp` as the preferred
transport for that board.

## 9. v1.2 additions — board groups (identify, stitched text, synchronized start)

All-additive; old firmware answers `ERR 400 unknown command` and `get_info` has no
`caps`/`bootId`. The app must check `get_info.caps` before using any of this and must
never silently fall back while claiming "synchronized". See docs/BOARD_GROUP_SPEC.md §1
for the full spec this section summarizes.

### 9.1 `get_info` additions
`uuid`: the board identity (§1), lowercase hyphenated UUIDv5.
`bootId`: 8 lowercase hex chars from `esp_random()`, generated once at boot/wake (changes
on every boot). `caps`: `["identify","clock_sample","scroll_view","group_start","group_60fps","apply_face_frame","faces_gen","group_timeline"]`.
`scroll_view` means the board renders scroll frames from the text bitmap with the §7.1 rule and
accepts `viewportX` on `scroll_seek` and `group_start` and `hold` on `scroll_seek`.
`group_60fps` and `apply_face_frame` are optional. `apply_face_frame` means an
`apply_saved_face` success reply includes `frameHex`. `faces_gen` and `group_timeline`
are v1.3 (§10), also optional. An unknown cap string stays
in the list; clients must not drop the other caps because of it.

### 9.2 `CMD identify{number, ttlMs}`
`number` 1…9, `ttlMs` 0…30000 (default 5000, `0` cancels; out-of-range → `ERR 400`). Draws a
render overlay — black background + one large digit (5×7 font ×2, top-left logical (6,2) in
the 22×18 grid, board colour, cells outside the board's valid range skipped) — through the
existing single render path only. Touches no frame/scroll/face/mode state, no flash write, no
`stateVersion` bump; scroll time keeps advancing underneath. Self-expires
(`esp_timer_get_time() + ttlMs*1000`) independent of any client connection; a new call re-arms
it. Priority identify > `set_hint_led` hint > button-animation overlay > content; presented
samples while shown have `rateEligible:false`. Reply: `{"ok":true,"shown":bool,"number":n,"ttlMs":t}`.

### 9.3 `CMD clock_sample{}`
Reply `{"ok":true,"rxUs":u64,"txUs":u64,"bootId":"…"}`, both `esp_timer_get_time()` (rxUs as
early as possible on dispatch, txUs just before serializing). Never rate-limited/coalesced.

### 9.4 `BLOB kind:"scroll_bitmap"` view fields
`virtualWidth` V and `viewportX` X (§7.1) give the board its view into the stitched screen;
the END reply echoes `"width":W,"virtualWidth":V,"viewportX":X`. `scroll_seek` and
`group_start` may change `viewportX` afterwards without a new upload, and `get_scroll_meta`
reports `bitmapWidth`, `virtualWidth`, `viewportX`.

### 9.5 `CMD group_start{atUs, bootId, intervalMs, startFrame?, loop?, viewportX?, timelineId?}`
`atUs` (u64): this board's `esp_timer_get_time()` at which frame `startFrame` (default 0)
latches; `bootId` must match the board's current `bootId` else `ERR 409 boot_mismatch`.
`intervalMs` 17…2000 (20…2000 on firmware without cap `group_60fps`), `loop` default true. The
optional `viewportX` (0…virtualWidth−22 of the loaded text, else `ERR 400 "viewportX out of range"`)
moves this board's view first; a changed view is presented even when the frame is unchanged. Requires a loaded scroll timeline, else
`ERR 409 no_timeline`. Optional `timelineId` (v1.3, §10): if present and it does not match
the board's currently loaded `scrollTimelineId`, the request is rejected with
`ERR 409 timeline_mismatch` before anything is touched, so a leader's stale command can never
start the wrong scroll on a follower that already replaced its timeline. Enters **group-timed playback**: cursor from absolute time only —
`elapsed = now − atUs`; `elapsed < 0` → hold `startFrame`; else
`n = startFrame + floor(elapsed / (intervalMs*1000))`, `frame = n mod frameCount` (loop) or
`min(n, frameCount−1)` + the existing paused-on-last-frame hold (no loop). No per-tick
accumulation, no drift rebase; a late tick jumps straight to the right frame. A second
`group_start` on the same timeline while already group-timed **re-anchors**: replaces
`(atUs, startFrame, intervalMs, loop)` atomically, no restart flash. Leaves group-timed mode
(back to legacy local timing) on `start_scroll`, `pause_scroll`, `stop_scroll`, `scroll_seek`,
`scroll_step`, `set_scroll_interval`, a new scroll upload, a button, or any other output
takeover — **except** the brightness buttons (`B4`/`B5`, `CMD button`), which do not affect
scroll timing and so never exit group-timed mode, matching the physical gpio buttons (which
already never call the group-timed exit for any button). Every other button (`B1`…`B3`,
`B6`, `B3B1`, `B3B2`) still ends group-timed mode even if that button does not itself
stop/replace the scroll. On that exit the stored `scrollIntervalMs` is clamped
to 17…1000 (the legacy tick range) so status and the local tick agree;
`group_start` itself still accepts and stores 17…2000 while group-timed.
`GET_SCROLL_META`, status `renderer`, and `GET_PREVIEW_SYNC` all gain
`"groupTimed":bool`. Reply: `{"ok":true,"nowUs":u64,"frameCount":n}`.

## 10. v1.3 additions — multi-client preconditions

Two clients can hold the same board open at once (e.g. two phones, or a phone and a
group leader). Every mutation below now validates its *base* content/target/generation
before touching anything, so a request built against state that went stale underneath it
between two clients is rejected instead of silently executing against content it never saw.
`caps` gains `"faces_gen"` and `"group_timeline"` (§9.1) so the app can detect firmware
that understands this section.

**Faces full-replace upload (`BLOB_BEGIN{"kind":"faces"}`).** The BEGIN meta accepts optional
`expectedGen` (u32) and `expectedBootId` (string). If `expectedGen` is present,
`expectedBootId` must equal the board's current `bootId` else `ERR 409 boot_mismatch`, and
`expectedGen` must equal the current `saved_faces.json` generation counter else
`ERR 409 faces_conflict` — checked before any buffer is allocated. Independent of whether the
client sent `expectedGen`, the board remembers the generation in effect at BEGIN; if the
`saved_faces.json` generation counter has changed by the time this upload reaches `BLOB_END`
— from any write that commits in between, including `face_rename`/`face_reorder`/
`face_delete`/`face_upsert`/`faces_clear_user` or a competing faces upload, on this connection
or another — END is rejected with `ERR 409 faces_conflict`: no file write, generation counter
unchanged, blob session reset. A successful `BLOB_END` reply carries `"gen":<new generation>`
alongside the existing `v`/`bytes` fields.

**`apply_saved_face{index|id,reason?,playback?,expectedGen?,expectedBootId?}`.** Accepts the
same optional `expectedGen`/`expectedBootId` precondition as faces BLOB_BEGIN, checked first.
A new optional `id` (string) resolves to whichever index currently holds that saved face
(searched live, so a concurrent `face_reorder`/`face_delete` is reflected); unknown `id` →
`ERR 404 face_not_found`. Without `id`, the legacy `index` behaviour (including modulo wrap)
is unchanged. Every validation (`expectedGen`/`expectedBootId`, `id` lookup) runs before any
side effect — a rejected request never stops the current scroll, never changes `mode`, and
never calls into the saved-face apply path, unlike pre-v1.3 firmware which stopped/mode-
switched unconditionally before even reading `index`.

**Status.** `GET_STATUS`'s `renderer` object (both `lite` and full) gains
`"facesGen":<u32>` — the same counter `GET_FACES`/faces `BLOB_END` use, so a client can tell
whether its last-known faces content is still current without a full re-download. It changes
whenever any face write commits, and rides the existing `EV_STATUS` push (no separate event).

**`group_start`** gains optional `timelineId` (§9.5): if present and it does not match the
board's currently loaded scroll timeline, the request is rejected with
`ERR 409 timeline_mismatch` before the schedule is touched.

**TCP transport.** The board's TCP send path no longer blocks `serviceProtocol()` retrying an
unwritable socket; each connection has a small bounded send queue instead. A reply/data frame
that cannot be fully written and queued closes the connection (a bounded resource must fail
explicitly, and a half-written frame can never be left in the stream); a preview/status event
that cannot be queued at all is simply dropped, leaving the byte stream intact. Refused
connections (no free slot, no send-queue buffer, or the client registry is full) are logged
on the board's serial log with a reason.
