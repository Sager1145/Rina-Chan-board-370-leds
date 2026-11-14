#include "led_renderer.h"
#include "state.h"
#include "sync.h"
#include "scroll.h"
#include "utils.h"
#include "button_animations.h"
#include "serial_log.h"
#include "led_driver.h"
#include "group_math.h"
#include <esp_timer.h>

static uint16_t logicalToPhysicalMap[LED_COUNT] = {};
static portMUX_TYPE ledRenderRequestMux = portMUX_INITIALIZER_UNLOCKED;
static volatile bool ledRenderRequested = false;
static uint32_t lastLedShowUs = 0;

// --- Presented-frame telemetry --------------------------------------------------------------
// pendingPresentationContext is set just before a frame is rendered (scroll tick / start / step);
// renderCurrentFrameToLedStrip() consumes it and, after the LED latch, stores latestPresentedSample.
static portMUX_TYPE ledPresentationMux = portMUX_INITIALIZER_UNLOCKED;
static LedPresentationContext pendingPresentationContext;
static uint32_t presentationContextGeneration = 0;
static LedPresentedSample latestPresentedSample;
static uint32_t presentedSeq = 0;
static uint32_t scrollAdvanceSeq = 0;

void setPendingLedPresentationContext(const LedPresentationContext& ctx) {
    portENTER_CRITICAL(&ledPresentationMux);
    pendingPresentationContext = ctx;
    ++presentationContextGeneration;
    portEXIT_CRITICAL(&ledPresentationMux);
}

static LedPresentationContext consumePendingLedPresentationContext(uint32_t& generation) {
    LedPresentationContext ctx;
    portENTER_CRITICAL(&ledPresentationMux);
    ctx = pendingPresentationContext;
    generation = presentationContextGeneration;
    pendingPresentationContext = LedPresentationContext{};
    portEXIT_CRITICAL(&ledPresentationMux);
    return ctx;
}

// Publish a presented sample for a frame whose identity was known (ctx.valid). Plain renders
// without a context (brightness/color refreshes, queue flushes) are intentionally skipped so a
// stray refresh can never clobber the last good scroll sample the app is tracking.
static void publishLedPresentedSample(const LedPresentationContext& ctx,
                                      uint64_t renderStartUs, uint64_t renderEndUs) {
    if (!ctx.valid)
        return;

    LedPresentedSample sample;
    sample.valid = true;
    sample.presentedSeq = ++presentedSeq;
    if (ctx.source == LedPresentationSource::ScrollTick)
        ++scrollAdvanceSeq;
    sample.scrollAdvanceSeq = scrollAdvanceSeq;
    sample.source = ctx.source;
    strlcpy(sample.timelineId, ctx.timelineId, sizeof(sample.timelineId));
    sample.presentedFrameIndex = ctx.frameIndex;
    sample.presentedFrameCount = ctx.frameCount;
    sample.nominalIntervalMs = ctx.nominalIntervalMs;
    sample.uiFps = ctx.uiFps;
    sample.firmwareScrollActive = ctx.firmwareScrollActive;
    sample.firmwareScrollPaused = ctx.firmwareScrollPaused;
    sample.userPaused = ctx.userPaused;
    sample.systemPaused = ctx.systemPaused;
    sample.rateEligible = ctx.rateEligible;
    sample.renderStartUs = renderStartUs;
    sample.presentedAtUs = renderEndUs;
    sample.renderDurationUs = static_cast<uint32_t>(renderEndUs - renderStartUs);
    strlcpy(sample.reason, ctx.reason, sizeof(sample.reason));

    portENTER_CRITICAL(&ledPresentationMux);
    latestPresentedSample = sample;
    portEXIT_CRITICAL(&ledPresentationMux);

    // No touchRuntimeState(): per-frame telemetry must not bump the UI state version.
    // TRACE-only, rate-limited to <=1/sec.
    static uint32_t sLastPresentLogMs = 0;
    if (rinaLogShouldEmit(RINA_LOG_TRACE) && rinaLogRateReady(sLastPresentLogMs, 1000)) {
        RLOG_TRACE("LED", "event=present seq=%lu source=%s idx=%u/%u dur_us=%lu eligible=%d",
                   static_cast<unsigned long>(sample.presentedSeq),
                   ledPresentationSourceName(sample.source),
                   static_cast<unsigned>(sample.presentedFrameIndex),
                   static_cast<unsigned>(sample.presentedFrameCount),
                   static_cast<unsigned long>(sample.renderDurationUs),
                   sample.rateEligible ? 1 : 0);
    }
}

LedPresentedSample readLedPresentedSample() {
    LedPresentedSample sample;
    portENTER_CRITICAL(&ledPresentationMux);
    sample = latestPresentedSample;
    portEXIT_CRITICAL(&ledPresentationMux);
    return sample;
}

struct QueuedPackedFrame {
    uint8_t bits[FRAME_BYTES] = {};
    char reason[PACKED_FRAME_REASON_CHARS] = "";
};

static QueuedPackedFrame packedFrameSlot;
static uint8_t packedFrameQueueCount = 0;
static uint32_t lastPackedFrameApplyMs = 0;

static uint16_t logicalToPhysicalLedIndex(uint16_t logicalIndex) {
    if (logicalIndex >= LED_COUNT)
        return logicalIndex;
    if (!SERPENTINE_WIRING)
        return logicalIndex;

    for (uint8_t row = 0; row < MATRIX_ROWS; ++row) {
        const uint16_t rowStart = ROW_OFFSETS[row];
        const uint8_t rowLength = ROW_LENGTHS[row];
        if (logicalIndex < rowStart || logicalIndex >= rowStart + rowLength)
            continue;
        const uint16_t localX = logicalIndex - rowStart;
        const bool reverseRow = SERPENTINE_ODD_ROWS_REVERSED && ((row & 1U) != 0);
        return reverseRow ? rowStart + (rowLength - 1U - localX) : logicalIndex;
    }
    return logicalIndex;
}

static bool packedFrameRateReady(uint32_t now) {
    return lastPackedFrameApplyMs == 0 || millisElapsed(now, lastPackedFrameApplyMs, PACKED_FRAME_MIN_INTERVAL_MS);
}

static void copyText(char* out, size_t outSize, const char* input) {
    strlcpy(out, input ? input : "", outSize);
}

bool validatePackedFrame(const uint8_t* packedBits, String& error) {
    if (!packedBits) {
        error = "packed frame is null";
        return false;
    }
    const uint16_t usedBitsInLastByte = LED_COUNT & 7U;
    if (usedBitsInLastByte != 0) {
        const uint8_t validMask = static_cast<uint8_t>((1U << usedBitsInLastByte) - 1U);
        if ((packedBits[FRAME_BYTES - 1] & static_cast<uint8_t>(~validMask)) != 0) {
            error = "packed frame has non-zero unused bits";
            return false;
        }
    }
    return true;
}

static void publishPackedFrameNow(const uint8_t* packedBits, const char* reason,
                                   const LedPresentationContext* ctx = nullptr) {
    withFrameLock([&]() {
        setPendingLedPresentationContext(ctx ? *ctx : LedPresentationContext{});
        memcpy(runtimeFrameBits(), packedBits, FRAME_BYTES);
        strlcpy(runtimeState().lastReason, reason ? reason : "", sizeof(runtimeState().lastReason));
        ++runtimeState().framesAccepted;
        touchRuntimeState();
        showCurrentFrameNoLock();
    });
    lastPackedFrameApplyMs = millis();
}

static void enqueuePackedFrame(const uint8_t* packedBits, const String& reason) {
    if (!packedBits)
        return;
    const uint32_t now = millis();
    if (packedFrameQueueCount == 0 && packedFrameRateReady(now)) {
        publishPackedFrameNow(packedBits, reason.c_str());
        return;
    }
    // Interactive preview has one pending slot: retain the newest desired
    // frame instead of replaying obsolete faces after a burst of commands.
    runtimeState().framesDropped += packedFrameQueueCount;
    packedFrameQueueCount = 1;
    memcpy(packedFrameSlot.bits, packedBits, FRAME_BYTES);
    copyText(packedFrameSlot.reason, sizeof(packedFrameSlot.reason), reason.c_str());
    ++runtimeState().framesQueued;
}

void initLedIndexMap() {
    for (uint16_t logical = 0; logical < LED_COUNT; ++logical)
        logicalToPhysicalMap[logical] = logicalToPhysicalLedIndex(logical);
}

void requestLedRender() {
    portENTER_CRITICAL_SAFE(&ledRenderRequestMux);
    ledRenderRequested = true;
    portEXIT_CRITICAL_SAFE(&ledRenderRequestMux);
    notifyScrollRenderTask();
}

bool consumeLedRenderRequest() {
    bool requested = false;
    portENTER_CRITICAL(&ledRenderRequestMux);
    requested = ledRenderRequested;
    ledRenderRequested = false;
    portEXIT_CRITICAL(&ledRenderRequestMux);
    return requested;
}

void showCurrentFrameNoLock() { requestLedRender(); }

static void setFrameBit(uint16_t index, bool on) {
    if (index >= LED_COUNT)
        return;
    const uint16_t byteIndex = index >> 3;
    const uint8_t bitMask = 1U << (index & 7U);
    if (on)
        runtimeFrameBits()[byteIndex] |= bitMask;
    else
        runtimeFrameBits()[byteIndex] &= ~bitMask;
}

static bool packedFrameBit(const uint8_t* bits, uint16_t index) {
    if (!bits || index >= LED_COUNT)
        return false;
    return (bits[index >> 3] & (1U << (index & 7U))) != 0;
}

static uint16_t countLitLeds(const uint8_t* bits) {
    uint16_t lit = 0;
    for (uint16_t byteIndex = 0; byteIndex < FRAME_BYTES; ++byteIndex) {
        uint8_t value = bits[byteIndex];
        const uint16_t firstBit = static_cast<uint16_t>(byteIndex) << 3;
        if (firstBit + 8U > LED_COUNT) {
            const uint8_t validBits = static_cast<uint8_t>(LED_COUNT - firstBit);
            value &= static_cast<uint8_t>((1U << validBits) - 1U);
        }
        lit += static_cast<uint16_t>(__builtin_popcount(value));
    }
    return lit;
}

FrameStateSnapshot readFrameStateSnapshot() {
    FrameStateSnapshot s;
    withFrameLock([&]() {
        strlcpy(s.colorHex, runtimeState().colorHex.c_str(), sizeof(s.colorHex));
        s.brightness = runtimeState().brightness;
        strlcpy(s.lastReason, runtimeState().lastReason, sizeof(s.lastReason));
        s.litLeds = countLitLeds(runtimeFrameBits());
        s.framesAccepted = runtimeState().framesAccepted;
    });
    return s;
}

// Hint LED (see setHintLed). Guarded by the frame lock, like the rest of what the render pass snapshots.
static int16_t g_hintLed = -1;
static int16_t g_hintMirrorLed = -1;
static uint8_t g_hintOwnerSlot = 0xFF;

// Identify overlay (board group v1, §1.2). Guarded by the frame lock, same as
// the hint LED above; self-expiry is checked against esp_timer_get_time() at
// the top of renderCurrentFrameToLedStrip() on every render pass.
static int16_t g_identifyNumber = -1;
static uint64_t g_identifyExpireAtUs = 0;

void setIdentifyOverlay(int number, int ttlMs) {
    withFrameLock([&]() {
        if (ttlMs <= 0) {
            g_identifyNumber = -1;
            g_identifyExpireAtUs = 0;
        } else {
            g_identifyNumber = static_cast<int16_t>(number);
            g_identifyExpireAtUs = static_cast<uint64_t>(esp_timer_get_time()) +
                                   static_cast<uint64_t>(ttlMs) * 1000ULL;
        }
        showCurrentFrameNoLock();
    });
}

bool identifyOverlayExpiryDue(uint64_t nowUs) {
    bool due = false;
    withFrameLock([&]() {
        due = (g_identifyNumber >= 0 && nowUs >= g_identifyExpireAtUs);
    });
    return due;
}

// Consistency note (C3): this function is NOT reentrant — `overlayRgb`,
// `lastAppliedBrightness` and `lastLedShowUs` are unguarded statics. It is safe only
// because its callers are mutually exclusive by construction:
//   - setup() calls it once, BEFORE the Core 1 render task starts;
//   - after startScrollRenderTask(), ONLY the Core 1 task calls it;
//   - the Core 0 loop calls it ONLY when the render task did not start, in which case the
//     Core 1 task was never started.
// Do not add new call sites without revisiting this invariant.
void renderCurrentFrameToLedStrip() {
    LedPresentationContext ctx;
    uint32_t contextGeneration = 0;
    uint8_t localFrame[FRAME_BYTES];
    static uint8_t overlayRgb[LED_COUNT * 3];
    uint8_t brightness = DEFAULT_BRIGHTNESS;
    uint8_t colorR = 0, colorG = 0, colorB = 0;
    int16_t hint = -1;
    int16_t hintMirror = -1;
    int16_t identifyNumber = -1;
    const uint64_t identifyNowUs = static_cast<uint64_t>(esp_timer_get_time());
    withFrameLock([&]() {
        ctx = consumePendingLedPresentationContext(contextGeneration);
        hint = g_hintLed;
        hintMirror = g_hintMirrorLed;
        // Self-expiry: a call to renderCurrentFrameToLedStrip() after ttlMs has
        // elapsed clears the overlay itself, independent of any client
        // connection (§1.2). This function only runs when the scroll render
        // task actually decides to render a frame (scroll tick, main-task
        // render request, or an identify-overlay expiry it detected itself via
        // identifyOverlayExpiryDue()) -- NOT on every ~1 ms task wakeup. On a
        // static screen with nothing else changing, identifyOverlayExpiryDue()
        // is what forces that render pass so the overlay still clears promptly.
        if (g_identifyNumber >= 0 && identifyNowUs >= g_identifyExpireAtUs) {
            g_identifyNumber = -1;
            g_identifyExpireAtUs = 0;
        }
        identifyNumber = g_identifyNumber;
        memcpy(localFrame, runtimeFrameBits(), FRAME_BYTES);
        brightness = runtimeState().brightness;
        colorR = runtimeState().colorR;
        colorG = runtimeState().colorG;
        colorB = runtimeState().colorB;
    });
    const uint32_t nowUs = micros();
    if (lastLedShowUs != 0) {
        const uint32_t elapsedUs = nowUs - lastLedShowUs;
        if (elapsedUs < LED_RENDER_MIN_GAP_US)
            delayMicroseconds(LED_RENDER_MIN_GAP_US - elapsedUs);
    }
    static uint8_t lastAppliedBrightness = DEFAULT_BRIGHTNESS;
    if (brightness != lastAppliedBrightness) {
        leddrv::setBrightness(brightness);
        lastAppliedBrightness = brightness;
    }
    const bool overlayActive = copyButtonAnimationOverlay(overlayRgb, LED_COUNT);
    // Priority: identify > hint > button overlay > content (§1.2). While
    // identify is shown, the hint and button overlay are not drawn.
    if (identifyNumber >= 0) {
        for (uint16_t logical = 0; logical < LED_COUNT; ++logical)
            leddrv::setPixel(logicalToPhysicalMap[logical], 0, 0, 0);
        for (uint8_t gy = 0; gy < MATRIX_ROWS; ++gy) {
            for (uint8_t gx = 0; gx < 22; ++gx) {
                if (!group_math::identifyDigitPixelLit(static_cast<uint8_t>(identifyNumber), gx, gy))
                    continue;
                uint16_t logicalIndex = 0;
                if (!group_math::gridCellToLogicalIndex(gx, gy, 22, ROW_LENGTHS, ROW_OFFSETS,
                                                        MATRIX_ROWS, logicalIndex))
                    continue; // cells outside the board's valid range are skipped
                leddrv::setPixel(logicalToPhysicalMap[logicalIndex], colorR, colorG, colorB);
            }
        }
        // A replaced frame, not a clean scroll/content frame.
        ctx.rateEligible = false;
    } else if (overlayActive) {
        for (uint16_t logical = 0; logical < LED_COUNT; ++logical) {
            const uint16_t offset = logical * 3U;
            leddrv::setPixel(logicalToPhysicalMap[logical], overlayRgb[offset], overlayRgb[offset + 1], overlayRgb[offset + 2]);
        }
        // An overlay (e.g. button animation) is covering the scroll frame, so this latch does
        // not represent a clean scroll frame — never let it drive fps estimation.
        ctx.rateEligible = false;
    } else {
        for (uint16_t logical = 0; logical < LED_COUNT; ++logical) {
            if (packedFrameBit(localFrame, logical))
                leddrv::setPixel(logicalToPhysicalMap[logical], colorR, colorG, colorB);
            else
                leddrv::setPixel(logicalToPhysicalMap[logical], 0, 0, 0);
        }
    }
    // A hint covers the selected content or button overlay, except identify.
    if (identifyNumber < 0) {
        // Half the colour is half the PWM duty at the same global brightness.
        // A channel that is on never halves to off, or a very dim colour would
        // show the hint as a dark LED.
        if (hint >= 0 && hint < static_cast<int16_t>(LED_COUNT)) {
            const auto half = [](uint8_t v) -> uint8_t { return v ? static_cast<uint8_t>((v + 1) / 2) : 0; };
            leddrv::setPixel(logicalToPhysicalMap[hint], half(colorR), half(colorG), half(colorB));
            if (hintMirror >= 0 && hintMirror < static_cast<int16_t>(LED_COUNT))
                leddrv::setPixel(logicalToPhysicalMap[hintMirror], half(colorR), half(colorG), half(colorB));
            // Not a clean frame of whatever timeline is playing.
            ctx.rateEligible = false;
        }
    }
    delayMicroseconds(LED_SIGNAL_RESET_US);
    const uint64_t renderStartUs = static_cast<uint64_t>(esp_timer_get_time());
    const bool presented = withHardwareBusLock([]() { return leddrv::refresh(); });
    const uint64_t renderEndUs = static_cast<uint64_t>(esp_timer_get_time());
    lastLedShowUs = micros();
    // The LED has now actually latched this frame: record it as the presented sample.
    if (presented)
        publishLedPresentedSample(ctx, renderStartUs, renderEndUs);
    else if (leddrv::ready()) {
        // Requeue the exact failed frame identity only while its publication
        // still owns the pixels. A newer frame (including an untracked manual
        // frame) increments this generation and must keep its own context.
        portENTER_CRITICAL(&ledPresentationMux);
        if (presentationContextGeneration == contextGeneration)
            pendingPresentationContext = ctx;
        portEXIT_CRITICAL(&ledPresentationMux);
        requestLedRender();
    }
    delayMicroseconds(LED_SIGNAL_RESET_US);
}

void ledStripBegin() {
    leddrv::begin();
    leddrv::setBrightness(DEFAULT_BRIGHTNESS);
    leddrv::clear();
    delayMicroseconds(LED_SIGNAL_RESET_US);
    withHardwareBusLock([]() { leddrv::refresh(); });
    lastLedShowUs = micros();
    delayMicroseconds(LED_SIGNAL_RESET_US);
}

bool applyPackedFrameQueued(const uint8_t* packedBits, const String& reason, String& error) {
    if (!validatePackedFrame(packedBits, error)) {
        ++runtimeState().framesRejected;
        touchRuntimeStateSlow();
        return false;
    }
    enqueuePackedFrame(packedBits, reason);
    // Per-frame path: TRACE only, rate-limited, and countLitLeds only when printed.
    if (rinaLogShouldEmit(RINA_LOG_TRACE)) {
        static uint32_t sLast = 0;
        static uint32_t sSuppressed = 0;
        if (rinaLogRateReadyCount(sLast, 1000, sSuppressed)) {
            char reasonTok[41];
            RLOG_TRACE("LED", "event=apply_packed reason=%.40s lit=%u brightness=%u suppressed=%lu",
                       rinaLogToken(reasonTok, sizeof(reasonTok), reason.c_str()), static_cast<unsigned>(countLitLeds(packedBits)),
                       runtimeState().brightness, static_cast<unsigned long>(sSuppressed));
            sSuppressed = 0;
        }
    }
    return true;
}

void applyPackedFrameImmediate(const uint8_t* packedBits, const String& reason,
                               const LedPresentationContext* ctx) {
    if (!packedBits)
        return;
    String error;
    if (!validatePackedFrame(packedBits, error))
        return;
    // Hand the renderer the precise identity of this frame (scroll start/step) inside the same
    // frame-lock critical section that installs the bits, so the resulting presented sample
    // always carries the right frame index.
    clearQueuedPackedFrames();
    publishPackedFrameNow(packedBits, reason.c_str(), ctx);
    if (rinaLogShouldEmit(RINA_LOG_DEBUG)) {
        char reasonTok[41];
        RLOG_DEBUG("LED", "event=apply_immediate reason=%.40s lit=%u brightness=%u",
                   rinaLogToken(reasonTok, sizeof(reasonTok), reason.c_str()),
                   static_cast<unsigned>(countLitLeds(packedBits)), runtimeState().brightness);
    }
}

void applyBlankFrame(const String& reason) {
    setRuntimeOutputMode("control");
    uint8_t blank[FRAME_BYTES] = {};
    clearQueuedPackedFrames();
    publishPackedFrameNow(blank, reason.c_str());
    char reasonTok[41];
    RLOG_INFO("LED", "event=clear reason=%.40s lit=0 bytes=%u", rinaLogToken(reasonTok, sizeof(reasonTok), reason.c_str()),
              static_cast<unsigned>(FRAME_BYTES));
}

void servicePackedFrameQueue() {
    if (packedFrameQueueCount == 0)
        return;
    const uint32_t now = millis();
    if (!packedFrameRateReady(now))
        return;
    QueuedPackedFrame& item = packedFrameSlot;
    packedFrameQueueCount = 0;
    ++runtimeState().framesDequeued;
    publishPackedFrameNow(item.bits, item.reason);
}

void clearQueuedPackedFrames() {
    if (packedFrameQueueCount == 0)
        return;
    runtimeState().framesDropped += packedFrameQueueCount;
    packedFrameQueueCount = 0;
}

uint8_t queuedPackedFrameCount() { return packedFrameQueueCount; }

void setColorStateNoRender(const String& input) {
    uint8_t r, g, b;
    if (!parseColorHex(input, r, g, b))
        return;
    runtimeState().colorHex = formatColorHex(r, g, b);
    runtimeState().colorR = r;
    runtimeState().colorG = g;
    runtimeState().colorB = b;
}

bool setColor(const String& input, String& error) {
    uint8_t r, g, b;
    if (!parseColorHex(input, r, g, b)) {
        error = "color must be #RRGGBB or RRGGBB (hex)";
        return false;
    }
    const String colorHex = formatColorHex(r, g, b);
#if ENABLE_SERIAL_DIAGNOSTICS
    const bool colorChanged = runtimeState().colorHex != colorHex;
    char oldColor[12];
    snprintf(oldColor, sizeof(oldColor), "%s", runtimeState().colorHex.c_str());
#endif
    withFrameLock([&]() {
        runtimeState().colorHex = colorHex;
        runtimeState().colorR = r;
        runtimeState().colorG = g;
        runtimeState().colorB = b;
        touchRuntimeStateSlow();
        showCurrentFrameNoLock();
    });
#if ENABLE_SERIAL_DIAGNOSTICS
    if (colorChanged) {
        // Colour drags arrive at ~8 Hz: 1 INFO line/s, the PROTO result logs the final value.
        static uint32_t sColorLast = 0;
        static uint32_t sColorSup = 0;
        if (rinaLogRateReadyCount(sColorLast, 1000, sColorSup)) {
            RLOG_INFO("LED", "event=color from=%s to=%s origin=%.32s sup=%lu", oldColor, colorHex.c_str(),
                      rinaLogOrigin(), static_cast<unsigned long>(sColorSup));
            sColorSup = 0;
        }
    }
#endif
    return true;
}

bool setHintLed(int led, int mirror, uint8_t ownerSlot, String& error) {
    if (led < -1 || led >= static_cast<int>(LED_COUNT)) {
        error = "led must be -1 or 0.." + String(LED_COUNT - 1);
        return false;
    }
    if (mirror < -1 || mirror >= static_cast<int>(LED_COUNT)) {
        error = "mirror must be -1 or 0.." + String(LED_COUNT - 1);
        return false;
    }
    if (led < 0 || mirror == led)
        mirror = -1;
    withFrameLock([&]() {
        if (g_hintLed == led && g_hintMirrorLed == mirror && (led < 0 || g_hintOwnerSlot == ownerSlot))
            return;
        g_hintLed = static_cast<int16_t>(led);
        g_hintMirrorLed = static_cast<int16_t>(mirror);
        g_hintOwnerSlot = led < 0 ? 0xFF : ownerSlot;
        showCurrentFrameNoLock();
    });
    return true;
}

void clearHintLedOwnedBy(uint8_t ownerSlot) {
    // Polled on every loop pass: skip the frame lock when nothing is lit.
    // Unlocked read is safe here because only the loop task ever writes the
    // hint; the render task only reads it, under the lock. A mirror never
    // exists without a primary hint, so gating on g_hintLed alone is safe.
    if (g_hintLed < 0)
        return;
    withFrameLock([&]() {
        if (g_hintLed < 0 || g_hintOwnerSlot != ownerSlot)
            return;
        g_hintLed = -1;
        g_hintMirrorLed = -1;
        g_hintOwnerSlot = 0xFF;
        showCurrentFrameNoLock();
    });
}

void clearHintLed() {
    // Polled on every loop pass: skip the frame lock when nothing is lit.
    // Unlocked read is safe here because only the loop task ever writes the
    // hint; the render task only reads it, under the lock. A mirror never
    // exists without a primary hint, so gating on g_hintLed alone is safe.
    if (g_hintLed < 0)
        return;
    withFrameLock([&]() {
        if (g_hintLed < 0)
            return;
        g_hintLed = -1;
        g_hintMirrorLed = -1;
        g_hintOwnerSlot = 0xFF;
        showCurrentFrameNoLock();
    });
}

int16_t hintLedForDiagnostics() {
    int16_t hint = -1;
    withFrameLock([&]() {
        hint = g_hintLed;
    });
    return hint;
}

int16_t hintMirrorLedForDiagnostics() {
    int16_t mirror = -1;
    withFrameLock([&]() {
        mirror = g_hintMirrorLed;
    });
    return mirror;
}

void setBrightness(int raw) {
#if ENABLE_SERIAL_DIAGNOSTICS
    const int req = raw;
#endif
    raw = constrain(raw, MIN_BRIGHTNESS, MAX_BRIGHTNESS);
#if ENABLE_SERIAL_DIAGNOSTICS
    const unsigned briFrom = runtimeState().brightness;
#endif
    withFrameLock([&]() {
        runtimeState().brightness = static_cast<uint8_t>(raw);
        touchRuntimeStateSlow();
        showCurrentFrameNoLock();
    });
#if ENABLE_SERIAL_DIAGNOSTICS
    if (briFrom != static_cast<unsigned>(raw)) {
        static uint32_t sBriLast = 0;
        static uint32_t sBriSuppressed = 0;
        if (rinaLogRateReadyCount(sBriLast, 1000, sBriSuppressed)) {
            RLOG_AT(rinaLogOriginIsRepeat() ? RINA_LOG_DEBUG : RINA_LOG_INFO, "LED",
                    "event=brightness from=%u to=%d req=%d origin=%.32s suppressed=%lu", briFrom, raw,
                    req, rinaLogOrigin(), static_cast<unsigned long>(sBriSuppressed));
            sBriSuppressed = 0;
        }
    }
#endif
}

// Diagnostic pattern shown at boot when LittleFS fails to mount.
void showFilesystemErrorPattern() {
    setRuntimeOutputMode("control");
    withFrameLock([]() {
        runtimeState().colorHex = "#ff0000";
        runtimeState().colorR = 0xff;
        runtimeState().colorG = 0;
        runtimeState().colorB = 0;
        runtimeState().brightness = DEFAULT_BRIGHTNESS;
        memset(runtimeFrameBits(), 0, FRAME_BYTES);
        for (uint16_t i = 0; i < 12 && i < LED_COUNT; i++)
            setFrameBit(i, true);
        strlcpy(runtimeState().lastReason, "littlefs_mount_failed", sizeof(runtimeState().lastReason));
        showCurrentFrameNoLock();
    });
}
