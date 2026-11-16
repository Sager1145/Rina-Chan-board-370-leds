#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>

// Board UUID (docs/CONNECTION_API.md "Identity"): a UUIDv5 (RFC 9562 §5.5) of
// the 12 uppercase hex digits of the Bluetooth MAC under one fixed namespace.
// Pure and self-contained (own SHA-1, no Arduino or mbedtls) so the firmware
// and the host test run the same code.
namespace board_uuid {

// RINALINK_BOARD_NS = 6bd243d5-8351-510a-b9d3-93d0c30045cb, which is
// uuid5(NAMESPACE_DNS, "board.rinalink"). Pinned as a literal, never recomputed.
constexpr uint8_t kNamespace[16] = {
    0x6b, 0xd2, 0x43, 0xd5, 0x83, 0x51, 0x51, 0x0a,
    0xb9, 0xd3, 0x93, 0xd0, 0xc3, 0x00, 0x45, 0xcb,
};

// Lowercase, hyphenated: 36 characters + NUL.
constexpr size_t kTextBytes = 37;

class Sha1 {
public:
    void update(const uint8_t* data, size_t len) {
        for (size_t i = 0; i < len; ++i) {
            mBlock[mBlockLen++] = data[i];
            if (mBlockLen == 64) {
                compress();
                mBlockLen = 0;
            }
        }
        mTotalBytes += len;
    }

    void finish(uint8_t out[20]) {
        const uint64_t bits = mTotalBytes * 8;
        const uint8_t pad = 0x80;
        update(&pad, 1);
        const uint8_t zero = 0;
        while (mBlockLen != 56)
            update(&zero, 1);
        uint8_t length[8];
        for (int i = 0; i < 8; ++i)
            length[i] = static_cast<uint8_t>(bits >> (56 - 8 * i));
        update(length, 8);
        for (int i = 0; i < 5; ++i) {
            out[4 * i] = static_cast<uint8_t>(mH[i] >> 24);
            out[4 * i + 1] = static_cast<uint8_t>(mH[i] >> 16);
            out[4 * i + 2] = static_cast<uint8_t>(mH[i] >> 8);
            out[4 * i + 3] = static_cast<uint8_t>(mH[i]);
        }
    }

private:
    static uint32_t rol(uint32_t v, int n) { return (v << n) | (v >> (32 - n)); }

    void compress() {
        uint32_t w[80];
        for (int i = 0; i < 16; ++i)
            w[i] = (static_cast<uint32_t>(mBlock[4 * i]) << 24) |
                   (static_cast<uint32_t>(mBlock[4 * i + 1]) << 16) |
                   (static_cast<uint32_t>(mBlock[4 * i + 2]) << 8) |
                   static_cast<uint32_t>(mBlock[4 * i + 3]);
        for (int i = 16; i < 80; ++i)
            w[i] = rol(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1);
        uint32_t a = mH[0], b = mH[1], c = mH[2], d = mH[3], e = mH[4];
        for (int i = 0; i < 80; ++i) {
            uint32_t f, k;
            if (i < 20) { f = (b & c) | (~b & d); k = 0x5A827999; }
            else if (i < 40) { f = b ^ c ^ d; k = 0x6ED9EBA1; }
            else if (i < 60) { f = (b & c) | (b & d) | (c & d); k = 0x8F1BBCDC; }
            else { f = b ^ c ^ d; k = 0xCA62C1D6; }
            const uint32_t t = rol(a, 5) + f + e + k + w[i];
            e = d; d = c; c = rol(b, 30); b = a; a = t;
        }
        mH[0] += a; mH[1] += b; mH[2] += c; mH[3] += d; mH[4] += e;
    }

    uint32_t mH[5] = {0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0};
    uint8_t mBlock[64] = {};
    size_t mBlockLen = 0;
    uint64_t mTotalBytes = 0;
};

// UUIDv5 of `name` (len bytes, hashed as is) under `ns`, written to `out` as
// lowercase hyphenated text.
inline void formatUuidV5(const uint8_t ns[16], const char* name, size_t len, char out[kTextBytes]) {
    Sha1 sha;
    sha.update(ns, 16);
    sha.update(reinterpret_cast<const uint8_t*>(name), len);
    uint8_t digest[20];
    sha.finish(digest);
    digest[6] = static_cast<uint8_t>((digest[6] & 0x0F) | 0x50);
    digest[8] = static_cast<uint8_t>((digest[8] & 0x3F) | 0x80);
    static const char kHex[] = "0123456789abcdef";
    size_t n = 0;
    for (int i = 0; i < 16; ++i) {
        if (i == 4 || i == 6 || i == 8 || i == 10)
            out[n++] = '-';
        out[n++] = kHex[digest[i] >> 4];
        out[n++] = kHex[digest[i] & 0x0F];
    }
    out[n] = '\0';
}

} // namespace board_uuid
