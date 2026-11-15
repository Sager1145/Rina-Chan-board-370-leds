#!/usr/bin/env python3
"""Board UUID contract (docs/CONNECTION_API.md "Identity"): the firmware's
self-contained SHA-1 UUIDv5 matches Python's uuid.uuid5 under the pinned
RinaLink namespace, for the two real boards and random hardware ids."""
from pathlib import Path
import random
import subprocess
import tempfile
import uuid

HERE = Path(__file__).resolve().parent
SRC = HERE.parents[1] / 'src'

NS = uuid.UUID('6bd243d5-8351-510a-b9d3-93d0c30045cb')
# Where the namespace came from; pinned as a literal everywhere else.
assert uuid.uuid5(uuid.NAMESPACE_DNS, 'board.rinalink') == NS
PINNED = {
    '80B54EF74801': '5c56f1c7-f2fa-52e4-b174-eeae7faf4069',
    '80B54EF48E09': 'bd22b5ce-6ccd-5be6-9a7f-9afefd322f78',
}
header = (SRC / 'board_uuid.h').read_text()
assert '0x6b, 0xd2, 0x43, 0xd5, 0x83, 0x51, 0x51, 0x0a,' in header
assert '0xb9, 0xd3, 0x93, 0xd0, 0xc3, 0x00, 0x45, 0xcb,' in header

rng = random.Random(5370)
ids = list(PINNED) + [''.join(rng.choice('0123456789ABCDEF') for _ in range(12)) for _ in range(50)]
# Case matters: lowercase hashes to a different UUID.
ids.append('80b54ef74801')
# Longer input crosses a SHA-1 block boundary (16 + 60 bytes > 55).
ids.append('X' * 60)

with tempfile.TemporaryDirectory(prefix='rina-board-uuid-') as directory:
    binary = Path(directory) / 'board_uuid'
    subprocess.run(['c++', '-std=c++17', '-Wall', '-Wextra', '-Werror', '-pedantic',
                    '-fsanitize=address,undefined', '-fno-sanitize-recover=undefined',
                    '-O2', '-I' + str(SRC), str(HERE / 'board_uuid_test.cpp'),
                    '-o', str(binary)], check=True)
    output = subprocess.run([str(binary), *ids], check=True, capture_output=True, text=True).stdout

got = dict(line.split(' ') for line in output.splitlines())
assert len(got) == len(ids)
for board_id in ids:
    assert got[board_id] == str(uuid.uuid5(NS, board_id)), board_id
for board_id, text in PINNED.items():
    assert got[board_id] == text, (board_id, got[board_id])
assert got['80b54ef74801'] != PINNED['80B54EF74801']
print(f'board_uuid_test: ok ({len(ids)} ids)')
