# RinaLink connection API

How a third-party app connects to a Rina board over **Bluetooth LE**, **Wi-Fi
(station, TCP + Bonjour)** or the **board's own hotspot**, identifies it, and
exchanges its first messages. Written from the firmware source
(`esp32s3_firmware/src`, firmware `rinalink-2.0.0`); file references point at
the code that implements each rule. The commands themselves (what to send
once connected) are in [RINALINK_PROTOCOL_V1.md](RINALINK_PROTOCOL_V1.md).

## 1. Overview

- Three carriers, one protocol: every carrier moves the same framed messages
  (§2). BLE slices them into notifications/writes; TCP sends them as a stream.
- A board is identified **only by its `uuid`** (§6). The board name is display
  only and may change at any time; addresses (CoreBluetooth peripheral id, IP,
  hostname, SSID) are how you reach a board, never who it is.
- Up to 1 BLE central and 2 TCP clients at the same time (`transport_ble.cpp`
  stops advertising while a central is connected; `transport_tcp.cpp`
  `MAX_TCP_SLOTS`). Every
  client gets every event; the board is the single source of truth.
- The board never pairs or bonds. Do not request pairing.

## 2. Framing (all carriers)

`inbound_frame.h`, `protocol.cpp`:

```
offset  size  field
0       1     magic    0xA5
1       1     type     message type (table below)
2       1     seq      chosen by the client, echoed in the reply; events use 0
3       1     flags    bit0 = MORE: the reply continues in the next frame
4       2     length   payload length, little-endian, 0..4096
6       n     payload  JSON (UTF-8) or binary, per type
```

- The payload is at most **4096 bytes** after encoding. An oversized request is
  answered with `ERR 413` and its bytes are discarded; check the size before
  sending.
- A reply has type `request type | 0x80` and the request's `seq`. A reply over
  4096 bytes is split into frames of the same type and seq with MORE set on
  all but the last; join the payloads before parsing.
- Errors are type `0xFF` with `{"ok":false,"error":"<text>","code":<int>}`
  (400 bad request, 404, 409, 413 too large, 500, 503, 507).
- Events are unsolicited frames with seq 0.

| type | name | payload |
|---|---|---|
| `0x01` | `CMD` | JSON `{"cmd":"<name>", ...}` — the command set |
| `0x02` | `GET_STATUS` | `{}` (full, has `uuid`) or `{"lite":true}` |
| `0x03` | `GET_POWER` | — |
| `0x04` | `GET_SCROLL_META` | — |
| `0x05` | `GET_PREVIEW_SYNC` | — |
| `0x06` | `PING` | — ; reply `{"ok":true,"uptimeMs":n}` |
| `0x10` | `SET_FRAME` | `u8 playback`, `u8 reasonLen`, `reason`, 47-byte packed frame |
| `0x11` | `GET_FRAME` | — ; reply is the 47-byte frame |
| `0x20`–`0x23` | `BLOB_BEGIN/CHUNK/END/ABORT` | chunked uploads (protocol §3.3) |
| `0x24` | `GET_FACES` | saved faces download |
| `0x90`–`0x95` | events | `EV_PREVIEW_SYNC`, `EV_STATUS`, `EV_POWER`, `EV_WIFI`, `EV_LOG`, `EV_WIFI_SCAN` |
| `0xFF` | `ERR` | error reply |

A packed frame is 370 bits (one per LED, logical order, LSB first in each
byte) in 47 bytes; the 6 unused bits of the last byte must be 0.

## 3. Bluetooth LE

### 3.1 Discovery

Scan for the RinaLink service UUID **`52494E41-0001-4C49-4E4B-000000000001`**.
The board advertises with legacy, connectable, scannable PDUs
(`transport_ble.cpp` `applyAdvertisingName`):

| Packet | Bytes | Size |
|---|---|---|
| Advertisement | Flags `02 01 04`: BR/EDR not supported, **no** LE discoverable bit | 3 |
| | Complete 128-bit service UUID `11 07 01 00 00 00 00 00 4B 4E 49 4C 01 00 41 4E 49 52` | 18 |
| | **Total** | **21 of 31** |
| Scan response | Manufacturer data `LL FF FF FF <name>`: length `LL = 3 + N`, company id `0xFFFF` little-endian, then the **whole** name as UTF-8, N ≤ 27 | ≤ 31 |
| | Example, name `Rina-4801`: `0C FF FF FF 52 69 6E 61 2D 34 38 30 31` | 13 |

- The name in the scan response is always whole; it is never cut, because a
  name may not be longer than 27 bytes (§6.2). There is no Local Name field.
- To read the name: take the manufacturer data, require the first two bytes to
  be `FF FF`, decode the rest as UTF-8. Company id `0xFFFF` is the Bluetooth SIG
  value reserved for testing, so only trust it from a device that also
  advertises the RinaLink service UUID.
- The scan response is only sent to an *active* scanner. CoreBluetooth merges it
  into the same discovery callback when scanning in the foreground.
- No discoverable flag, no Local Name, no SIG services, no appearance and no
  pairing keep the board out of iOS Settings > Bluetooth and macOS System
  Settings > Bluetooth; only apps that scan for the service see it. (Based on
  public reports; not yet confirmed on the boards. If a scanner cannot find the
  board, the firmware fallback is flags `06`, general discoverable.)
- The GAP Device Name is the constant `RinaBoard` (`config.h`
  `BLE_GAP_DEVICE_NAME`). Systems may cache it as the peripheral name; do not
  use it for display or identity.
- Advertising runs whenever no central is connected and stops while one is
  (one central at a time). A failed start is retried after 250 ms.

### 3.2 GATT

| Characteristic | UUID | Properties | Direction |
|---|---|---|---|
| RX | `52494E41-0002-4C49-4E4B-000000000001` | write, write without response | client → board |
| TX | `52494E41-0003-4C49-4E4B-000000000001` | notify | board → client |
| INFO | `52494E41-0004-4C49-4E4B-000000000001` | read | — |

INFO is UTF-8 JSON (`transport_ble.cpp` `setInfoValue`):

```json
{"proto":1,"device":"RinaChanBoard-V2","name":"Rina-4801","fw":"rinalink-2.0.0","mtu":255,"tcpPort":5370,"uuid":"5c56f1c7-f2fa-52e4-b174-eeae7faf4069"}
```

`mtu` is the negotiated ATT MTU (23 before negotiation). INFO can be read
before anything else and is enough to identify the board.

### 3.3 Connect sequence

1. Connect. Do not pair. A link that the central encrypts anyway is
   disconnected by the board (`event=encrypted_link_dropped`).
2. Exchange MTU. The board asks for 255.
3. Enable TX notifications (write the CCCD). The board sends **no events**
   before this; replies are never held back.
4. Within **15 s of connecting**, write one complete framed request to RX,
   normally `PING`. Otherwise the board disconnects and advertises again.
   Enabling notifications alone does not count.
5. Send `CMD get_info` and check `uuid` (§6.1). Then read state explicitly
   (`GET_STATUS`, `GET_FRAME`, `GET_PREVIEW_SYNC`) instead of waiting for an
   event.

Rules while connected:

- Slice each frame you write into pieces of at most MTU − 3 bytes and write
  them in order. Notifications arrive sliced the same way; reassemble by the
  6-byte header's length.
- The board keeps one inbound buffer of 4166 bytes per client. A write that
  does not fit closes the link (BLE cannot apply back-pressure), so wait for a
  reply before sending the next large frame.
- Disabling TX notifications after enabling them releases the link.
- An initialized BLE link has no idle timeout.
- If service discovery, notification setup or the handshake fails, cancel the
  physical connection before retrying.

## 4. Wi-Fi station (TCP)

The board joins a router (or a phone's Personal Hotspot) with credentials sent
over BLE (`CMD wifi_set_credentials`, `wifi_set_hotspot_credentials`,
`wifi_set_mode`, `wifi_connect`; protocol §4 and §8), or through the setup page
(§5).

- Bonjour service **`_rinalink._tcp.local.`**, port **5370**
  (`config.h` `RINALINK_TCP_PORT`).
  - TXT `uuid=<36 characters>`: the identity (§6.1).
  - TXT `name=<board name, ≤ 27 bytes>`: updated live on rename.
  - Instance `RinaBoard-<HEX>` and host `rinaboard-<hex>.local`: addresses only.
- No Bonjour? Use the `ip` from `CMD wifi_status` read over BLE.
- At most **2 TCP clients**; a third connection is closed.
- TCP needs no slicing. Frames may be split or merged arbitrarily by TCP;
  parse by header length.
- The board drops a socket that sends nothing for **20 s**
  (`TCP_IDLE_TIMEOUT_MS`). Send `PING` every 5 s while idle.
- No handshake beyond the first request; send `PING`, then `CMD get_info` and
  check `uuid`.

## 5. Board hotspot (SoftAP)

- SSID `RinaChanBoard-<HEX>` (12 hex of the BT MAC) and password `rinachan`
  by default (`config.h`); both can be changed with `CMD wifi_set_ap`.
- The board is the gateway. Its address is `wifi_status.apIp`. The factory
  address comes from the last 3 MAC bytes (`ap_address_policy.h`):
  `10.<b3>.<b4>.<b5>`, e.g. `10.244.142.9` for `…F48E09` (a host byte of 0 or
  255 maps into `172.16.0.0/12` instead). Read `apIp` over BLE once and keep it;
  do not compute it.
- RinaLink TCP on port 5370 and Bonjour work on the hotspot as on a router.
- Setup page: HTTP port 80 at `http://rina.io` (captive DNS while the hotspot
  is on).
- Changing the hotspot address (`wifi_set_ap` with `ip`) is only accepted over
  BLE, because it cuts the TCP link.
- Joining the hotspot from iOS needs `NEHotspotConfiguration`.

## 6. Identity and names

### 6.1 Identity: `uuid`

- UUIDv5 (RFC 9562 §5.5) of the 12 **uppercase** hex digits of the Bluetooth
  MAC (12 ASCII bytes, no separators) under the namespace
  **`6bd243d5-8351-510a-b9d3-93d0c30045cb`** (which is
  `uuid5(NAMESPACE_DNS, "board.rinalink")`; `src/board_uuid.h`).
- Sent lowercase and hyphenated (36 characters) in BLE INFO, `CMD get_info`,
  the full `GET_STATUS` reply and the Bonjour TXT record. It never changes
  (survives rename, factory reset and reflash) and needs no storage.
- Example: hardware `80B54EF74801` → `5c56f1c7-f2fa-52e4-b174-eeae7faf4069`;
  `80B54EF48E09` → `bd22b5ce-6ccd-5be6-9a7f-9afefd322f78`.
- Clients read it from the board; there is no need to derive it. Compare UUIDs
  case-insensitively (parse them).
- Check the `uuid` after **every** connect and reconnect. Save boards by
  `uuid`; keep addresses (peripheral id, IP, SSID) only as hints for reaching
  that board.

### 6.2 Names

- `CMD set_device_name {"name":"…"}`. The name is trimmed (ASCII whitespace);
  empty or absent resets it to the default `Rina-XXXX` (last 4 hex of the MAC).
- Limit: **27 UTF-8 bytes**: 27 ASCII characters, 9 Chinese or Japanese
  characters, 13 two-byte characters, or 6 emoji. That is exactly what the scan
  response carries whole (31 − 2 field header − 2 company id).
- Errors (`ERR 400`, nothing stored): `name too long (max 27 bytes)`,
  `name is not valid UTF-8` (also for control characters).
- Reply: `{"ok":true,"name":"<effective>","customName":<bool>,"persisted":<bool>}`.
  The new name is advertised and published in Bonjour TXT immediately; nothing
  else changes.
- `get_info.defaultName` and `get_info.customName` are display data only.

## 7. Limits and timeouts

| What | Value | Source |
|---|---|---|
| Payload per frame | 4096 bytes | `inbound_frame.h` |
| BLE: first request after connect | 15 s | `transport_ble.cpp` |
| BLE: MTU requested by the board | 255 | `transport_ble.cpp` |
| BLE: inbound buffer | 4166 bytes | `inbound_frame.h` |
| TCP: clients | 2 | `transport_tcp.cpp` |
| TCP: idle drop | 20 s | `config.h` |
| Name | 27 UTF-8 bytes | `device_name_policy.h` |
| Large uploads | blob messages, chunked and acked | protocol §3.3 |

- Use a new `seq` (0–255, wrapping) for each request and match replies by
  type and seq. Events (seq 0) can arrive between a request and its reply.
- After a disconnect, reconnect with the saved address and check `uuid` again.

## 8. Worked examples

Both examples send `PING` (`A5 06 01 00 00 00`), then `CMD get_info`
(`A5 01 02 00 12 00` + `{"cmd":"get_info"}`), and print `uuid` and `name`.

```python
import json, struct

def frame(msg_type, seq, payload=b""):
    return struct.pack("<BBBBH", 0xA5, msg_type, seq, 0, len(payload)) + payload

def parse(buf):
    """Return (type, seq, flags, payload, rest) or None if incomplete."""
    if len(buf) < 6:
        return None
    magic, t, seq, flags, n = struct.unpack("<BBBBH", buf[:6])
    assert magic == 0xA5
    if len(buf) < 6 + n:
        return None
    return t, seq, flags, buf[6:6 + n], buf[6 + n:]

PING = frame(0x06, 1)                                  # a5 06 01 00 00 00
GET_INFO = frame(0x01, 2, b'{"cmd":"get_info"}')       # a5 01 02 00 12 00 ...
```

### 8.1 Bluetooth LE (Python, [bleak](https://github.com/hbldh/bleak))

```python
import asyncio
from bleak import BleakClient, BleakScanner

SERVICE = "52494e41-0001-4c49-4e4b-000000000001"
RX      = "52494e41-0002-4c49-4e4b-000000000001"
TX      = "52494e41-0003-4c49-4e4b-000000000001"
INFO    = "52494e41-0004-4c49-4e4b-000000000001"

async def main():
    found = await BleakScanner.discover(timeout=5, service_uuids=[SERVICE], return_adv=True)
    for device, adv in found.values():
        raw = adv.manufacturer_data.get(0xFFFF)          # bytes after FF FF
        print(device.address, raw.decode("utf-8") if raw else "(no name yet)")
    device, _ = next(iter(found.values()))

    async with BleakClient(device) as client:
        print("INFO", (await client.read_gatt_char(INFO)).decode())
        inbox, replies = bytearray(), asyncio.Queue()

        def on_notify(_, data):
            inbox.extend(data)
            while (msg := parse(bytes(inbox))):
                t, seq, flags, payload, rest = msg
                inbox[:] = rest
                replies.put_nowait((t, seq, payload))

        await client.start_notify(TX, on_notify)
        chunk = client.mtu_size - 3
        for request in (PING, GET_INFO):
            for i in range(0, len(request), chunk):
                await client.write_gatt_char(RX, request[i:i + chunk], response=True)
            while True:
                t, seq, payload = await replies.get()
                if seq == request[2]:                   # skip events (seq 0)
                    break
        info = json.loads(payload)
        print("uuid", info["uuid"], "name", info["name"])

asyncio.run(main())
```

### 8.2 Wi-Fi or hotspot (Python, plain socket)

Use the Bonjour host (or `wifi_status.ip` / `apIp`) and port 5370. This also
sends one `SET_FRAME` that lights every LED: playback `0` (idle), no reason,
46 × `FF` + `03` (the last byte keeps its 6 unused bits at 0).

```python
import json, socket

sock = socket.create_connection(("rinaboard-80b54ef74801.local", 5370), timeout=5)

def request(data):
    sock.sendall(data)
    buf = b""
    while True:
        msg = parse(buf)
        if msg and msg[1] == data[2]:                    # reply with our seq
            return msg
        if msg:
            buf = msg[4]                                 # drop an event
            continue
        buf += sock.recv(4096)

request(PING)
_, _, _, payload, _ = request(GET_INFO)
info = json.loads(payload)
print("uuid", info["uuid"], "name", info["name"])

all_on = bytes([0xFF] * 46 + [0x03])
print(request(frame(0x10, 3, bytes([0, 0]) + all_on))[3])   # a5 10 03 00 31 00 00 00 ...
```

## 9. Relationship to the protocol document

[RINALINK_PROTOCOL_V1.md](RINALINK_PROTOCOL_V1.md) defines every message,
command, event and blob flow. This document defines only how to reach a board
and who it is; the protocol document links here instead of repeating it.
