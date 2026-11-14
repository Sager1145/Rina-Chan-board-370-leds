# RinaChan firmware serial log contract (v1)

Logging only. No protocol, reply or behaviour change. Source of truth for the
format is `src/serial_log.h`; `test/host/log_contract_test.py` guards it.

## Line format

    [<millis> ms] [<LEVEL>] [<CAT>] event=<name> key=value key=value ...

* One line per event, body at most 150 chars, `~T` as the last token means the
  line was truncated at 240 bytes.
* Values never contain spaces or `=`; client-supplied strings go through
  `rinaLogToken()` (bytes <= 0x20, `=` and `"` become `_`). Passwords and user
  text are never logged (only `*_len`).
* Default level INFO. Idle INFO budget is 0 lines/minute (manual mode, app
  connected and polling). Polled commands are DEBUG, per-frame work is TRACE or
  rate limited to 1 line/s with `suppressed=`.
* Change the level at runtime: `log level debug|trace|info|warn|error`.

## Vocabulary

| key | meaning |
|---|---|
| `client=<ble\|tcp>#<slot>` | RinaLink client (carrier + protocol slot). Other sources: `serial`, `gpio`, `web`, `board`. |
| `conn=<n>` | connection serial number (connect, disconnect lines) |
| `origin=<token>` | who caused a side effect: `ble#1:set_mode`, `tcp#0:set_frame`, `ble#1:button:B2`, `gpio:B2:rep`, `serial:btn`, `boot`, `auto_timer`, `scroll_end`, `restore_timer`, `overlay_expiry`, `disconnect:<client>`, `loop` |
| `res=ok\|fail\|err\|noreply` | reply result (ok / JSON ok=false / ERR frame / handler returned silently) |
| `code=`, `err=` | ERR code and sanitized text |
| `us=` | handling time in microseconds |
| `from=X to=Y`, `a=x->y` | transitions |
| `idx=i/n` | frame position (faces: one-based `idx=n/count`) |
| `at_us`, `lead_ms` | group start time in the board esp_timer clock, and (at_us - now)/1000 |

## Categories

SYS, LOG, PROTO, STREAM, BLOB, GROUP, SCROLL, OUTPUT, MODE, AUTO, FACE, LED,
BUTTON, STORE, BLE, TCP, WIFI, ADC, CONSOLE.

## Events (with an example)

### SYS / LOG

    [  412 ms] [INFO] [SYS] event=boot fw=rinalink-2.0.0 build=a1b2c3d4 built=Nov_13_2026_10:11:12 idf=v5.5.1 reset=poweron rst_code=1 board=80B54EF48E09 boot_id=pending replay=0
    [  412 ms] [INFO] [SYS] event=boot_mem heap=221044 heap_min=221044 int_blk=110580 psram=8388608 psram_free=8100000 flash=16777216 cpu_mhz=240 rev=2
    [ 2210 ms] [INFO] [SYS] event=boot stage=ready boot_id=a91c33e0 faces=12 mode=auto ivl=3000 bri=60 fs=1 sync=1 render_task=1 level=INFO boot_ms=1998 heap=190000
    [ 2210 ms] [INFO] [SYS] event=scroll_buffer ok=1 bytes=1048576 where=psram text_buf=1
    [ 9000 ms] [WARN] [LOG] event=dropped port=usb lines=4 bytes=520 detached=0
    [ 9100 ms] [INFO] [LOG] event=usb_attached missed=12  (boot lines are replayed with replay=1; replay only on first attach or after loss, at most every 5 s)
    [ 9300 ms] [INFO] [LOG] event=mark text=step_3_group_start
    [ 9400 ms] [WARN] [LOG] event=config on=1->1 level=INFO->DEBUG origin=serial
    [ 9500 ms] [INFO] [LOG] event=state mode=manual out=text stream=- playback=scroll paused=0 owner=ble#0 scroll=1 up=0 sp=0 grp=1 idx=14/120 ivl=80 auto_ivl=3000 face=3/12 bri=60 color=#f971d4
    [ 9500 ms] [INFO] [LOG] event=state_link clients=ble#0,tcp#2 conns=5 stream=- fps=0 level=DEBUG on=1 drop_usb=0 drop_uart0=0 heap=190000 up_ms=9500
    [ 9600 ms] [INFO] [CONSOLE] event=cmd cmd=bright arg=80 res=ok from=60 to=80

### PROTO (requests, lifecycle)

    [10000 ms] [INFO] [PROTO] event=client_connect client=ble#0 conn=3 clients=1
    [10010 ms] [INFO] [PROTO] event=subscribe client=ble#0 preview=1 status=1 power=1 log=0
    [10100 ms] [DEBUG] [PROTO] event=cmd_rx client=ble#0 seq=7 cmd=group_start bytes=96
    [10102 ms] [INFO] [PROTO] event=cmd client=ble#0 seq=7 cmd=group_start res=ok us=1800 err=- vk=- val=-
    [10200 ms] [WARN] [PROTO] event=cmd client=tcp#2 seq=9 cmd=group_start res=fail us=900 err=boot_mismatch vk=- val=-
    [10300 ms] [WARN] [PROTO] event=reply client=tcp#2 seq=12 type=set_frame cmd=- res=err code=400 err=invalid_frame xoff=-1 suppressed=14
    [10400 ms] [WARN] [PROTO] event=cmd client=ble#0 seq=3 cmd=x res=noreply us=40
    [10500 ms] [TRACE] [PROTO] event=reply client=ble#0 type=get_status seq=4 res=ok us=900
    [10600 ms] [INFO] [PROTO] event=start_scroll client=ble#0 ivl=80 fps=12 started=1
    [10700 ms] [WARN] [PROTO] event=send_failed client=tcp#2 type=0x81 seq=5 bytes=64 action=disconnect
    [10800 ms] [WARN] [PROTO] event=client_reject carrier=ble reason=no_slot clients=3
    [20000 ms] [INFO] [PROTO] event=client_disconnect client=ble#0 conn=3 reason=ble dur_ms=10000 scroll_owner=0 scan_req=0 clients=1
    [20010 ms] [WARN] [PROTO] event=reboot_scheduled client=tcp#2 in_ms=200

### STREAM / OUTPUT

    [11000 ms] [INFO] [STREAM] event=start client=tcp#2 kind=video stream=1a2b3c4d playback=idle prev_out=control prev_owner=ble#0
    [11000 ms] [INFO] [OUTPUT] event=owner from=ble#0 to=tcp#2 origin=tcp#2:set_frame
    [11000 ms] [INFO] [OUTPUT] event=change from=control to=video from_stream=- stream=1a2b3c4d origin=tcp#2:set_frame sup=0
    [12000 ms] [INFO] [STREAM] event=stats client=tcp#2 kind=video fps=30 frames=30 drop=+0 rej=+0 q=0 pos_ms=1000
    [14500 ms] [INFO] [STREAM] event=stop client=tcp#2 kind=video frames=90 dur_ms=3000 avg_fps=30 drop=0 rej=0 reason=idle

### BLOB

    [13000 ms] [INFO] [BLOB] event=begin client=ble#0 kind=scroll total=47000 frames=1000 append=0 tl=ab12 ivl=80 chunk=244
    [13010 ms] [TRACE] [BLOB] event=chunk client=ble#0 off=976 len=244 at=976/47000
    [13500 ms] [INFO] [BLOB] event=end client=ble#0 kind=scroll frames=1000 append=0 tl=ab12 start=1 started=1 ivl=80 pu=0->0 ps=0->0 grp=0->0 crc=-
    [13600 ms] [INFO] [BLOB] event=abort client=ble#0 kind=scroll at=976/47000 was_owner=1 reason=client
    [13700 ms] [WARN] [BLOB] event=expired client=tcp#2 kind=scroll reason=superseded at=0/47000 gen=3->4
    [13800 ms] [WARN] [BLOB] event=busy client=tcp#2 kind=scroll owner=ble#0
    [13900 ms] [DEBUG] [BLOB] event=owner_release from=0

### GROUP / SCROLL

    [15000 ms] [INFO] [GROUP] event=start reanchor=0 at_us=15123456 lead_ms=250 start=0 idx=0/1000 held=1 ivl=80 loop=1 tl=ab12 origin=ble#0:group_start
    [15010 ms] [WARN] [GROUP] event=start_rejected client=ble#0 reason=no_timeline got_boot=- ivl=80 start=0 frames=0
    [15020 ms] [INFO] [GROUP] event=identify client=ble#0 number=2 ttl_ms=5000
    [15030 ms] [DEBUG] [GROUP] event=clock_sample client=ble#0 seq=9 rx_us=1000 tx_us=1010
    [16000 ms] [INFO] [GROUP] event=exit reason=pause idx=14/1000 ivl=80 origin=ble#0:pause_scroll
    [16000 ms] [INFO] [SCROLL] event=pause origin=ble#0:pause_scroll req=1 user=0->1 sys=0->0 eff=0->1 idx=14/1000 grp=0 grp_exit=1
    [16100 ms] [INFO] [SCROLL] event=stop stopped=1 cleared=1 restoreAuto=0 was_paused=0 was_grp=1 idx=40/1000 tl=ab12 origin=ble#0:stop_scroll
    [16200 ms] [INFO] [SCROLL] event=end_pause grp=0 idx=999/1000 tl=ab12

### MODE / AUTO / FACE / LED / BUTTON

    [17000 ms] [INFO] [MODE] event=change from=auto to=manual origin=ble#0:set_mode persist=1 take_output=1 playback=idle ends_pending_auto=0
    [17010 ms] [INFO] [MODE] event=toggle origin=gpio:B3 target=auto path=direct
    [17020 ms] [INFO] [AUTO] event=interval from=3000 to=5000 req=5000 clamped=0 persist=1 sup=0 origin=ble#0:set_auto_interval
    [17030 ms] [INFO] [AUTO] event=hold reason=scroll ivl=3000 idx=3/12
    [17040 ms] [DEBUG] [AUTO] event=step idx=4/12 id=face_4 ivl=3000 late_ms=2
    [17050 ms] [INFO] [FACE] event=apply idx=4/12 prev=3 req=3 id=face_4 playback=idle origin=gpio:B1
    [17060 ms] [INFO] [LED] event=brightness from=60 to=70 req=70 origin=gpio:B5 suppressed=0
    [17070 ms] [INFO] [LED] event=color from=#f971d4 to=#ff0000 origin=ble#0:set_color sup=0
    [17080 ms] [INFO] [LED] event=overlay_start kind=battery expires_ms=2500 paused_scroll=1 grp=1 origin=gpio:B6
    [17090 ms] [INFO] [LED] event=overlay_end kind=battery reason=expired resumed_scroll=1
    [17100 ms] [INFO] [BUTTON] source=physical id=B2 event=press
    [17110 ms] [INFO] [BUTTON] source=physical id=B2 event=action handled=1 reason=- mode=manual->manual bri=60->60 ivl=3000->3000 face=3->2 scroll=0->0 grp=0->0
    [17400 ms] [INFO] [BUTTON] source=physical id=B2 event=release held_ms=300 repeats=0 combo=0 long=0 bri=80 face=3 ivl=3000

### STORE / FACE library / ADC

    [18000 ms] [INFO] [STORE] event=write path=/resources/saved_faces.json bytes=48210 ok=1 dur_ms=85
    [18000 ms] [INFO] [FACE] event=library_write ok=1 faces=12 bytes=48210 gen=7
    [18010 ms] [DEBUG] [STORE] event=settings_saved mode=auto ivl=3000 custom_name=0
    [18020 ms] [ERROR] [STORE] event=write path=/resources/x.json ok=0 err=commit bytes=10
    [18030 ms] [INFO] [FACE] event=library_loaded count=12 idx=0 startup=1
    [18040 ms] [INFO] [ADC] event=calib_loaded v_min=6.200 v_max=8.400

### BLE / TCP / WIFI

    [19000 ms] [INFO] [BLE] event=tx_subscription handle=1 value=1 notify=1
    [19010 ms] [TRACE] [BLE] event=rx_write handle=1 slot=0 bytes=20 accepted=20 free_before=4096
    [19020 ms] [TRACE] [BLE] event=tx_frame handle=1 slot=0 type=0x81 seq=7 bytes=40 slices=1 mtu=247
    [19030 ms] [WARN] [BLE] event=send_failed slot=0 kind=reply type=0x81 seq=7 sent=0 total=40 mtu=247 action=disconnect
    [19040 ms] [INFO] [BLE] event=disconnect handle=1 slot=0 peer=AA:BB:CC:DD:EE:FF reason=531 hci=0x213 hci_name=remote_user_term initiator=remote registered=1 readvertise=1
    [19050 ms] [INFO] [TCP] event=connect slot=2 tcp_idx=0 peer=192.168.4.2:51234
    [19060 ms] [INFO] [TCP] event=disconnect slot=2 reason=peer_closed last_rx_ago_ms=40
    [19070 ms] [INFO] [TCP] event=disconnect slot=2 reason=idle_timeout idle_ms=60000 limit_ms=60000
    [19080 ms] [WARN] [TCP] event=connect_rejected reason=no_tcp_slot
    [19090 ms] [INFO] [WIFI] event=scan_start reason=request
    [19100 ms] [INFO] [WIFI] event=scan_done stage=cache_ready count=7 elapsed_ms=2100

## Console commands

    log on|off | log level <lvl> | log mark <w1> [w2..w4] | log state | log boot

`log mark` always prints (forced); bracket each test step with it. `log state`
prints `event=state` and `event=state_link`; both use the console reserve and
still arrive during a TRACE flood. `log boot` reprints the boot summary.

## Not implemented in this pass

See the build report. In short: WIFI link/join/credential lines, WEB lines,
BLE link_stats/reply_dropped, TCP link_stats, several SCROLL detail lines
(step/seek/interval/replace/append), group `go` latch, `faces_*` PROTO lines,
`wifi_scan_*` requester lines, and the optional blob CRC are not yet logged.

## Rate limits and resulting values (repair round)

- `boot_id` is the protocol `bootId`, so it can be compared with `group_start`/`clock_sample` values. The logger never generates it: the early `event=boot` line (and `log boot` replay before any client asked) prints `boot_id=pending`; `stage=ready` (after the radios are up) resolves and prints it, and later replays show the real value. `fs=` in `stage=ready` reflects the real LittleFS mount result.
- Slider commands (`set_brightness`, `set_color`, `set_auto_interval`, `set_scroll_interval`, `scroll_seek`): `cmd_rx` is DEBUG; the OK result is at most one INFO line per second with `err=-`, `vk=` (value key: `bri`, `color`, `ivl`) and `val=` (the board value after the command) and `sup=` (suppressed results). A pending suppressed result is flushed within 1 s, immediately when a different client or command arrives, and before any non-slider `cmd` result, so the final value per client/command is logged in order. All `event=cmd` lines share the layout `... err=<code|-> vk=<key|-> val=<value|->`; `set_mode` and `apply_saved_face` results carry `vk=mode`/`vk=face`. `event=color` (LED) and stream-id-only `OUTPUT event=change` lines are limited to 1/s with `sup=`; mode transitions always log. Brightness change lines are limited to 1/s.
- Held buttons (B1/B2/B4/B5 auto-repeat): `LED overlay_start`, `FACE apply` and brightness lines are DEBUG when the origin ends in `:rep`; the `BUTTON release` INFO line carries the final `bri=`, `face=`, `ivl=`.
- `AUTO event=interval` and `STORE event=write path=/resources/runtime_settings.json` are limited to 1/s with `sup=`; `STORE settings_saved` is DEBUG.
- Two clients alternating SET_FRAME: instead of stop/start/owner per frame, one `[WARN] [STREAM] event=contended a=<client> b=<client> kind=.. switches=N` line per second (a change within 1 s of the previous one counts as contention; the owner label is still updated silently).
