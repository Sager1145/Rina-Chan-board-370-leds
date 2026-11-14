#!/usr/bin/env python3
"""boardBootId() must be 8 lowercase hex chars (docs/BOARD_GROUP_SPEC.md), and
boardBootIdPeek() must report "pending" until boardBootId() resolved it."""
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[3]
FW = ROOT / "esp32s3_firmware"
ARDUINOJSON = FW / ".pio/libdeps/esp32s3-rmt-dma/ArduinoJson/src"
FAKES = ROOT / "docs/stress-20260912-211559/tools/firmware/stress_fakes"

MAIN = r'''
#include "board_identity.h"
#include "serial_log.h"
#include <cassert>
#include <cstring>
#include <cstdio>
bool rinaLogShouldEmit(RinaLogLevel) { return false; }
void rinaLogEmit(RinaLogLevel, const char*, const char*, ...) {}
static bool isLowerHex8(const char* s) {
    if (strlen(s) != 8) return false;
    for (int i = 0; i < 8; ++i)
        if (!((s[i] >= '0' && s[i] <= '9') || (s[i] >= 'a' && s[i] <= 'f'))) return false;
    return true;
}
int main() {
    assert(strcmp(boardBootIdPeek(), "pending") == 0);
    assert(strcmp(boardBootIdPeek(), "pending") == 0); // peeking never resolves
    const char* id = boardBootId();
    assert(isLowerHex8(id));
    assert(strcmp(id, "9abcdef0") == 0);
    assert(strcmp(boardBootIdPeek(), id) == 0);
    assert(strcmp(boardBootId(), id) == 0); // stable
    puts("boot id: 8 lowercase hex chars, peek pending until resolved");
}
'''

with tempfile.TemporaryDirectory(prefix="rina-bootid-") as d:
    d = Path(d)
    inc = d / "inc"
    inc.mkdir()
    (inc / "esp_mac.h").write_text(
        "#pragma once\n#include <stdint.h>\ntypedef int esp_err_t;\n#define ESP_OK 0\n"
        "#define ESP_MAC_BT 0\ninline esp_err_t esp_read_mac(uint8_t*, int) { return ESP_OK; }\n")
    (inc / "esp_random.h").write_text(
        "#pragma once\n#include <stdint.h>\ninline uint32_t esp_random() { return 0x9abcdef0u; }\n")
    (d / "main.cpp").write_text(MAIN)
    binary = d / "bootid"
    subprocess.run(["c++", "-std=c++17", "-Wall", "-Wextra", "-Werror", f"-I{inc}", f"-I{FAKES}",
                    f"-I{FW / 'src'}", f"-I{ARDUINOJSON}", "-DARDUINOJSON_ENABLE_ARDUINO_STRING=1", str(d / "main.cpp"), str(FW / "src/board_identity.cpp"),
                    "-o", str(binary)], check=True)
    out = subprocess.run([str(binary)], check=True, text=True, capture_output=True).stdout
    print(out.strip())
