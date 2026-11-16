// Text fixtures for the host cases that drive the real scroll session. Included
// by a case file after "protocol.cpp" and "stress_common.h".
//
// A fixture is a small text bitmap (lit pixels given as {row, column}) plus a
// view. Views here are deliberately narrower than the protocol's 22-column
// minimum (the session layer does not enforce it) so a timeline has only a few
// frames and the cases can address every frame by hand.
#pragma once
#include <cstdint>
#include <utility>
#include <vector>

struct TextFixture {
    uint16_t width = 0;
    uint16_t virtualWidth = 22;
    uint16_t viewportX = 0;
    std::vector<std::pair<uint8_t, uint16_t>> lit; // {row, column}
    uint16_t frameCount() const { return static_cast<uint16_t>(width + virtualWidth + 1U); }
};

// Four columns lit on row 4 (the first full-width row), no run-in: frames 0..4
// are the five distinguishable frames 4 / 3 / 2 / 1 / 0 lit LEDs.
[[maybe_unused]] static TextFixture fiveFrameFixture(uint16_t litColumns = 4) {
    TextFixture f;
    f.width = 4;
    f.virtualWidth = 0;
    for (uint16_t c = 0; c < litColumns; ++c)
        f.lit.push_back({4, c});
    return f;
}

[[maybe_unused]] static std::vector<uint8_t> fixtureBitmap(const TextFixture& f) {
    const size_t stride = (f.width + 7U) / 8U;
    std::vector<uint8_t> bitmap(MATRIX_ROWS * stride, 0);
    for (const auto& p : f.lit)
        bitmap[p.first * stride + (p.second >> 3)] |= static_cast<uint8_t>(1U << (p.second & 7));
    return bitmap;
}

// Publishes the fixture as the live text (explicit 100 ms / 10 fps timing).
[[maybe_unused]] static ScrollUploadResult publishFixture(const TextFixture& f, const char* timelineId,
                                         bool holdIfPlaying = false) {
    ScrollUploadMeta meta;
    meta.timelineId = timelineId;
    meta.uiFps = 10;
    const auto bitmap = fixtureBitmap(f);
    return scrollSessionPublishReplace(meta, bitmap.data(), f.width, f.virtualWidth, f.viewportX,
                                       true, 100, 10, holdIfPlaying);
}

// Independent statement of the position rule (column = frame - V + X + x):
// the packed frame the board must show.
[[maybe_unused]] static std::vector<uint8_t> referenceFrame(const TextFixture& f, uint32_t frame) {
    std::vector<uint8_t> out(FRAME_BYTES, 0);
    for (uint8_t y = 0; y < MATRIX_ROWS; ++y) {
        const int xStart = (22 - ROW_LENGTHS[y]) / 2;
        for (uint8_t lx = 0; lx < ROW_LENGTHS[y]; ++lx) {
            const int64_t col = static_cast<int64_t>(frame) - f.virtualWidth + f.viewportX + xStart + lx;
            bool lit = false;
            for (const auto& p : f.lit)
                lit = lit || (p.first == y && static_cast<int64_t>(p.second) == col);
            if (lit) {
                const uint16_t idx = static_cast<uint16_t>(ROW_OFFSETS[y] + lx);
                out[idx >> 3] |= static_cast<uint8_t>(1U << (idx & 7));
            }
        }
    }
    return out;
}

[[maybe_unused]] static bool frameIs(const uint8_t* bits, const TextFixture& f, uint32_t frame) {
    return memcmp(bits, referenceFrame(f, frame).data(), FRAME_BYTES) == 0;
}
