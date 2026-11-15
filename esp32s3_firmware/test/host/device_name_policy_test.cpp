#include "device_name_policy.h"
#include <cstdlib>
#include <cstring>
#include <iostream>
#include <string>

static void require(bool value, const char* message) {
    if (!value) { std::cerr << "FAIL: " << message << '\n'; std::exit(1); }
}

static std::string repeat(const char* unit, int n) {
    std::string s;
    for (int i = 0; i < n; ++i) s += unit;
    return s;
}

static std::string clamped(const std::string& s) {
    return s.substr(0, device_name::clampedLen(s.c_str()));
}

int main() {
    using namespace device_name;
    using C = Check;

    // Default name: "Rina-" + last 4 hex of the 12-hex id.
    char name[kMaxBytes + 1];
    buildDefaultName("80B54EF74801", name, sizeof(name));
    require(std::string(name) == "Rina-4801", "default name for 80B54EF74801");
    require(strlen(name) == kDefaultNameBytes, "default name length");
    buildDefaultName("80B54EF48E09", name, sizeof(name));
    require(std::string(name) == "Rina-8E09", "default name for 80B54EF48E09");
    char tiny[4];
    buildDefaultName("80B54EF74801", tiny, sizeof(tiny));
    require(std::string(tiny) == "Rin", "default name never overruns its buffer");
    require(check("Rina-4801") == C::Ok, "default name passes its own limit");

    // Character limit: 16.
    require(check(repeat("a", 16).c_str()) == C::Ok, "16 ASCII accepted");
    require(check(repeat("a", 17).c_str()) == C::TooManyChars, "17 ASCII rejected");
    // Byte limit: 32. 10 CJK = 30 bytes accepted, 11 CJK = 33 bytes rejected.
    require(check(repeat("客", 10).c_str()) == C::Ok, "10 CJK (30 bytes) accepted");
    require(check(repeat("客", 11).c_str()) == C::TooManyBytes, "11 CJK (33 bytes) rejected");
    // 8 four-byte emoji = 32 bytes accepted, 9 = 36 bytes rejected.
    require(check(repeat("😀", 8).c_str()) == C::Ok, "8 emoji (32 bytes) accepted");
    require(check(repeat("😀", 9).c_str()) == C::TooManyBytes, "9 emoji (36 bytes) rejected");
    // Characters are checked before bytes.
    require(check(repeat("客", 17).c_str()) == C::TooManyChars, "17 CJK reports characters");
    require(codePointCount("a客😀") == 3, "code point count");
    // Bad UTF-8 and control characters.
    require(check("ab\xC3") == C::BadUtf8, "truncated sequence rejected");
    require(check("\xC0\xAF") == C::BadUtf8, "overlong rejected");
    require(check("\xED\xA0\x80") == C::BadUtf8, "surrogate rejected");
    require(check("a\tb") == C::BadUtf8, "control character rejected");
    require(check("a\x7F") == C::BadUtf8, "DEL rejected");

    // Stored names over the limit are cut at a character boundary.
    require(clamped("Stage-Left-Board-2") == "Stage-Left-Board", "ASCII cut to 16 characters");
    require(clamped("Stage-Left-Board") == "Stage-Left-Board", "16 characters kept");
    require(clamped(repeat("客", 11)) == repeat("客", 10), "CJK cut on a character boundary by bytes");
    require(clamped("ab" + repeat("😀", 8)) == "ab" + repeat("😀", 7), "emoji never split");
    require(clamped("客厅" + repeat("x", 20)) == "客厅" + repeat("x", 14), "mixed cut to 16 characters");
    require(clamped(repeat("a", 15) + " tail") == repeat("a", 15), "trailing space trimmed after the cut");
    for (const std::string& s : {repeat("客", 12), "ab" + repeat("😀", 9), "x" + repeat("é", 20)}) {
        const std::string cut = clamped(s);
        require(isValidUtf8(cut.c_str()), "clamped name is valid UTF-8");
        require(check(cut.c_str()) == C::Ok, "clamped name passes the limit");
    }

    // Broadcast form: whole up to 29 bytes, else cut on a character boundary.
    require(broadcastNameLen(repeat("a", 16).c_str()) == 16, "short name broadcast whole");
    require(broadcastNameLen(repeat("😀", 7).c_str()) == 28, "28-byte name broadcast whole");
    require(broadcastNameLen(repeat("客", 10).c_str()) == 27, "30-byte CJK name broadcast as 9 characters");
    require(broadcastNameLen(repeat("😀", 8).c_str()) == 28, "32-byte emoji name broadcast as 7 emoji");
    require(broadcastNameLen(("a" + repeat("😀", 7) + "bcd").c_str()) == 29, "29 bytes on a boundary");

    // Manufacturer data: company 0xFFFF little-endian + 6 id bytes in MAC order.
    uint8_t mfg[kMfgDataBytes];
    require(encodeBoardIdManufacturerData("80B54EF74801", mfg), "id encodes");
    const uint8_t expected[] = {0xFF, 0xFF, 0x80, 0xB5, 0x4E, 0xF7, 0x48, 0x01};
    require(memcmp(mfg, expected, sizeof(expected)) == 0, "manufacturer bytes FF FF 80 B5 4E F7 48 01");
    require(encodeBoardIdManufacturerData("80b54ef74801", mfg) && memcmp(mfg, expected, 8) == 0,
            "lowercase id encodes the same");
    require(!encodeBoardIdManufacturerData("80B54EF7480", mfg), "11 hex rejected");
    require(!encodeBoardIdManufacturerData("80B54EF7480G", mfg), "non-hex rejected");
    require(!encodeBoardIdManufacturerData(nullptr, mfg), "null rejected");

    // Advertising byte budget (31 per packet). The field on air is
    // 09 FF FF FF 80 B5 4E F7 48 01: 10 bytes.
    require(kAdvMfgField == 10, "manufacturer field is 10 bytes");
    require(kAdvFlagsField + kAdvUuid128Field + kAdvMfgField == 31, "main advertisement is 3 + 18 + 10 = 31");
    require(2 + kAdvNameMaxBytes == kAdvPacketBytes, "scan response name field fits 31");
    require(2 + kDefaultNameBytes <= kAdvPacketBytes, "default name fits the scan response");
    require(kAdvNameMaxBytes <= 31, "broadcast name fits the 31-byte GAP device name");

    std::cout << "device_name_policy_test: ok\n";
    return 0;
}
