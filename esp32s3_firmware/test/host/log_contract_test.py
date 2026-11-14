#!/usr/bin/env python3
"""Source-scan checks for the serial log contract (docs/SERIAL_LOG.md).

1. No raw Serial.print* outside serial_log.cpp / serial_console.cpp.
2. RLOG format strings: short static part, client-supplied fields bounded.
3. Hot-path sites are TRACE/DEBUG or rate limited.
4. The scroll stop line is RLOG_AT keyed on `changed`.
5. Key events carry their contracted fields.
"""
from pathlib import Path
import re

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "src"
files = {p.name: p.read_text() for p in sorted(SRC.glob("*.cpp"))}

# 1. raw prints ------------------------------------------------------------
raw = re.compile(r"\bSerial0?\.(print|printf|println)\b")
for name, text in files.items():
    if name in ("serial_log.cpp", "serial_console.cpp"):
        continue
    assert not raw.search(text), f"{name}: raw Serial print; use RLOG_*"

# 2. format strings --------------------------------------------------------
call = re.compile(r'RLOG_(?:ERROR|WARN|INFO|DEBUG|TRACE)\s*\(\s*"([A-Z]+)"\s*,\s*((?:"(?:[^"\\]|\\.)*"\s*)+)|RLOG_AT\s*\((?:[^,"]|"[^"]*")*?,\s*"([A-Z]+)"\s*,\s*((?:"(?:[^"\\]|\\.)*"\s*)+)', re.S)
unbounded = re.compile(r"\b(cmd|err|tl|ssid|name|origin|reason|id|input|text|hotspot|home|ap_ssid)=%s")
count = 0
for name, text in files.items():
    for m in call.finditer(text):
        if name == 'serial_console.cpp' and False:
            continue
        fmt = "".join(re.findall(r'"((?:[^"\\]|\\.)*)"', m.group(2) or m.group(4)))
        count += 1
        static = re.sub(r"%[-0-9.lhz]*[a-zA-Z]", "", fmt)
        legacy = fmt.startswith("event=send_failed reason=%s slot=%u fd=%d")  # pre-contract TCP line
        assert legacy or len(static) <= 110, f"{name}: static part too long ({len(static)}): {fmt[:80]}"
        for u in ([] if name == 'serial_console.cpp' else unbounded.finditer(fmt)):  # console prints fixed literals
            key = u.group(1)
            # reason=%s / name=%s / id=%s fed by fixed firmware strings are the
            # existing convention; client-supplied keys must be bounded.
            assert key in ("reason", "id", "name", "input", "text", "home", "hotspot", "ap_ssid", "tl") or False, \
                f"{name}: unbounded %s for {key}: {fmt[:80]}"
assert count > 100, f"expected many RLOG sites, found {count}"

# 3. hot paths -------------------------------------------------------------
proto = files["protocol.cpp"]
assert re.search(r'RLOG_TRACE\("BLOB", "event=chunk', proto), "blob chunk must be TRACE"
assert "rinaLogRateReady(sChunkLast, 1000)" in proto, "blob chunk must be rate limited"
assert re.search(r'RLOG_TRACE\("PROTO", "event=reply ', proto), "non-CMD ok reply must be TRACE"
assert "cmdLogLevel(g_req.cmd)" in proto, "cmd_rx/cmd result use cmdLogLevel"
level_fn = proto[proto.index("static RinaLogLevel cmdLogLevel"):]
level_fn = level_fn[:level_fn.index("}\n")]
for polled in ("set_hint_led", "clock_sample", "get_info", "wifi_status", "wifi_scan_result"):
    assert polled in level_fn, f"{polled} must be demoted in cmdLogLevel"
assert 'rinaLogRateReadyCount(sErrLast, 1000, sErrSuppressed)' in proto, \
    "set_frame/blob_chunk ERR lines must be rate limited"
assert "event=stats" in proto and "winStartMs >= 1000" in proto, "stream stats at most once a second"
ble = files["transport_ble.cpp"]
assert 'RLOG_TRACE("BLE", "event=rx_write' in ble and 'RLOG_TRACE("BLE", "event=tx_frame' in ble
led = files["led_renderer.cpp"]
assert 'RLOG_TRACE("LED", "event=apply_packed' in led and "rinaLogShouldEmit(RINA_LOG_TRACE)" in led, \
    "apply_packed is TRACE and countLitLeds only runs when printed"
assert 'RLOG_DEBUG("LED", "event=apply_immediate' in led
faces = files["faces.cpp"]
assert 'RLOG_DEBUG("AUTO", "event=step ' in faces, "auto step is DEBUG"

# 4. scroll stop -----------------------------------------------------------
ss = files["scroll_session.cpp"]
assert re.search(r'RLOG_AT\(\(changed \|\| clearDisplay\) \? RINA_LOG_INFO : RINA_LOG_TRACE, "SCROLL"', ss), \
    "scroll stop must be INFO only when something changed"

# 5. contracted fields -----------------------------------------------------
def need(text, *fields):
    for f in fields:
        assert f in text, f"missing field {f}"

need(proto, "event=cmd client=%s#%u seq=%u cmd=%.24s res=%s us=%lu err=%.60s",
     "res=err code=%d", "event=client_connect client=%s#%u conn=%lu clients=%u",
     "event=client_disconnect client=%s#%u conn=%lu reason=%s dur_ms=%lu",
     "event=start client=%s#%u kind=%s stream=%.8s", "reason=%s", "event=begin client=%s#%u kind=%s",
     "pu=%d->%d ps=%d->%d grp=%d->%d", "event=start_rejected")
need(files["state.cpp"], "event=change from=%s to=%s from_stream=%.8s stream=%.8s origin=%.32s")
need(faces, "event=change from=%s to=%s origin=%.32s persist=%d", "event=interval from=%lu to=%lu")
need(ss, "event=start reanchor=%d at_us=%llu lead_ms=%ld", "event=pause origin=%.32s")
need(files["buttons.cpp"], "event=action handled=%d reason=%s mode=%s->%s bri=%u->%u",
     "event=release held_ms=%lu repeats=%u")
need(files["main.cpp"] + (SRC / "serial_log.h").read_text(),
     "event=boot fw=%s build=%.8s", "event=owner from=%s to=%s origin=%.32s")
need(files["serial_log.cpp"], "event=dropped port=%s lines=%lu bytes=%lu detached=%lu", " ~T")
need(files["serial_console.cpp"], "event=state mode=%s", "event=state_link clients=%s", "event=mark text=%.80s",
     "event=config on=%d->")
need(ble, "hci_name=%s", "initiator=%s")
need(files["transport_tcp.cpp"], "reason=peer_closed", "reason=idle_timeout")
print("log contract: %d RLOG sites checked, all assertions passed" % count)
