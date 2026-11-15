#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>

// Pure board-name policy shared by host regressions and the firmware
// (docs/RINALINK_PROTOCOL_V1.md §1.1, §3.4). No Arduino types.
namespace device_name {

// One hard limit for a user-set name: at most 16 Unicode code points AND at
// most 32 UTF-8 bytes. The app mirrors both (RinaLinkConstants).
constexpr size_t kMaxChars = 16;
constexpr size_t kMaxBytes = 32;

// Default BLE name: "Rina-" + last 4 hex of the 12-hex board id ("Rina-4801").
constexpr char kDefaultPrefix[] = "Rina-";
constexpr size_t kDefaultNameBytes = sizeof(kDefaultPrefix) - 1 + 4;

// Legacy advertising budget: each packet carries at most 31 bytes, and each
// field costs 1 length byte + 1 type byte.
constexpr size_t kAdvPacketBytes = 31;
constexpr size_t kAdvFlagsField = 2 + 1;
constexpr size_t kAdvUuid128Field = 2 + 16;
// Manufacturer data payload: company id 0xFFFF (little-endian) + 6 id bytes.
constexpr uint16_t kCompanyId = 0xFFFF;
constexpr size_t kMfgDataBytes = 2 + 6;
constexpr size_t kAdvMfgField = 2 + kMfgDataBytes;
// The main advertisement holds flags + service UUID + id: exactly full.
constexpr size_t kAdvMainBytes = kAdvFlagsField + kAdvUuid128Field + kAdvMfgField;
static_assert(kAdvMainBytes <= kAdvPacketBytes, "main advertisement over budget");
// The scan response holds the name alone: up to 29 bytes go on air (also
// within the 31-byte GAP device-name limit). A longer name (30-32 bytes) is
// broadcast cut at a character boundary and marked incomplete.
constexpr size_t kAdvNameMaxBytes = kAdvPacketBytes - 2;

// Longest prefix of `s` that is <= maxBytes and does not split a UTF-8
// sequence. Returns the byte length to keep.
inline size_t utf8SafePrefixLen(const char* s, size_t maxBytes) {
    const size_t len = strlen(s);
    if (len <= maxBytes)
        return len;
    size_t cut = maxBytes;
    // Walk back off any continuation byte (0b10xxxxxx) to the lead byte.
    while (cut > 0 && (static_cast<unsigned char>(s[cut]) & 0xC0) == 0x80)
        --cut;
    return cut;
}

// Strict UTF-8 validation. Rejects overlong forms, surrogates, >U+10FFFF and
// control characters, so a bad name is never advertised or persisted.
inline bool isValidUtf8(const char* s) {
    const unsigned char* p = reinterpret_cast<const unsigned char*>(s);
    while (*p) {
        const unsigned char c = *p;
        uint32_t cp;
        int extra;
        if (c < 0x80) { cp = c; extra = 0; }
        else if ((c & 0xE0) == 0xC0) { cp = c & 0x1F; extra = 1; }
        else if ((c & 0xF0) == 0xE0) { cp = c & 0x0F; extra = 2; }
        else if ((c & 0xF8) == 0xF0) { cp = c & 0x07; extra = 3; }
        else return false;
        ++p;
        for (int i = 0; i < extra; i++) {
            if ((*p & 0xC0) != 0x80)
                return false;
            cp = (cp << 6) | (*p & 0x3F);
            ++p;
        }
        if (extra == 1 && cp < 0x80) return false;
        if (extra == 2 && cp < 0x800) return false;
        if (extra == 3 && cp < 0x10000) return false;
        if (cp > 0x10FFFF) return false;
        if (cp >= 0xD800 && cp <= 0xDFFF) return false;
        // Control characters would render as garbage in the app's device list.
        if (cp < 0x20 || cp == 0x7F) return false;
    }
    return true;
}

// Code points in valid UTF-8 (every byte that is not a continuation byte).
inline size_t codePointCount(const char* s) {
    size_t n = 0;
    for (const unsigned char* p = reinterpret_cast<const unsigned char*>(s); *p; ++p)
        if ((*p & 0xC0) != 0x80)
            ++n;
    return n;
}

enum class Check { Ok, BadUtf8, TooManyChars, TooManyBytes };

// Classifies an already-trimmed, non-empty name. Characters are checked
// before bytes, as in the app.
inline Check check(const char* name) {
    if (!isValidUtf8(name))
        return Check::BadUtf8;
    if (codePointCount(name) > kMaxChars)
        return Check::TooManyChars;
    if (strlen(name) > kMaxBytes)
        return Check::TooManyBytes;
    return Check::Ok;
}

inline bool isTrimSpace(char c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\v' || c == '\f' || c == '\r';
}

// Byte length of the longest prefix of valid UTF-8 `s` within both limits,
// cut at a character boundary, without trailing whitespace.
inline size_t clampedLen(const char* s, size_t maxChars = kMaxChars, size_t maxBytes = kMaxBytes) {
    size_t keep = 0;
    size_t chars = 0;
    const size_t len = strlen(s);
    while (keep < len) {
        size_t next = keep + 1;
        while (next < len && (static_cast<unsigned char>(s[next]) & 0xC0) == 0x80)
            ++next;
        if (chars + 1 > maxChars || next > maxBytes)
            break;
        keep = next;
        ++chars;
    }
    while (keep > 0 && isTrimSpace(s[keep - 1]))
        --keep;
    return keep;
}

// "Rina-" + last 4 characters of the 12-hex id into `out` (NUL-terminated).
inline void buildDefaultName(const char* id, char* out, size_t outLen) {
    if (out == nullptr || outLen == 0)
        return;
    const size_t idLen = id == nullptr ? 0 : strlen(id);
    const char* tail = idLen >= 4 ? id + idLen - 4 : (id == nullptr ? "" : id);
    size_t n = 0;
    for (const char* p = kDefaultPrefix; *p && n + 1 < outLen; ++p)
        out[n++] = *p;
    for (const char* p = tail; *p && n + 1 < outLen; ++p)
        out[n++] = *p;
    out[n] = '\0';
}

inline int hexNibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    return -1;
}

// Manufacturer data payload for the 12-hex id: FF FF + the 6 id bytes in MAC
// order. Returns false (out untouched) unless `id` is exactly 12 hex digits.
inline bool encodeBoardIdManufacturerData(const char* id, uint8_t out[kMfgDataBytes]) {
    if (id == nullptr || strlen(id) != 12)
        return false;
    uint8_t bytes[6];
    for (size_t i = 0; i < 6; ++i) {
        const int hi = hexNibble(id[2 * i]);
        const int lo = hexNibble(id[2 * i + 1]);
        if (hi < 0 || lo < 0)
            return false;
        bytes[i] = static_cast<uint8_t>((hi << 4) | lo);
    }
    out[0] = static_cast<uint8_t>(kCompanyId & 0xFF);
    out[1] = static_cast<uint8_t>(kCompanyId >> 8);
    memcpy(out + 2, bytes, sizeof(bytes));
    return true;
}

// Bytes of `name` that go on air (scan response and GAP device name).
inline size_t broadcastNameLen(const char* name) {
    return utf8SafePrefixLen(name, kAdvNameMaxBytes);
}

} // namespace device_name
