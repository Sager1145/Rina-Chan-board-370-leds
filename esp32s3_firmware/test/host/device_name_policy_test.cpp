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

    // Budgets (also static_asserts in the header): 21-byte advertisement, and
    // a 27-byte name that fills the 31-byte scan response exactly.
    static_assert(kAdvMainBytes == 21, "flags + 128-bit service UUID");
    static_assert(kScanRspNameBytes == 27, "31 - field header - company id");
    static_assert(kMaxBytes == 27, "name limit");
    static_assert(kMfgDataMaxBytes == 29, "manufacturer data payload");

    // Default name: "Rina-" + last 4 hex of the 12-hex id.
    char name[kMaxBytes + 1];
    buildDefaultName("80B54EF74801", name, sizeof(name));
    require(std::string(name) == "Rina-4801", "default name for 80B54EF74801");
    require(strlen(name) == kDefaultNameBytes, "default name length");
    buildDefaultName("80B54EF48E09", name, sizeof(name));
    require(std::string(name) == "Rina-8E09", "default name for 80B54EF48E09");
    require(check(name) == C::Ok, "default name passes the policy");

    // 27 bytes: 27 ASCII, 9 CJK (3 bytes each), 6 emoji (4 bytes each).
    require(check(repeat("a", 27).c_str()) == C::Ok, "27 ASCII accepted");
    require(check(repeat("a", 28).c_str()) == C::TooManyBytes, "28 ASCII rejected");
    require(check(repeat("\xE7\x92\x83", 9).c_str()) == C::Ok, "9 CJK accepted");
    require(check(repeat("\xE7\x92\x83", 10).c_str()) == C::TooManyBytes, "10 CJK rejected");
    require(check(repeat("\xF0\x9F\x98\x80", 6).c_str()) == C::Ok, "6 emoji accepted");
    require(check(repeat("\xF0\x9F\x98\x80", 7).c_str()) == C::TooManyBytes, "7 emoji rejected");
    require(check(repeat("\xC3\xA9", 13).c_str()) == C::Ok, "13 two-byte accepted");
    require(check(repeat("\xC3\xA9", 14).c_str()) == C::TooManyBytes, "14 two-byte rejected");

    // Bad UTF-8 and control characters.
    require(check("abc\xFF") == C::BadUtf8, "invalid byte");
    require(check("\xC0\xAF") == C::BadUtf8, "overlong");
    require(check("\xED\xA0\x80") == C::BadUtf8, "surrogate");
    require(check("\xE7\x92") == C::BadUtf8, "truncated sequence");
    require(check("a\tb") == C::BadUtf8, "tab");
    require(check("a\x7F") == C::BadUtf8, "DEL");

    // Load-time cut: at a character boundary, never inside a sequence, and
    // without trailing whitespace.
    require(clamped(repeat("a", 30)) == repeat("a", 27), "cut ASCII to 27");
    require(clamped(repeat("\xE7\x92\x83", 10)) == repeat("\xE7\x92\x83", 9), "cut CJK to 9");
    require(clamped(repeat("\xF0\x9F\x98\x80", 7)) == repeat("\xF0\x9F\x98\x80", 6), "cut emoji to 6");
    require(clamped(repeat("a", 25) + "\xE7\x92\x83") == repeat("a", 25), "no split 3-byte at 27");
    require(clamped(repeat("a", 26) + " b") == repeat("a", 26), "trailing space dropped");
    require(clamped("Rina-4801") == "Rina-4801", "short name kept");

    // Scan-response manufacturer data: FF FF + the whole name.
    uint8_t mfg[kMfgDataMaxBytes];
    const uint8_t expected[] = {0xFF, 0xFF, 0x52, 0x69, 0x6E, 0x61, 0x2D, 0x34, 0x38, 0x30, 0x31};
    size_t n = encodeNameManufacturerData("Rina-4801", mfg);
    require(n == sizeof(expected) && memcmp(mfg, expected, n) == 0, "Rina-4801 payload");
    // On air: length byte 0C = type (1) + payload (11), 13 bytes in total.
    require(1 + 1 + n == 13, "Rina-4801 field is 13 bytes");
    const std::string full = repeat("\xE7\x92\x83", 9);
    n = encodeNameManufacturerData(full.c_str(), mfg);
    require(n == 29 && memcmp(mfg + 2, full.data(), 27) == 0, "27-byte name gives a 29-byte payload");
    require(2 + n == kAdvPacketBytes, "a 27-byte name fills the scan response");
    mfg[0] = 0x11;
    require(encodeNameManufacturerData(repeat("a", 28).c_str(), mfg) == 0 && mfg[0] == 0x11,
            "28 bytes refused, out untouched");

    std::cout << "device_name_policy_test: ok\n";
    return 0;
}
