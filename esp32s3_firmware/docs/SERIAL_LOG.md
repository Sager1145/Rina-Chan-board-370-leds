# RinaChan firmware serial log contract (v1)

Logging only. No protocol, reply or behaviour change. Source of truth for the
format is `src/serial_log.h`; `test/host/log_contract_test.py` guards it.

## Line format

    [<millis> ms] [<LEVEL>] [<CAT>] event=<name> key=value key=value ...

* One line per event, body at most 150 chars, `~T` as the last token means the
  line was truncated at 240 bytes (the last three characters are replaced by ` ~T`;
  a line that exactly fits is not marked).
* All logging-only code is compiled out when `ENABLE_SERIAL_DIAGNOSTICS=0`.
* Values never contain spaces or `=`; client-supplied strings go through
  `rinaLogToken()` (bytes <= 0x20, `=` and `"` become `_`). Passwords and user
  text are never logged (only `*_len`). Every client-supplied or free-text value
  (`input`, `playback`, `name`, `arg`, `ssid`, `id`, `err`, frame `reason`, ...; the client-supplied button code in BUTTON action lines and in `origin=` included) passes through
  `rinaLogToken()`; `log_contract_test.py` fails when a text-valued RLOG key is printed
  without it.
* Default level INFO. Idle INFO budget is 0 lines/minute (manual mode, app
  connected and polling). Polled commands are DEBUG, per-frame work is TRACE or
  rate limited to 1 line/s with `suppressed=` / `sup=`. In `auto` mode each face
  step is one INFO line (`AUTO event=step`), limited to 1 line/s when the interval is
  under 1 s.
* Change the level at runtime: `log level debug|trace|info|warn|error`.

## Vocabulary

| key | meaning |
|---|---|
| `client=<ble\|tcp>#<slot>` | RinaLink client (carrier + protocol slot). Other sources: `serial`, `gpio`, `web`, `board`. |
| `conn=<n>` | connection serial number (connect, disconnect lines) |
| `origin=<token>` | who caused a side effect: `ble#1:set_mode`, `tcp#0:set_frame`, `ble#1:button:B2`, `gpio:B2:rep`, `serial:btn`, `boot`, `auto_timer`, `scroll_end`, `restore_timer`, `overlay_expiry`, `disconnect:<client>`, `loop` |
| `res=ok\|fail\|err\|noreply` | reply result (ok / JSON ok=false / ERR frame / handler returned silently) |
| `code=`, `err=` | ERR code and sanitized text: every `err=` value that is not a fixed literal goes through `rinaLogToken()` (firmware messages and client-supplied part or face IDs included), so it stays one token |
| `us=` | handling time in microseconds |
| `from=X to=Y`, `a=x->y` | transitions |
| `idx=i/n` | frame position (faces: one-based `idx=n/count`; every face position in a log line is one-based with the count: `FACE apply`, `AUTO`, `library_loaded`, `LOG state face=n/count`, `BUTTON release face=n/count`, and `BUTTON action face=from>to/count`. Wire values and stored indexes stay zero-based; `req=` in `FACE apply` is the raw requested wire index) |
| `board=`, `uuid=` | `board=` is the 12-hex hardware id (BT MAC; addresses only); `uuid=` is the board's identity (UUIDv5 of that id, docs/CONNECTION_API.md) |
| `at_us`, `lead_ms` | group start time in the board esp_timer clock, and (at_us - now)/1000 |

## Categories

SYS, LOG, PROTO, STREAM, BLOB, GROUP, SCROLL, OUTPUT, MODE, AUTO, FACE, LED,
BUTTON, STORE, BLE, TCP, WIFI, ADC, CONSOLE.

## Events (with an example)

### SYS / LOG

    [  412 ms] [INFO] [SYS] event=boot fw=rinalink-2.0.0 build=a1b2c3d4 built=Nov_13_2026_10:11:12 idf=v5.5.1 reset=poweron rst_code=1 board=80B54EF48E09 uuid=bd22b5ce-6ccd-5be6-9a7f-9afefd322f78 boot_id=pending replay=0
    [  412 ms] [INFO] [SYS] event=boot_mem heap=221044 heap_min=221044 int_blk=110580 psram=8388608 psram_free=8100000 flash=16777216 cpu_mhz=240 rev=2
    [ 2210 ms] [INFO] [SYS] event=boot stage=ready boot_id=pending faces=12 mode=auto ivl=3000 bri=60 fs=1 sync=1 render_task=1 level=INFO boot_ms=1998 heap=190000
    [ 2210 ms] [INFO] [SYS] event=scroll_buffer ok=1 bytes=6876 where=psram text_buf=1
    [ 9000 ms] [WARN] [LOG] event=dropped port=usb lines=4 bytes=520 detached=0
    [ 9100 ms] [INFO] [LOG] event=usb_attached missed=12 replay=1  (boot lines are replayed with replay=1: on the first attach, or after lost lines and at least 5 s after the previous replay)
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
    [10250 ms] [WARN] [PROTO] event=inbound_skip client=tcp#2 bytes=17 total=17  (malformed bytes skipped while looking for a frame header; at most 1 line/s per client)
    [10300 ms] [WARN] [PROTO] event=reply client=tcp#2 seq=12 type=set_frame cmd=- res=err code=400 err=invalid_frame xoff=-1 suppressed=14
    [10400 ms] [WARN] [PROTO] event=cmd client=ble#0 seq=3 cmd=x res=noreply us=40
    [10500 ms] [TRACE] [PROTO] event=reply client=ble#0 type=get_status seq=4 res=ok us=900
    [10600 ms] [INFO] [PROTO] event=start_scroll client=ble#0 ivl=80 fps=12 started=1 frames=120 text_len=24
    [10700 ms] [WARN] [PROTO] event=send_failed client=tcp#2 type=0x81 seq=5 bytes=64 action=disconnect
    [10800 ms] [WARN] [PROTO] event=client_reject carrier=ble reason=no_slot clients=3
    [20000 ms] [INFO] [PROTO] event=client_disconnect client=ble#0 conn=3 reason=remote_user_term dur_ms=10000 scroll_owner=0 scan_req=0 clients=1
    [20010 ms] [WARN] [PROTO] event=reboot_scheduled client=tcp#2 in_ms=200

### STREAM / OUTPUT

    [11000 ms] [INFO] [STREAM] event=start client=tcp#2 kind=video stream=1a2b3c4d playback=idle prev_out=control prev_owner=ble#0
    [11000 ms] [INFO] [OUTPUT] event=owner from=ble#0 to=tcp#2 origin=tcp#2:set_frame
    [11000 ms] [INFO] [OUTPUT] event=change from=control to=video from_stream=- stream=1a2b3c4d origin=tcp#2:set_frame sup=0
    [12000 ms] [INFO] [STREAM] event=stats client=tcp#2 kind=video fps=30 frames=30 drop=+0 rej=+0 q=0 pos_ms=1000
    [14500 ms] [INFO] [STREAM] event=stop client=tcp#2 kind=video frames=90 dur_ms=3000 avg_fps=30 drop=0 rej=0 reason=idle origin=-
    [14600 ms] [INFO] [STREAM] event=stop client=tcp#2 kind=video frames=12 dur_ms=400 avg_fps=30 drop=0 rej=0 reason=takeover origin=button:B2  (a physical or app button that returns the output to control)
    [14600 ms] [INFO] [BUTTON] source=physical id=B2 event=action handled=1 ... stream=active>stopped  (stream=- when no SET_FRAME stream was live)

### BLOB

    [13000 ms] [INFO] [BLOB] event=begin client=ble#0 kind=scroll_bitmap total=6876 frames=3072 tl=ab12 ivl=80 chunk=244
    [13010 ms] [TRACE] [BLOB] event=chunk client=ble#0 off=976 len=244 at=976/6876
    [13500 ms] [INFO] [BLOB] event=end client=ble#0 kind=scroll_bitmap frames=3072 w=3049 vw=22 vx=0 tl=ab12 start=1 started=1 ivl=80 pu=0->0 ps=0->0 grp=0->0 size_ok=1
    [13600 ms] [INFO] [BLOB] event=abort client=ble#0 kind=scroll_bitmap at=976/6876 was_owner=1 reason=client
    [13700 ms] [WARN] [BLOB] event=expired client=tcp#2 kind=scroll_bitmap reason=superseded at=0/6876 gen=3->4
    [13800 ms] [WARN] [BLOB] event=busy client=tcp#2 kind=scroll_bitmap owner=ble#0
    [13900 ms] [DEBUG] [BLOB] event=owner_release from=0

### GROUP / SCROLL

    [15000 ms] [INFO] [GROUP] event=start reanchor=0 at_us=15123456 lead_ms=250 start=0 idx=0/1000 held=1 ivl=80 loop=1 vx=0 tl=ab12 origin=ble#0:group_start
    [15010 ms] [WARN] [GROUP] event=start_rejected client=ble#0 reason=no_timeline got_boot=- ivl=80 start=0 frames=0
    [15020 ms] [INFO] [GROUP] event=identify client=ble#0 number=2 ttl_ms=5000
    [15030 ms] [DEBUG] [GROUP] event=clock_sample client=ble#0 seq=9 rx_us=1000 tx_us=1010
    [16000 ms] [INFO] [GROUP] event=exit reason=pause idx=14/1000 ivl=80 origin=ble#0:pause_scroll
    [16050 ms] [INFO] [GROUP] event=exit reason=replace_upload idx=14/1000 ivl=80 pu=0 sp=0 origin=ble#0:blob_end
    [16000 ms] [INFO] [SCROLL] event=pause origin=ble#0:pause_scroll req=1 user=0->1 sys=0->0 eff=0->1 idx=14/1000 grp=0 grp_exit=1
    [16050 ms] [INFO] [SCROLL] event=seek idx=500/1000 vx=22 hold=1
    [16100 ms] [INFO] [SCROLL] event=stop stopped=1 cleared=1 restoreAuto=0 was_paused=0 was_grp=1 idx=40/1000 tl=ab12 origin=ble#0:stop_scroll
    [16200 ms] [INFO] [SCROLL] event=end_pause grp=0 idx=999/1000 tl=ab12

### MODE / AUTO / FACE / LED / BUTTON

    [17000 ms] [INFO] [MODE] event=change from=auto to=manual origin=ble#0:set_mode persist=1 take_output=1 playback=idle ends_pending_auto=0
    [17010 ms] [INFO] [MODE] event=toggle origin=gpio:B3 target=auto path=direct
    [17020 ms] [INFO] [AUTO] event=interval from=3000 to=5000 req=5000 clamped=0 persist=1 sup=0 origin=ble#0:set_auto_interval
    [17030 ms] [INFO] [AUTO] event=hold reason=scroll ivl=3000 idx=3/12
    [17040 ms] [INFO] [AUTO] event=step idx=4/12 id=face_4 ivl=3000 late_ms=2 sup=0
    [17045 ms] [INFO] [FACE] event=face_rename client=ble#0 id=face_4 faces=12 gen=8 ok=1  (also face_delete, face_upsert, face_reorder, faces_clear_user)
    [17046 ms] [INFO] [FACE] event=get_faces client=ble#0 gen=8 if_unchanged=0 hit=0 count=12 bytes=48210 pages=12  (once per transfer; hit=1 for an ifUnchanged reply)
    [17050 ms] [INFO] [FACE] event=apply idx=4/12 prev=3 req=3 id=face_4 playback=idle origin=gpio:B1
    [17060 ms] [INFO] [LED] event=brightness from=60 to=70 req=70 origin=gpio:B5 suppressed=0
    [17070 ms] [INFO] [LED] event=color from=#f971d4 to=#ff0000 origin=ble#0:set_color sup=0
    [17080 ms] [INFO] [LED] event=overlay_start kind=battery expires_ms=2500 paused_scroll=1 grp=1 origin=gpio:B6
    [17090 ms] [INFO] [LED] event=overlay_end kind=battery reason=expired resumed_scroll=1
    [17100 ms] [INFO] [BUTTON] source=physical id=B2 event=press
    [17110 ms] [INFO] [BUTTON] source=physical id=B2 event=action handled=1 reason=- mode=manual->manual bri=60->60 ivl=3000->3000 face=3>2/12 scroll=0->0 grp=0->0
    [17400 ms] [INFO] [BUTTON] source=physical id=B2 event=release held_ms=300 repeats=0 combo=0 long=0 bri=80 face=2/12 ivl=3000

### STORE / FACE library / ADC

    [18000 ms] [INFO] [STORE] event=write path=/resources/saved_faces.json bytes=48210 ok=1 dur_ms=85
    [18000 ms] [INFO] [FACE] event=library_write ok=1 faces=12 bytes=48210 gen=7
    [18010 ms] [DEBUG] [STORE] event=settings_saved mode=auto ivl=3000 custom_name=0
    [18015 ms] [WARN] [STORE] event=device_name_clamped from_bytes=30 to_bytes=27 reason=over_limit  (stored name over 27 bytes cut at a character boundary on load; reason=invalid_utf8 clears it)
    [18020 ms] [ERROR] [STORE] event=write path=/resources/x.json ok=0 err=commit bytes=10
    [18030 ms] [INFO] [FACE] event=library_loaded idx=1/12 startup=1
    [18040 ms] [INFO] [ADC] event=calib_loaded v_min=6.200 v_max=8.400

### BLE / TCP / WIFI

    [  900 ms] [INFO] [BLE] event=advertise_data name=Rina-4801 nameBytes=9 flags=0x04 mfgSet=1 advSet=1 scanRspSet=1  (mfgSet: the whole name in scan-response manufacturer data; flags=0x04 has no discoverable bit)
    [19005 ms] [WARN] [BLE] event=encrypted_link_dropped handle=1  (a central encrypted the link; the board never pairs)
    [19000 ms] [INFO] [BLE] event=tx_subscription handle=1 value=1 notify=1
    [19010 ms] [TRACE] [BLE] event=rx_write handle=1 slot=0 bytes=20 accepted=20 free_before=4096
    [19020 ms] [TRACE] [BLE] event=tx_frame handle=1 slot=0 type=0x81 seq=7 bytes=40 slices=1 mtu=247
    [19030 ms] [WARN] [BLE] event=send_failed slot=0 kind=reply type=0x81 seq=7 sent=0 total=40 mtu=247 action=disconnect
    [19040 ms] [INFO] [BLE] event=disconnect handle=1 slot=0 peer=AA:BB:CC:DD:EE:FF reason=531 hci=0x213 hci_name=remote_user_term initiator=remote registered=1 readvertise=1
    [19050 ms] [INFO] [TCP] event=connect slot=2 tcp_idx=0 peer=192.168.4.2:51234
    [19060 ms] [INFO] [TCP] event=disconnect slot=2 reason=peer_closed last_rx_ago_ms=40
    [19070 ms] [INFO] [TCP] event=disconnect slot=2 reason=idle_timeout idle_ms=60000 limit_ms=60000
    [19080 ms] [WARN] [TCP] event=connect_rejected reason=no_tcp_slot sup=0
    [19090 ms] [INFO] [WIFI] event=scan_start reason=request
    [19100 ms] [INFO] [WIFI] event=scan_done stage=cache_ready count=7 elapsed_ms=2100
    [19200 ms] [INFO] [WIFI] event=mode from=sta_or_ap to=ap defer=0 origin=ble#0:wifi_set_mode
    [19201 ms] [INFO] [WIFI] event=mode_apply mode=ap ap_was=1 origin=ble#0:wifi_set_mode
    [19210 ms] [INFO] [WIFI] event=ap state=start ssid=RinaChanBoard-80B54EF48E09 ip=192.168.4.1 secured=1 kept_previous=0
    [19220 ms] [INFO] [WIFI] event=ap state=stop reason=mode_sta  (also reason=subnet_edit and reason=factory_reset where the AP is ended for an address change or reset)
    [19300 ms] [INFO] [WIFI] event=sta_join stage=begin profile=home ssid=MyRouter fails=0 mode=sta_or_ap
    [21000 ms] [INFO] [WIFI] event=sta_join stage=ok profile=home ssid=MyRouter ip=192.168.1.40 rssi=-52 dur_ms=1700
    [21000 ms] [INFO] [WIFI] event=sta_link state=up profile=home ip=192.168.1.40 rssi=-52
    [31300 ms] [WARN] [WIFI] event=sta_join stage=fail profile=home ssid=MyRouter reason=201 reason_name=no_ap_found dur_ms=12000 fails=1
    [31300 ms] [INFO] [WIFI] event=fallback from=sta to=ap reason=join_timeout retry_ms=30000
    [31400 ms] [INFO] [WIFI] event=sta_select result=none_visible mode=sta_or_ap ap=1 retry_ms=30000

## Console commands

    log on|off | log level <lvl> | log mark <w1> [w2..w4] | log state | log boot

`log mark` always prints (forced); bracket each test step with it. `log state`
prints `event=state` and `event=state_link`; both use the console reserve and
still arrive during a TRACE flood. `log boot` reprints the boot summary.

## Not implemented

WEB lines, BLE link_stats/reply_dropped, TCP link_stats, the group `go` latch and
`wifi_scan_*` requester lines are not logged. Wi-Fi passwords are never logged (not
even their length); station and AP SSIDs are printed as tokens.

## Not observable from the board

* Firmware lease state: the board has no lease concept (a "lease" is app-side state), so
  no line can report it.
* Host clock offset: the board only sees its own `esp_timer` clock. `clock_sample` lines
  carry `rx_us`/`tx_us` in that clock and `group_start` carries `at_us`/`lead_ms`; the
  offset between the host and board clocks exists only in the host log.
* `SCROLL event=seek` carries `vx` (the board's viewport X after the seek) and `hold` (1 when the `scroll_seek` latched the session paused).
* A blob upload has no CRC. `BLOB event=end` reports `size_ok` (received bytes equal the
  declared total, checked before BLOB_END is accepted).

## Rate limits and resulting values (repair round)

- `boot_id` is the protocol `bootId` (8 lowercase hex chars), so it can be compared with `group_start`/`clock_sample` values. The logger never generates it (`boardBootIdPeek()`): `event=boot` and `stage=ready` print `boot_id=pending` until the first code path that needs the id (a status/info build, `clock_sample`, `group_start`, GET_FACES, ...) resolves it; later replays (`log boot`, USB re-attach) show the real value. This keeps the moment the id is generated identical to the firmware without logging. `fs=` in `stage=ready` reflects the real LittleFS mount result. Flash size and the build hash are read once at boot, so replays do no flash work.
- Slider commands (`set_brightness`, `set_color`, `set_auto_interval`, `set_scroll_interval`, `scroll_seek`): `cmd_rx` is DEBUG; the OK result is at most one INFO line per second with `err=-`, `vk=` (value key: `bri`, `color`, `ivl`) and `val=` (the board value after the command) and `sup=` (suppressed results). The `vk=`/`val=` text is snapshotted when the reply is sent (not when the line is printed), so a late flush still shows the value that command produced. A pending suppressed result is flushed within 1 s, and before the handler of any other request runs (a different client or command, any non-slider CMD, SET_FRAME, blob and faces messages; pure polling reads and PING do not flush), so the final value per client/command is logged in order. All `event=cmd` lines share the layout `... err=<code|-> vk=<key|-> val=<value|->`; `set_mode` and `apply_saved_face` results carry `vk=mode`/`vk=face`. `event=color` (LED) and stream-id-only `OUTPUT event=change` lines are limited to 1/s with `sup=`; mode transitions always log. Brightness change lines are limited to 1/s.
- `TCP connect_rejected` is limited to 1 WARN/s with `sup=` (rejections since the last line).
- Held buttons (B1/B2/B4/B5 auto-repeat): `LED overlay_start`, `FACE apply` and brightness lines are DEBUG when the origin ends in `:rep`; the `BUTTON release` INFO line carries the final `bri=`, `face=`, `ivl=`.
- `AUTO event=interval` and `STORE event=write path=/resources/runtime_settings.json` are limited to 1/s with `sup=`; `STORE settings_saved` is DEBUG.
- Two clients alternating SET_FRAME: a single change of owner always prints `STREAM stop` (old owner, `reason=takeover origin=<new client>:set_frame`) and `STREAM start` (new owner). Only when ownership alternates back (A -> B -> A within 1 s) is it contention: instead of stop/start/owner per frame, one `[WARN] [STREAM] event=contended a=<client> b=<client> kind=.. switches=N` line per second (the owner label is still updated silently). Rejected SET_FRAMEs (`rej=`) are counted only against the stream of the client that sent them.
- `client_disconnect reason=` is the first reason the carrier or protocol recorded: BLE the HCI reason name (`supervision_timeout`, `remote_user_term`, `local_host_term`, `ll_timeout`, `establish_failed`, `hci_other`) or `send_failed`, `inbound_overflow`, `tx_unsubscribed`, `init_timeout`; TCP `peer_closed`, `idle_timeout`, `iface_down` or the send failure (`disconnected`, `socket_error`, `deadline`, `event_backpressure`); protocol `send_failed`, `oversized_frame`; `unknown` if nobody recorded one. BLE `initiator=` is `remote` (HCI 0x213..0x215), `local` (0x216), `timeout` (0x208, 0x222) or `-`.
- `GROUP event=exit reason=` is printed for every path that leaves group-timed playback: `pause`, `button`, `stop`, `scroll_step`, `scroll_seek`, `set_scroll_interval`, `start_scroll`, `replace_upload` (the scroll_bitmap `BLOB_END` publish). `pu=`/`sp=` are the user/system pause flags at that moment; the `BLOB event=end` line carries `pu=a->b ps=a->b` so a replacement upload shows whether the pause flags survived. `GROUP event=start` is the enter line (`at_us`, `lead_ms` = local delay until the absolute start, `held=1` while waiting, `vx` = this board's viewport X after the command).
- Malformed bytes that `popInboundFrame` skipped while hunting for a frame header are summed per client and reported as `PROTO event=inbound_skip` at most once a second (and when the client disconnects).
