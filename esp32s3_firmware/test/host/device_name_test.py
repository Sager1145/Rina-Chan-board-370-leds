#!/usr/bin/env python3
"""Board-name policy vectors (27-byte limit, cut, default, scan-response
layout) plus source checks that the firmware advertises the name whole, never
pairs, and identifies itself only by uuid."""
from pathlib import Path
import re
import subprocess
import tempfile

HERE = Path(__file__).resolve().parent
FW = HERE.parents[1]
SRC = FW / 'src'
with tempfile.TemporaryDirectory(prefix='rina-device-name-') as directory:
    binary = Path(directory) / 'policy'
    subprocess.run(['c++', '-std=c++17', '-Wall', '-Wextra', '-Werror', '-pedantic',
                    '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined',
                    '-O2', '-I' + str(SRC), str(HERE / 'device_name_policy_test.cpp'),
                    '-o', str(binary)], check=True)
    subprocess.run([str(binary)], check=True)

ble = (SRC / 'transport_ble.cpp').read_text()
storage = (SRC / 'storage.cpp').read_text()
protocol = (SRC / 'protocol.cpp').read_text()
config = (SRC / 'config.h').read_text()
wifi = (SRC / 'wifi_manager.cpp').read_text()
everything = '\n'.join(p.read_text() for p in sorted(SRC.glob('*.[ch]*')))


def need(text, *parts, where):
    for part in parts:
        assert part in text, f'{where}: missing {part!r}'


def absent(text, *parts, where):
    for part in parts:
        assert part not in text, f'{where}: must not contain {part!r}'


# One limit, defined by the policy: bytes only.
need(config, 'MAX_DEVICE_NAME_BYTES = device_name::kMaxBytes', 'BLE_GAP_DEVICE_NAME[] = "RinaBoard"',
     where='config.h')
absent(everything, 'MAX_DEVICE_NAME_CHARS', 'kMaxChars', 'TooManyChars', where='src')
# Advertising: no discoverable flag, service UUID only; the whole name as
# scan-response manufacturer data; no Local Name, no id, constant GAP name.
need(ble, 'constexpr uint8_t kAdvertisingFlags = BLE_HS_ADV_F_BREDR_UNSUP;', 'advData.setFlags(kAdvertisingFlags)', 'advData.setCompleteServices(NimBLEUUID(SERVICE_UUID))',
     'device_name::encodeNameManufacturerData(deviceName, mfg)', 'scanData.setManufacturerData(mfg, mfgLen)',
     'return uuidOk && mfgOk && advOk && scanOk;', 'NimBLEDevice::init(BLE_GAP_DEVICE_NAME)',
     'NimBLEDevice::setSecurityAuth(false, false, false)', 'onAuthenticationComplete',
     where='transport_ble.cpp')
absent(ble, 'BLE_HS_ADV_F_DISC_GEN', 'BLE_HS_ADV_F_DISC_LTD', 'setName(', 'setDeviceName(', 'deleteAllBonds',
       'broadcastName', where='transport_ble.cpp')
assert ble.index('advertising->enableScanResponse(true)') < ble.index('applyAdvertisingName(deviceName);\n    const bool started'), \
    'enableScanResponse must run before the data is set'
# Set-name rejects over the limit with a clear error and stores nothing.
setter = ble[ble.index('bool bleTransportSetDeviceName'):ble.index('bool bleTransportFactoryReset')]
need(setter, 'device_name::check(next.c_str())', '" bytes)"', '"name is not valid UTF-8"',
     where='bleTransportSetDeviceName')
assert setter.index('return false;') < setter.index('runtimeState().deviceName = next;'), \
    'set-name must reject before storing'
# A stored name over the limit is cut, not cleared; bad UTF-8 is cleared.
need(storage, 'device_name::clampedLen(storedName.c_str())', 'event=device_name_clamped',
     'device_name::isValidUtf8(storedName.c_str())', where='storage.cpp')
# Identity is the uuid, everywhere; the 12-hex id is never an identity field.
info = protocol[protocol.index('static void handleGetInfo'):]
info = info[:info.index('\n}\n')]
need(info, 'out["uuid"] = boardUuid();', where='handleGetInfo')
need(protocol, 'd["uuid"] = boardUuid();', 'wifiManagerRefreshServiceName();', where='protocol.cpp')
need(ble, 'doc["uuid"] = boardUuid();', where='transport_ble.cpp')
assert ble.count('StaticJsonDocument<256> doc;') == 1, 'one INFO builder'
need(wifi, 'MDNS.addServiceTxt("rinalink", "tcp", "uuid", boardUuid())',
     'MDNS.addServiceTxt("rinalink", "tcp", "name", static_cast<const char*>(name))', where='wifi_manager.cpp')
absent(everything, '"boardId"', 'encodeBoardId', 'LEGACY_AP_SSID', where='src')
# Name logs print up to the 27-byte limit.
assert not re.search(r'name=%\.(24|32)s', ble), 'BLE name logs must print up to 27 bytes'
print('device_name_test: ok')
