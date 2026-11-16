#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>

// Pure board-name policy shared by host regressions and the firmware
// (docs/CONNECTION_API.md "Names"). No Arduino types. The name is display
// only: nothing derives identity from it (identity is the board UUID).
namespace device_name {

// Legacy advertising budget: each packet carries at most 31 bytes, and each
// field costs 1 length byte + 1 type byte.
constexpr size_t kAdvPacketBytes = 31;
constexpr size_t kAdvFlagsField = 2 + 1;
constexpr size_t kAdvUuid128Field = 2 + 16;
// Advertisement: flags + the complete 128-bit service UUID, nothing else.
constexpr size_t kAdvMainBytes = kAdvFlagsField + kAdvUuid128Field;
static_assert(kAdvMainBytes <= kAdvPacketBytes, "advertisement over budget");

// Scan response: one manufacturer-data field, company id 0xFFFF
// (little-endian) followed by the whole name, so the name gets
// 31 - 2 (field header) - 2 (company id) = 27 bytes.
constexpr uint16_t kCompanyId = 0xFFFF;
constexpr size_t kScanRspNameBytes = kAdvPacketBytes - 2 - 2;
constexpr size_t kMfgDataMaxBytes = 2 + kScanRspNameBytes;

// One hard limit for a user-set name: at most 27 UTF-8 bytes (27 ASCII,
// 9 CJK, 6 emoji). A name is never longer than what is broadcast whole.
// The app mirrors it (RinaLinkConstants.maxDeviceNameBytes).
constexpr size_t kMaxBytes = 27;
static_assert(kMaxBytes == kScanRspNameBytes, "the name must fit the scan response whole");

// Default name: "Rina-" + last 4 hex of the 12-hex board id ("Rina-4801").
constexpr char kDefaultPrefix[] = "Rina-";
constexpr size_t kDefaultNameBytes = sizeof(kDefaultPrefix) - 1 + 4;
static_assert(kDefaultNameBytes <= kMaxBytes, "default name over the limit");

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

enum class Check { Ok, BadUtf8, TooManyBytes };

// Classifies an already-trimmed, non-empty name.
inline Check check(const char* name) {
    if (!isValidUtf8(name))
        return Check::BadUtf8;
    if (strlen(name) > kMaxBytes)
        return Check::TooManyBytes;
    return Check::Ok;
}

inline bool isTrimSpace(char c) {
    return c == ' ' || c == '\t' || c == '\n' || c == '\v' || c == '\f' || c == '\r';
}

// Byte length of the longest prefix of valid UTF-8 `s` within kMaxBytes, cut
// at a character boundary, without trailing whitespace.
inline size_t clampedLen(const char* s) {
    size_t keep = utf8SafePrefixLen(s, kMaxBytes);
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

// Scan-response manufacturer data: FF FF + the whole name. Returns the
// payload length, or 0 (out untouched) when the name is over kMaxBytes.
inline size_t encodeNameManufacturerData(const char* name, uint8_t out[kMfgDataMaxBytes]) {
    const size_t len = name == nullptr ? 0 : strlen(name);
    if (len > kMaxBytes)
        return 0;
    out[0] = static_cast<uint8_t>(kCompanyId & 0xFF);
    out[1] = static_cast<uint8_t>(kCompanyId >> 8);
    memcpy(out + 2, name, len);
    return 2 + len;
}

} // namespace device_name
