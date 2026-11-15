#!/usr/bin/env python3
"""Board-name policy vectors (limit, cut, default, advertisement layout) plus
source checks that the firmware wires the policy in."""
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


def need(text, *parts, where):
    for part in parts:
        assert part in text, f'{where}: missing {part!r}'


# One limit, defined by the policy.
need(config, 'MAX_DEVICE_NAME_CHARS = device_name::kMaxChars',
     'MAX_DEVICE_NAME_BYTES = device_name::kMaxBytes', 'BONJOUR_NAME_PREFIX[] = "RinaBoard-"', where='config.h')
assert 'BOARD_NAME_PREFIX' not in config, 'BLE default must not reuse the Bonjour prefix'
# Default name and advertising: id in manufacturer data, name cut on a boundary.
need(ble, 'device_name::buildDefaultName(boardId(), out, outLen)',
     'device_name::encodeBoardIdManufacturerData(boardId(), mfg)', 'advData.setManufacturerData(mfg, sizeof(mfg))',
     'scanData.setName(onAir, complete)', 'mfgSet=%d', 'return uuidOk && mfgOk && nameOk && advOk && scanOk;',
     'NimBLEDevice::setDeviceName(gapName)', 'NimBLEDevice::init(gapName)', where='transport_ble.cpp')
# Set-name rejects over the limit with a clear error and stores nothing.
setter = ble[ble.index('bool bleTransportSetDeviceName'):ble.index('bool bleTransportFactoryReset')]
need(setter, 'device_name::check(next.c_str())', '" characters)"', '" bytes)"', '"name is not valid UTF-8"',
     where='bleTransportSetDeviceName')
assert setter.index('return false;') < setter.index('runtimeState().deviceName = next;'), \
    'set-name must reject before storing'
# A stored name over the limit is cut, not cleared; bad UTF-8 is cleared.
need(storage, 'device_name::clampedLen(storedName.c_str())', 'event=device_name_clamped',
     'device_name::isValidUtf8(storedName.c_str())', where='storage.cpp')
assert 'deviceName.length() > MAX_DEVICE_NAME_BYTES)\n        runtimeState().deviceName = "";' not in storage
# get_info reports the identity.
info = protocol[protocol.index('static void handleGetInfo'):]
info = info[:info.index('\n}\n')]
need(info, 'out["boardId"] = boardId();', where='handleGetInfo')
# No log line prints a name cut at the old 24-byte width.
assert not re.search(r'name=%\.24s', ble), 'BLE name logs must print up to 32 bytes'
print('device_name_test: ok')
