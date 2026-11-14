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
            assert key in ("reason", "id", "tl") or False, \
                f"{name}: unbounded %s for {key}: {fmt[:80]}"
assert count > 100, f"expected many RLOG sites, found {count}"

# 2b. client-supplied / free-text values must go through rinaLogToken() --------------
def macro_calls(text):
    """Yield (category, full call text) for every RLOG_* invocation (balanced parens)."""
    for m in re.finditer(r"\bRLOG_(?:ERROR|WARN|INFO|DEBUG|TRACE|AT)\s*\(", text):
        i = m.end()
        depth = 1
        in_str = False
        while depth:
            ch = text[i]
            if in_str:
                if ch == "\\":
                    i += 1
                elif ch == '"':
                    in_str = False
            elif ch == '"':
                in_str = True
            elif ch == "(":
                depth += 1
            elif ch == ")":
                depth -= 1
            i += 1
        body = text[m.end():i - 1]
        cat = re.search(r'"([A-Z]+)"', body)
        yield (cat.group(1) if cat else "?"), body

TEXT_KEYS = ("input", "playback", "name", "effective", "default", "arg", "ssid", "text", "got_boot", "id", "err", "tl")
sanitized = re.compile(r"rinaLogToken\(|\b\w+Tok\b|\bfaceId\b|\b(wasTl|tlLog|tlTok)\b")
checked = 0
for name, text in files.items():
    for cat, body in macro_calls(text):
        fmt = "".join(re.findall(r'"((?:[^"\\]|\\.)*)"', body))
        keys = [k for k in TEXT_KEYS if re.search(r"\b%s=%%[-0-9.]*s" % k, fmt)]
        if name == "led_renderer.cpp" and re.search(r"\breason=%[-0-9.]*s", fmt):
            keys.append("reason")  # frame reason strings come from SET_FRAME
        if cat == "BUTTON" and keys == ["id"] and re.search(r"\bbuttons?(\[i\])?\.code\b", body):
            continue  # fixed hardware button table codes only; client-supplied codes need a token
        if cat == "WIFI" and keys == ["id"]:
            continue  # profile ids are fixed firmware strings
        if not keys:
            continue
        checked += 1
        assert sanitized.search(body), f"{name}: client-supplied {keys} logged without rinaLogToken: {fmt[:80]}"
assert checked >= 12, f"expected many text-valued RLOG sites, checked {checked}"
for needle in ("faces.cpp", "led_renderer.cpp", "transport_ble.cpp", "serial_console.cpp"):
    assert any(c for c in macro_calls(files[needle])), needle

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
assert 'RLOG_INFO("AUTO", "event=step ' in faces and "rinaLogRateReadyCount(sStepLast, 1000, sStepSup)" in faces, \
    "auto step is INFO, limited to 1 line/s with sup="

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
# 6. repair round 2 --------------------------------------------------------------
assert "static_cast<size_t>(n + m) >= sizeof(buf))" in files["serial_log.cpp"], "truncation marker off-by-one"
assert "sizeof(buf) - 1)\n            truncated" not in files["serial_log.cpp"]
need(files["serial_log.cpp"], "sFirstAttach || (lost && now - sLastReplayMs >= 5000UL)", "noteDrop(")
need(files["main.cpp"], "boardBootIdPeek(), static_cast<unsigned>(runtimeAutoFaceCount())", "static bool cached")
assert "boardBootId()" not in files["main.cpp"], "main.cpp must not resolve the boot id (log only peeks)"
need(proto, "flushSliderResultBefore(c, g_req.cmd)", "g_sliderLog.vk", "event=contended", "alternating",
     "isBrightnessButtonCode(String(b))", "event=inbound_skip", "event=get_faces", "size_ok=%d", "text_len=%u",
     'transportNoteDisconnectReason(ClientId{slot}, "send_failed")', "reason=%s dur_ms=%lu", "origin=%.32s")
assert "crc=-" not in proto, "blob end has no CRC"
assert 'c.disconnectWhy ? c.disconnectWhy : "unknown"' in proto, "disconnect reason must not fall back to the carrier"
need("".join(files.values()), "FACE\", \"event=%s client=%s#%u id=%.24s faces=%u gen=%lu ok=1")
need(ss, 'exitGroupLogged("scroll_step")', 'exitGroupLogged("scroll_seek")', 'exitGroupLogged("set_scroll_interval")',
     'exitGroupLogged("start_scroll")', 'exitGroupLogged("replace_upload")', 'exitGroupLogged("stop")',
     "pu=%d sp=%d origin=%.32s")
# 7. face positions, counters, ordering (round 3) --------------------------------
need(files["buttons.cpp"], "face=%u>%u/%u scroll", "bri=%u face=%u/%u ivl=%lu", "faceBefore + 1U")
assert "face=%u->%u" not in files["buttons.cpp"], "button face positions are one-based a>b/count"
need(files["serial_console.cpp"], "face=%u/%u bri=%u", "static_cast<unsigned>(rs.autoFaceIndex + 1)")
need(faces, "event=apply_failed idx=%u/%u", "event=step_failed idx=%u/%u", "event=hold reason=%s ivl=%lu idx=%u/%u")
need(files["storage.cpp"] if "storage.cpp" in files else (SRC / "storage.cpp").read_text(),
     "event=library_loaded idx=%u/%u startup=%d")
need(files["serial_log.cpp"], "sDetachedLines -= detached < sDetachedLines ? detached : sDetachedLines;")
assert re.search(r"g_req\.errored = true;\s*flushSliderResult\(true\);", proto), \
    "error replies must flush a pending slider result first"
need(files["transport_tcp.cpp"], "rinaLogRateReadyCount(sLast, 1000, sSup)", "event=connect_rejected reason=%s sup=%lu")
assert 'RLOG_WARN("TCP", "event=connect_rejected reason=no_' not in files["transport_tcp.cpp"].replace("logConnectRejected", "")
need(files["wifi_manager.cpp"], "event=ap state=stop reason=subnet_edit", "event=ap state=stop reason=factory_reset")
need(files["buttons.cpp"], "stream=%s", "active>stopped", "rinaLogOriginIsRepeat()")
assert "ol >= 4" not in files["led_renderer.cpp"], "duplicate :rep origin check"
need(files["wifi_manager.cpp"], "event=mode from=%s to=%s", "event=sta_join stage=begin", "stage=ok",
     "stage=fail profile=%s", "event=fallback from=sta to=ap", "event=ap state=%s ssid=", "event=sta_link state=up",
     "reason_name=%s")
assert "pass=%" not in files["wifi_manager.cpp"] and "g_homePass.c_str()" not in " ".join(
    b for _, b in macro_calls(files["wifi_manager.cpp"])), "never log Wi-Fi passwords"
need(ble, "initiator = ", '"timeout"')
assert "hci == 0x216 ? \"local\" : \"remote\"" not in ble, "BLE initiator must not be a local/remote guess"
for token in ("rinaLogToken(playback,",):
    need(files["serial_console.cpp"], token)
# Logging-only work must be compiled out when diagnostics are off.
need(proto, "#define LOG_ONLY")
print("log contract: %d RLOG sites checked, all assertions passed" % count)
