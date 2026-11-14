#include "scroll_session.h"
#include "state.h"
#include "sync.h"
#include "config.h"
#include "led_renderer.h"
#include "serial_log.h"
#include "group_math.h"
#include "faces.h"
#include <esp_timer.h>
#include <string.h>

// Protected by Scroll. A newer owner invalidates unfinished uploads.
static uint32_t sScrollGeneration = 0;

// Protected by Scroll. Latched by the Core-1 tick when it holds on the last frame with loop
// off; drained by serviceScrollSession() on Core 0 to publish the cooperative-loop pause state.
static bool sScrollEndPausePending = false;

void scrollSessionFillPresentationContextLocked(LedPresentationContext& ctx,
                                                LedPresentationSource source,
                                                const char* reason, bool rateEligible) {
    const RuntimeState& rs = runtimeState();
    const ScrollTimelineMeta& meta = runtimeScrollMeta();
    ctx = LedPresentationContext{};
    ctx.valid = true;
    ctx.source = source;
    strlcpy(ctx.timelineId, meta.timelineId, sizeof(ctx.timelineId));
    ctx.frameIndex = rs.scrollFrameIndex;
    ctx.frameCount = rs.scrollFrameCount;
    ctx.nominalIntervalMs = rs.scrollIntervalMs;
    ctx.uiFps = meta.uiFps;
    ctx.firmwareScrollActive = rs.firmwareScrollActive;
    ctx.firmwareScrollPaused = rs.firmwareScrollPaused;
    ctx.userPaused = rs.firmwareScrollUserPaused;
    ctx.systemPaused = rs.firmwareScrollSystemPaused;
    ctx.rateEligible = rateEligible && rs.firmwareScrollActive &&
                       !rs.firmwareScrollPaused && rs.scrollFrameCount > 0;
    strlcpy(ctx.reason, reason ? reason : "", sizeof(ctx.reason));
}

void scrollSessionFillPresentationContext(LedPresentationContext& ctx,
                                          LedPresentationSource source,
                                          const char* reason, bool rateEligible) {
    withScrollLock([&]() {
        scrollSessionFillPresentationContextLocked(ctx, source, reason, rateEligible);
    });
}

uint32_t scrollSessionGeneration() {
    return withScrollLock([]() { return sScrollGeneration; });
}

// Board group v1 (§1.5): leave group-timed playback. Does not touch
// firmwareScrollActive/Paused/frameIndex/playback — callers that also want to
// stop/replace the scroll itself do that separately (resetFirmwareScrollStateLocked
// etc.); this only clears the absolute-time schedule so the legacy per-tick
// accumulator (lastScrollFrameMs) takes back over on the next tick.
void scrollSessionExitGroupTimedLocked() {
    if (!runtimeState().groupTimed)
        return;
    runtimeState().groupTimed = false;
    runtimeState().lastScrollFrameMs = millis();
    // group_start stores intervalMs unclamped (17..2000). Legacy ticks and
    // status both use scrollIntervalMs, and the tick cap is 1000 ms. Clamp
    // once here so a later status read matches the interval the tick uses.
    runtimeState().scrollIntervalMs = constrain(runtimeState().scrollIntervalMs,
                                                 MIN_SCROLL_INTERVAL_MS,
                                                 MAX_SCROLL_INTERVAL_MS);
}

void scrollSessionExitGroupTimed() {
    withScrollLock([]() { scrollSessionExitGroupTimedLocked(); });
}

// Logging wrapper for the exit paths inside this file (caller holds the scroll lock).
// The GROUP exit line is printed before the state is cleared so idx/ivl are the live ones;
// pu/sp show whether the user/system pause flags are still set at that moment.
static void exitGroupLogged(const char* reason) {
#if ENABLE_SERIAL_DIAGNOSTICS
    if (runtimeState().groupTimed)
        RLOG_INFO("GROUP", "event=exit reason=%s idx=%u/%u ivl=%u pu=%d sp=%d origin=%.32s", reason,
                  static_cast<unsigned>(runtimeState().scrollFrameIndex),
                  static_cast<unsigned>(runtimeState().scrollFrameCount),
                  static_cast<unsigned>(runtimeState().scrollIntervalMs),
                  runtimeState().firmwareScrollUserPaused ? 1 : 0,
                  runtimeState().firmwareScrollSystemPaused ? 1 : 0, rinaLogOrigin());
#else
    (void)reason;
#endif
    scrollSessionExitGroupTimedLocked();
}

bool isScrollPlayback(const String& playback) {
    return playback == "scroll" ||
           playback == "scroll_paused" ||
           playback == "scroll_step";
}

bool scrollSessionGetRestoreAuto() {
    bool value = false;
    withScrollLock([&]() { value = runtimeState().restoreAutoAfterScroll; });
    return value;
}

void scrollSessionSetRestoreAuto(bool value) {
    withScrollLock([&]() {
        runtimeState().restoreAutoAfterScroll = value;
    });
}

static uint8_t uiFpsFromScrollInterval(uint16_t intervalMs) {
    const uint16_t constrained = constrain(intervalMs, MIN_SCROLL_INTERVAL_MS, MAX_SCROLL_INTERVAL_MS);
    if (constrained == 0)
        return 0;
    const uint32_t rounded = (1000UL + (constrained / 2U)) / constrained;
    return static_cast<uint8_t>(constrain(rounded, 1UL, 255UL));
}

static uint8_t normalizedUiFps(uint8_t uiFps, uint16_t intervalMs) {
    if (uiFps > 0)
        return static_cast<uint8_t>(constrain(uiFps, 1U, 60U));
    return uiFpsFromScrollInterval(intervalMs);
}

static bool firmwareScrollHasRuntimeStateLocked() {
    return runtimeState().firmwareScrollActive ||
           runtimeState().firmwareScrollPaused ||
           runtimeState().restoreAutoAfterScroll ||
           runtimeState().lastScrollFrameMs != 0 ||
           runtimeState().scrollFrameCount != 0 ||
           runtimeState().scrollFrameIndex != 0 ||
           runtimeState().paused ||
           isScrollPlayback(runtimeState().playback);
}

static void resetFirmwareScrollStateLocked(bool clearTimelineMeta = false) {
    ++sScrollGeneration;
    exitGroupLogged("stop");
    runtimeState().firmwareScrollActive = false;
    runtimeState().firmwareScrollPaused = false;
    runtimeState().firmwareScrollUserPaused = false;
    runtimeState().firmwareScrollSystemPaused = false;
    runtimeState().restoreAutoAfterScroll = false;
    runtimeState().lastScrollFrameMs = 0;
    runtimeState().scrollFrameCount = 0;
    runtimeState().scrollFrameIndex = 0;
    runtimeState().paused = false;
    if (clearTimelineMeta)
        clearScrollTimelineMetaLocked();
    else
        invalidateScrollUploadLocked();
    if (isScrollPlayback(runtimeState().playback)) {
        runtimeState().playback = DEFAULT_PLAYBACK;
    }
}

static bool setFirmwareScrollPauseFlag(bool userFlag, bool paused) {
    bool changed = false;
    bool oldUserLog = false, oldSysLog = false, oldEffLog = false;
    bool grpLog = false, grpExitLog = false;
    unsigned idxLog = 0, countLog = 0;

    withScrollLock([&]() {
        // pause_scroll/resume_scroll (userFlag) are explicit user commands that
        // end group-timed playback (§1.5); a system pause (button/overlay) does
        // not by itself, but the button command that triggers it exits
        // separately (protocol.cpp calls scrollSessionExitGroupTimed()).
        const bool wasGrp = runtimeState().groupTimed;
        if (userFlag)
            scrollSessionExitGroupTimedLocked();
        grpExitLog = wasGrp && !runtimeState().groupTimed;
        grpLog = runtimeState().groupTimed;

        if (!runtimeState().firmwareScrollActive &&
            !runtimeState().firmwareScrollPaused) {
            runtimeState().firmwareScrollUserPaused = false;
            runtimeState().firmwareScrollSystemPaused = false;
            runtimeState().firmwareScrollPaused = false;
            return;
        }

        // An expired overlay must not resume a newly uploaded/started session.
        if (!userFlag && !paused && !runtimeState().firmwareScrollSystemPaused)
            return;

        const bool oldUser = runtimeState().firmwareScrollUserPaused;
        const bool oldSystem = runtimeState().firmwareScrollSystemPaused;
        const bool oldEffective = runtimeState().firmwareScrollPaused;
        const bool oldPaused = runtimeState().paused;
        oldUserLog = oldUser;
        oldSysLog = oldSystem;
        oldEffLog = oldEffective;

        if (userFlag)
            runtimeState().firmwareScrollUserPaused = paused;
        else
            runtimeState().firmwareScrollSystemPaused = paused;
        runtimeState().firmwareScrollActive = true;

        const bool eff = runtimeState().firmwareScrollUserPaused ||
                         runtimeState().firmwareScrollSystemPaused;
        const bool playbackChanges =
            runtimeState().playback != (eff ? "scroll_paused" : "scroll");

        runtimeState().firmwareScrollPaused = eff;
        runtimeState().paused = eff;
        if (!eff)
            runtimeState().lastScrollFrameMs = millis();

        runtimeState().playback = eff ? "scroll_paused" : "scroll";

        changed = oldUser != runtimeState().firmwareScrollUserPaused ||
                  oldSystem != runtimeState().firmwareScrollSystemPaused ||
                  oldEffective != eff ||
                  playbackChanges ||
                  oldPaused != runtimeState().paused;
        idxLog = runtimeState().scrollFrameIndex;
        countLog = runtimeState().scrollFrameCount;
    });

    if (changed)
        touchRuntimeState();
    if (changed) {
        RLOG_INFO("SCROLL",
                  "event=pause origin=%.32s req=%d user=%d->%d sys=%d->%d eff=%d->%d idx=%u/%u grp=%d grp_exit=%d",
                  rinaLogOrigin(), paused ? 1 : 0, oldUserLog ? 1 : 0,
                  runtimeState().firmwareScrollUserPaused ? 1 : 0, oldSysLog ? 1 : 0,
                  runtimeState().firmwareScrollSystemPaused ? 1 : 0, oldEffLog ? 1 : 0,
                  runtimeState().firmwareScrollPaused ? 1 : 0, idxLog, countLog, grpLog ? 1 : 0,
                  grpExitLog ? 1 : 0);
    }
    if (grpExitLog)
        RLOG_INFO("GROUP", "event=exit reason=pause idx=%u/%u ivl=%u origin=%.32s", idxLog, countLog,
                  static_cast<unsigned>(runtimeState().scrollIntervalMs), rinaLogOrigin());
    return changed;
}

bool scrollSessionSetUserPaused(bool paused) {
    return setFirmwareScrollPauseFlag(true, paused);
}

bool scrollSessionSetSystemPaused(bool paused) {
    return setFirmwareScrollPauseFlag(false, paused);
}

void scrollSessionSetLoop(bool loop) {
    bool changed = false;
    withScrollLock([&]() {
        changed = runtimeState().scrollLoop != loop;
        runtimeState().scrollLoop = loop;
        runtimeState().groupLoop = loop;
    });
    if (changed) {
        touchRuntimeState();
        RLOG_INFO("SCROLL", "event=loop on=%d", loop ? 1 : 0);
    }
}

bool scrollSessionStep(int8_t direction, uint8_t* outFrameBits) {
    if (!outFrameBits)
        return false;

    bool hasSteppedFrame = false;
    withScrollLock([&]() {
        exitGroupLogged("scroll_step");
        if (runtimeState().scrollFrameCount > 0 && runtimeScrollFrameBufferReady()) {
            const uint16_t frameCount = runtimeState().scrollFrameCount;
            runtimeState().scrollFrameIndex =
                direction < 0
                    ? static_cast<uint16_t>((runtimeState().scrollFrameIndex + frameCount - 1U) % frameCount)
                    : static_cast<uint16_t>((runtimeState().scrollFrameIndex + 1U) % frameCount);
            runtimeState().firmwareScrollActive = true;
            runtimeState().firmwareScrollUserPaused = true;
            runtimeState().firmwareScrollPaused = true;
            runtimeState().paused = true;
            const uint8_t* src = runtimeScrollFrameBits(runtimeState().scrollFrameIndex);
            if (src) {
                memcpy(outFrameBits, src, FRAME_BYTES);
                hasSteppedFrame = true;
            }
        }
    });

    if (hasSteppedFrame) {
        setRuntimeOutputMode("text");
        runtimeState().playback = "scroll_step";
        touchRuntimeState();
        RLOG_INFO("SCROLL", "event=step dir=%d idx=%u/%u",
                  direction < 0 ? -1 : 1,
                  static_cast<unsigned>(runtimeState().scrollFrameIndex),
                  static_cast<unsigned>(runtimeState().scrollFrameCount));
    }
    return hasSteppedFrame;
}

bool scrollSessionSeek(uint16_t frameIndex) {
    clearQueuedPackedFrames();

    uint8_t soughtFrame[FRAME_BYTES];
    bool hasSoughtFrame = false;
    // Index change, context and publication all under Scroll (Scroll -> Frame order), like
    // start: a playing scroll's tick must not slip in between and be overwritten.
    withScrollLock([&]() {
        exitGroupLogged("scroll_seek");
        if (runtimeState().scrollFrameCount > 0 && runtimeScrollFrameBufferReady()) {
            const uint16_t frameCount = runtimeState().scrollFrameCount;
            runtimeState().scrollFrameIndex =
                frameIndex < frameCount ? frameIndex : static_cast<uint16_t>(frameCount - 1U);
            if (!runtimeState().firmwareScrollActive) {
                runtimeState().firmwareScrollActive = true;
                runtimeState().firmwareScrollUserPaused = true;
                runtimeState().firmwareScrollPaused = true;
                runtimeState().paused = true;
                runtimeState().playback = "scroll_step";
            }
            // Restart the tick clock so a playing scroll holds the sought frame for a full interval.
            runtimeState().lastScrollFrameMs = millis();
            const uint8_t* src = runtimeScrollFrameBits(runtimeState().scrollFrameIndex);
            if (src) {
                memcpy(soughtFrame, src, FRAME_BYTES);
                hasSoughtFrame = true;
                // ScrollStep source: a discontinuous jump, so clients snap instead of phase-correcting.
                LedPresentationContext ctx;
                scrollSessionFillPresentationContextLocked(ctx, LedPresentationSource::ScrollStep,
                                                           "firmware_text_scroll_seek", false);
                applyPackedFrameImmediate(soughtFrame, "firmware_text_scroll_seek", &ctx);
            }
        }
    });

    if (hasSoughtFrame) {
        setRuntimeOutputMode("text");
        touchRuntimeState();
        RLOG_INFO("SCROLL", "event=seek idx=%u/%u",
                  static_cast<unsigned>(runtimeState().scrollFrameIndex),
                  static_cast<unsigned>(runtimeState().scrollFrameCount));
    }
    return hasSoughtFrame;
}

bool scrollSessionRewindIfEnded() {
    bool ended = false;
    withScrollLock([&]() {
        ended = !runtimeState().scrollLoop && runtimeState().scrollFrameCount > 0 &&
                runtimeState().scrollFrameIndex + 1U >= runtimeState().scrollFrameCount;
    });
    if (ended)
        scrollSessionSeek(0);
    return ended;
}

ScrollStopResult scrollSessionStop(bool restoreAuto, bool clearDisplay,
                                   bool takeOutputControl) {
    ScrollStopResult r;
    r.restoreAuto = restoreAuto;
    r.cleared = clearDisplay;
    if (takeOutputControl)
        setRuntimeOutputMode("control");

    bool changed = false;
    bool wasPaused = false;
    bool wasGrp = false;
    unsigned wasIdx = 0;
    unsigned wasCount = 0;
    char wasTl[13] = {0};
    withScrollLock([&]() {
        changed = firmwareScrollHasRuntimeStateLocked();
        wasPaused = runtimeState().firmwareScrollPaused;
        wasGrp = runtimeState().groupTimed;
        wasIdx = runtimeState().scrollFrameIndex;
        wasCount = runtimeState().scrollFrameCount;
        rinaLogToken(wasTl, sizeof(wasTl), runtimeScrollMeta().timelineId);
        resetFirmwareScrollStateLocked(clearDisplay);
    });

    r.stopped = changed;
    if (changed)
        touchRuntimeState();
    // takeOverExternalFrame() calls this per streamed frame: only a real stop
    // (or a display clear) is INFO, the idle no-op is TRACE.
    RLOG_AT((changed || clearDisplay) ? RINA_LOG_INFO : RINA_LOG_TRACE, "SCROLL",
            "event=stop stopped=%d cleared=%d restoreAuto=%d was_paused=%d was_grp=%d idx=%u/%u tl=%.12s origin=%.32s",
            changed ? 1 : 0, clearDisplay ? 1 : 0, restoreAuto ? 1 : 0, wasPaused ? 1 : 0,
            wasGrp ? 1 : 0, wasIdx, wasCount, wasTl, rinaLogOrigin());
    if (changed || clearDisplay)
        clearQueuedPackedFrames();

    if (clearDisplay) {
        applyBlankFrame("firmware_text_scroll_stop_clear");
        r.shouldRestoreDefault = true;
    }
    return r;
}

ScrollStartResult scrollSessionStart(uint16_t intervalMs, bool callerIsAutoMode, uint8_t uiFps) {
    ScrollStartResult result;
    clearQueuedPackedFrames();

    uint8_t firstFrame[FRAME_BYTES];
    bool hasFirstFrame = false;

    withScrollLock([&]() {
        exitGroupLogged("start_scroll");
        if (runtimeState().scrollFrameCount > 0 && runtimeScrollFrameBufferReady()) {
            runtimeState().restoreAutoAfterScroll =
                runtimeState().restoreAutoAfterScroll || callerIsAutoMode;
            result.engagedRestoreAuto = runtimeState().restoreAutoAfterScroll;
            runtimeState().scrollIntervalMs =
                constrain(intervalMs, MIN_SCROLL_INTERVAL_MS, MAX_SCROLL_INTERVAL_MS);
            runtimeScrollMeta().uiFps = normalizedUiFps(uiFps, runtimeState().scrollIntervalMs);
            runtimeState().scrollFrameIndex = 0;
            runtimeState().lastScrollFrameMs = millis();
            runtimeState().firmwareScrollActive = true;
            runtimeState().firmwareScrollPaused = false;
            runtimeState().firmwareScrollUserPaused = false;
            runtimeState().firmwareScrollSystemPaused = false;
            runtimeState().paused = false;
            const uint8_t* src = runtimeScrollFrameBits(0);
            if (src) {
                memcpy(firstFrame, src, FRAME_BYTES);
                hasFirstFrame = true;
                runtimeState().playback = "scroll";
                LedPresentationContext ctx;
                scrollSessionFillPresentationContextLocked(ctx, LedPresentationSource::ScrollStart,
                                                           "firmware_text_scroll_start", false);
                applyPackedFrameImmediate(firstFrame, "firmware_text_scroll_start", &ctx);
            }
        }
    });

    if (hasFirstFrame) {
        setRuntimeOutputMode("text");
        result.started = true;
        RLOG_INFO("SCROLL", "event=start count=%u interval_ms=%u restoreAuto=%d text_len=%u",
                  static_cast<unsigned>(runtimeState().scrollFrameCount),
                  static_cast<unsigned>(runtimeState().scrollIntervalMs),
                  result.engagedRestoreAuto ? 1 : 0,
                  static_cast<unsigned>(runtimeScrollMeta().hasSourceText
                                            ? runtimeScrollMeta().sourceTextByteLength : 0));
    }
    return result;
}

void scrollSessionSetInterval(uint16_t intervalMs, uint8_t uiFps) {
    withScrollLock([&]() {
        exitGroupLogged("set_scroll_interval");
        runtimeState().scrollIntervalMs =
            constrain(intervalMs, MIN_SCROLL_INTERVAL_MS, MAX_SCROLL_INTERVAL_MS);
        runtimeScrollMeta().uiFps = normalizedUiFps(uiFps, runtimeState().scrollIntervalMs);
        runtimeState().lastScrollFrameMs = millis();
    });
    touchRuntimeState();
}

void scrollSessionSetSourceText(const char* text, uint16_t bytes) {
    withScrollLock([&]() {
        ScrollTimelineMeta& meta = runtimeScrollMeta();
        if (text && bytes > 0 && runtimeScrollSourceTextReady()) {
            uint16_t n = bytes > MAX_SCROLL_TEXT_BYTES ? MAX_SCROLL_TEXT_BYTES : bytes;
            memcpy(runtimeScrollSourceText(), text, n);
            runtimeScrollSourceText()[n] = '\0';
            meta.sourceTextByteLength = n;
            meta.hasSourceText = true;
        } else {
            meta.sourceTextByteLength = 0;
            meta.hasSourceText = false;
        }
    });
    touchRuntimeState();
}

// Caller holds the scroll lock. Shared by BeginUpload and PublishReplace.
static uint32_t installUploadMetaLocked(const ScrollUploadMeta& upload) {
    exitGroupLogged("replace_upload");
    const uint32_t generation = ++sScrollGeneration;
    runtimeState().scrollFrameCount = 0;
    runtimeState().scrollFrameIndex = 0;
    clearScrollTimelineMetaLocked();

    ScrollTimelineMeta& meta = runtimeScrollMeta();
    if (upload.timelineId && upload.timelineId[0] != '\0') {
        strncpy(meta.timelineId, upload.timelineId, MAX_SCROLL_TIMELINE_ID_CHARS);
        meta.timelineId[MAX_SCROLL_TIMELINE_ID_CHARS] = '\0';
    }
    if (upload.fontId && upload.fontId[0] != '\0') {
        strncpy(meta.fontId, upload.fontId, MAX_SCROLL_FONT_ID_CHARS);
        meta.fontId[MAX_SCROLL_FONT_ID_CHARS] = '\0';
    }
    if (upload.generatorVersion && upload.generatorVersion[0] != '\0') {
        strncpy(meta.generatorVersion, upload.generatorVersion, MAX_SCROLL_GENERATOR_CHARS);
        meta.generatorVersion[MAX_SCROLL_GENERATOR_CHARS] = '\0';
    }
    if (upload.sourceText && runtimeScrollSourceTextReady()) {
        memcpy(runtimeScrollSourceText(), upload.sourceText, static_cast<size_t>(upload.sourceTextBytes) + 1U);
        meta.sourceTextByteLength = upload.sourceTextBytes;
        meta.hasSourceText = true;
    }
    meta.uiFps = upload.uiFps;
    meta.totalFramesExpected = upload.totalFrames;
    meta.nextChunkIndex = 1;
    return generation;
}

ScrollUploadTxn scrollSessionBeginUpload(const ScrollUploadMeta& upload) {
    ScrollUploadTxn txn;
    txn.append = false;

    withScrollLock([&]() {
        txn.generation = installUploadMetaLocked(upload);

        const ScrollTimelineMeta& meta = runtimeScrollMeta();
        txn.totalFramesExpected = meta.totalFramesExpected;
        txn.nextChunkIndex = meta.nextChunkIndex;
        memcpy(txn.timelineId, meta.timelineId, sizeof(txn.timelineId));
    });

    return txn;
}

ScrollUploadTxn scrollSessionBeginAppend() {
    ScrollUploadTxn txn;
    txn.append = true;

    withScrollLock([&]() {
        exitGroupLogged("append_upload");
        txn.generation = sScrollGeneration;
        const ScrollTimelineMeta& meta = runtimeScrollMeta();
        txn.nextChunkIndex = meta.nextChunkIndex;
        txn.framesReceivedBase = meta.framesReceived;
        txn.totalFramesExpected = meta.totalFramesExpected;
        txn.baseIndex = runtimeState().scrollFrameCount;
        memcpy(txn.timelineId, meta.timelineId, sizeof(txn.timelineId));
    });

    return txn;
}

bool scrollSessionWriteFrames(const ScrollUploadTxn& txn, uint16_t startIndex,
                              const uint8_t* packedFrames, uint16_t count) {
    if (!packedFrames || count == 0 || startIndex >= MAX_SCROLL_FRAMES ||
        count > static_cast<uint16_t>(MAX_SCROLL_FRAMES - startIndex) ||
        !runtimeScrollFrameBufferReady())
        return false;

    bool written = false;
    withScrollLock([&]() {
        if (txn.generation != sScrollGeneration ||
            startIndex < runtimeState().scrollFrameCount)
            return;
        uint8_t* target = runtimeScrollFrameBits(startIndex);
        if (!target)
            return;
        memcpy(target, packedFrames, static_cast<size_t>(count) * FRAME_BYTES);
        written = true;
    });
    return written;
}

ScrollUploadResult scrollSessionCommitUpload(const ScrollUploadTxn& txn, uint16_t count,
                                             bool hasExplicitTiming, uint16_t intervalMs, uint8_t uiFps) {
    ScrollUploadResult result;

    withScrollLock([&]() {
        if (txn.generation != sScrollGeneration)
            return;
        result.valid = true;
        const uint32_t rawCount = static_cast<uint32_t>(txn.baseIndex) + static_cast<uint32_t>(count);
        runtimeState().scrollFrameCount =
            static_cast<uint16_t>(rawCount > MAX_SCROLL_FRAMES ? MAX_SCROLL_FRAMES : rawCount);
        if (!txn.append || (!runtimeState().firmwareScrollActive && !runtimeState().firmwareScrollPaused)) {
            runtimeState().scrollFrameIndex = 0;
        }
        if (hasExplicitTiming) {
            runtimeState().scrollIntervalMs =
                constrain(intervalMs, MIN_SCROLL_INTERVAL_MS, MAX_SCROLL_INTERVAL_MS);
            runtimeScrollMeta().uiFps = normalizedUiFps(uiFps, runtimeState().scrollIntervalMs);
        }

        ScrollTimelineMeta& meta = runtimeScrollMeta();
        meta.framesReceived = static_cast<uint16_t>(txn.framesReceivedBase + count);
        if (txn.append)
            meta.nextChunkIndex = static_cast<uint16_t>(txn.nextChunkIndex + 1U);
        if (meta.totalFramesExpected > 0 && meta.framesReceived >= meta.totalFramesExpected) {
            meta.uploadComplete = true;
        }

        result.frameCount = runtimeState().scrollFrameCount;
        result.uploadComplete = meta.uploadComplete;
        memcpy(result.timelineId, meta.timelineId, sizeof(result.timelineId));
    });

    return result;
}

ScrollUploadResult scrollSessionPublishReplace(const ScrollUploadMeta& upload,
                                               const uint8_t* packedFrames, uint16_t count,
                                               bool hasExplicitTiming, uint16_t intervalMs,
                                               uint8_t uiFps) {
    ScrollUploadResult result;

    withScrollLock([&]() {
        if (!runtimeScrollFrameBufferReady() || count > MAX_SCROLL_FRAMES ||
            (count > 0 && packedFrames == nullptr))
            return;
        uint8_t* live = runtimeScrollFrameBits(0);
        if (live == nullptr)
            return;
        // Bytes land before count and meta change, so a tick waiting on this
        // lock sees either the previous timeline or the new one.
        if (count > 0)
            memcpy(live, packedFrames, static_cast<size_t>(count) * FRAME_BYTES);

        installUploadMetaLocked(upload);

        ScrollTimelineMeta& meta = runtimeScrollMeta();
        runtimeState().scrollFrameCount = count;
        runtimeState().scrollFrameIndex = 0;
        if (hasExplicitTiming) {
            runtimeState().scrollIntervalMs =
                constrain(intervalMs, MIN_SCROLL_INTERVAL_MS, MAX_SCROLL_INTERVAL_MS);
            meta.uiFps = normalizedUiFps(uiFps, runtimeState().scrollIntervalMs);
        }
        meta.framesReceived = count;
        if (meta.totalFramesExpected > 0 && meta.framesReceived >= meta.totalFramesExpected)
            meta.uploadComplete = true;

        result.valid = true;
        result.frameCount = runtimeState().scrollFrameCount;
        result.uploadComplete = meta.uploadComplete;
        memcpy(result.timelineId, meta.timelineId, sizeof(result.timelineId));
    });

    return result;
}

bool scrollSessionCopyMeta(ScrollMetaOut& out, char* textBuf, size_t textBufSize) {
    if (textBuf && textBufSize > 0)
        textBuf[0] = '\0';

    bool copied = true;
    withScrollLock([&]() {
        out.meta = runtimeScrollMeta();
        out.frameCount = runtimeState().scrollFrameCount;
        out.frameIndex = runtimeState().scrollFrameIndex;
        out.scrollIntervalMs = runtimeState().scrollIntervalMs;
        out.active = runtimeState().firmwareScrollActive;
        out.paused = runtimeState().firmwareScrollPaused;
        out.userPaused = runtimeState().firmwareScrollUserPaused;
        out.systemPaused = runtimeState().firmwareScrollSystemPaused;
        out.loop = runtimeState().scrollLoop;
        out.groupTimed = runtimeState().groupTimed;

        if (out.meta.hasSourceText && runtimeScrollSourceTextReady()) {
            const size_t bytesToCopy = static_cast<size_t>(out.meta.sourceTextByteLength) + 1U;
            if (textBuf && textBufSize >= bytesToCopy)
                memcpy(textBuf, runtimeScrollSourceText(), bytesToCopy);
            else
                copied = false;
        }
    });

    return copied;
}

ScrollSessionSnapshot scrollSessionSnapshot() {
    ScrollSessionSnapshot snapshot;
    withScrollLock([&]() {
        snapshot.firmwareScrollActive = runtimeState().firmwareScrollActive;
        snapshot.firmwareScrollPaused = runtimeState().firmwareScrollPaused;
        snapshot.firmwareScrollUserPaused = runtimeState().firmwareScrollUserPaused;
        snapshot.firmwareScrollSystemPaused = runtimeState().firmwareScrollSystemPaused;
        snapshot.restoreAutoAfterScroll = runtimeState().restoreAutoAfterScroll;
        snapshot.scrollLoop = runtimeState().scrollLoop;
        snapshot.scrollFrameCount = runtimeState().scrollFrameCount;
        snapshot.scrollFrameIndex = runtimeState().scrollFrameIndex;
        snapshot.scrollIntervalMs = runtimeState().scrollIntervalMs;
        const ScrollTimelineMeta& meta = runtimeScrollMeta();
        snapshot.uiFps = meta.uiFps;
        memcpy(snapshot.scrollTimelineId, meta.timelineId, sizeof(snapshot.scrollTimelineId));
        snapshot.scrollUploadComplete = meta.uploadComplete;
        snapshot.scrollHasSourceText = meta.hasSourceText;
        snapshot.groupTimed = runtimeState().groupTimed;
    });
    return snapshot;
}

bool scrollSessionGroupStart(uint64_t atUs, uint16_t startFrame, uint16_t intervalMs, bool loop) {
    // Match scrollSessionStart()'s entry sequence: drop any in-flight queued
    // frames and a pending deferred face restore before touching scroll state,
    // so neither can race in and stomp the group frame we are about to present.
    clearQueuedPackedFrames();
    cancelDeferredFaceRestore();

    bool ok = false;
    uint8_t firstFrame[FRAME_BYTES];
    int64_t leadMsLog = 0;
    bool reanchorLog = false;
    unsigned idxLogG = 0, countLogG = 0;
    char tlLog[13] = {0};

    withScrollLock([&]() {
        if (runtimeState().scrollFrameCount == 0 || !runtimeScrollFrameBufferReady())
            return;
        // Re-anchoring (already group-timed on this timeline) just replaces the
        // schedule fields atomically -- no stop/restart. A fresh (non-re-anchor)
        // group_start must instead present its start frame immediately, the
        // same way scrollSessionStart() presents frame 0 immediately, so the
        // board does not keep showing whatever it was doing before (§1.5).
        const bool isReanchor = runtimeState().groupTimed;
        reanchorLog = isReanchor;
        rinaLogToken(tlLog, sizeof(tlLog), runtimeScrollMeta().timelineId);
        runtimeState().groupTimed = true;
        runtimeState().groupAtUs = atUs;
        runtimeState().groupStartFrame = startFrame;
        runtimeState().groupIntervalMs = intervalMs;
        runtimeState().groupLoop = loop;
        runtimeState().scrollLoop = loop;
        runtimeState().scrollIntervalMs = intervalMs;
        runtimeState().firmwareScrollActive = true;
        runtimeState().firmwareScrollPaused = false;
        runtimeState().firmwareScrollUserPaused = false;
        runtimeState().firmwareScrollSystemPaused = false;
        runtimeState().paused = false;
        runtimeState().playback = "scroll";
        ok = true;

        const uint64_t nowUsLog = static_cast<uint64_t>(esp_timer_get_time());
        leadMsLog = (static_cast<int64_t>(atUs) - static_cast<int64_t>(nowUsLog)) / 1000;
        const group_math::GroupCursor cursor = group_math::groupCursorAt(
            nowUsLog, atUs, startFrame, intervalMs,
            runtimeState().scrollFrameCount, loop);
        const uint16_t cursorFrame = static_cast<uint16_t>(cursor.frame);

        // Non-re-anchor: always publish (this is the "present the start frame
        // immediately" case). Re-anchor: publish only if the recomputed frame
        // actually differs from what is already showing, so a drift-correcting
        // re-anchor never causes a restart flash.
        const bool shouldPublish = !isReanchor || cursorFrame != runtimeState().scrollFrameIndex;
        if (shouldPublish) {
            runtimeState().scrollFrameIndex = cursorFrame;
            const uint8_t* src = runtimeScrollFrameBits(cursorFrame);
            if (src) {
                memcpy(firstFrame, src, FRAME_BYTES);
                LedPresentationContext ctx;
                scrollSessionFillPresentationContextLocked(ctx, LedPresentationSource::ScrollStart,
                                                           "firmware_group_start", false);
                applyPackedFrameImmediate(firstFrame, "firmware_group_start", &ctx);
            }
        }
        idxLogG = runtimeState().scrollFrameIndex;
        countLogG = runtimeState().scrollFrameCount;
    });
    if (ok) {
        setRuntimeOutputMode("text");
        touchRuntimeState();
        RLOG_INFO("GROUP",
                  "event=start reanchor=%d at_us=%llu lead_ms=%ld start=%u idx=%u/%u held=%d ivl=%u loop=%d tl=%.12s origin=%.32s",
                  reanchorLog ? 1 : 0, static_cast<unsigned long long>(atUs),
                  static_cast<long>(leadMsLog), static_cast<unsigned>(startFrame),
                  static_cast<unsigned>(idxLogG), static_cast<unsigned>(countLogG),
                  leadMsLog > 0 ? 1 : 0, static_cast<unsigned>(intervalMs), loop ? 1 : 0, tlLog,
                  rinaLogOrigin());
    }
    return ok;
}

bool scrollSessionTickCursorLocked(uint32_t now, uint8_t* outFrameBits) {
    if (!outFrameBits)
        return false;
    if (!runtimeState().firmwareScrollActive || runtimeState().firmwareScrollPaused ||
        runtimeState().scrollFrameCount == 0 || !runtimeScrollFrameBufferReady()) {
        return false;
    }

    if (runtimeState().groupTimed) {
        const uint64_t nowUs = static_cast<uint64_t>(esp_timer_get_time());
        const group_math::GroupCursor cursor = group_math::groupCursorAt(
            nowUs, runtimeState().groupAtUs, runtimeState().groupStartFrame,
            runtimeState().groupIntervalMs, runtimeState().scrollFrameCount,
            runtimeState().groupLoop);
        if (cursor.endedNoLoop) {
            // Same "hold on last frame, paused" behaviour as the legacy
            // loop-disabled end-of-timeline hold (§1.5: "v1 has no timed pause"),
            // but a group-timed cursor can jump straight from well before the
            // end to at-or-past the last frame in a single tick (no catch-up
            // replay) -- unlike the legacy per-tick path, the last frame's
            // bits may never have been latched into the LED frame buffer.
            // Latch (and present) it exactly once, on the tick that first
            // detects the end; a later tick with the same cursor.frame is a
            // no-op, matching the legacy path's steady "already there" state.
            const bool needsFinalFrame =
                group_math::groupCursorEndLatchDue(cursor, runtimeState().scrollFrameIndex);
            runtimeState().firmwareScrollUserPaused = true;
            runtimeState().firmwareScrollPaused = true;
            sScrollEndPausePending = true;
            if (!needsFinalFrame)
                return false;
            runtimeState().scrollFrameIndex = static_cast<uint16_t>(cursor.frame);
            const uint8_t* src = runtimeScrollFrameBits(runtimeState().scrollFrameIndex);
            if (!src)
                return false;
            memcpy(outFrameBits, src, FRAME_BYTES);
            return true;
        }
        if (runtimeState().scrollFrameIndex == static_cast<uint16_t>(cursor.frame))
            return false;
        runtimeState().scrollFrameIndex = static_cast<uint16_t>(cursor.frame);
        const uint8_t* src = runtimeScrollFrameBits(runtimeState().scrollFrameIndex);
        if (!src)
            return false;
        memcpy(outFrameBits, src, FRAME_BYTES);
        return true;
    }

    const uint16_t intervalMs = constrain(runtimeState().scrollIntervalMs, MIN_SCROLL_INTERVAL_MS, MAX_SCROLL_INTERVAL_MS);
    const uint32_t elapsedMs = now - runtimeState().lastScrollFrameMs;
    if (elapsedMs < intervalMs)
        return false;

    if (!runtimeState().scrollLoop &&
        runtimeState().scrollFrameIndex + 1U >= runtimeState().scrollFrameCount) {
        // Loop disabled and already on the last frame: hold there instead of wrapping.
        runtimeState().firmwareScrollUserPaused = true;
        runtimeState().firmwareScrollPaused = true;
        sScrollEndPausePending = true;
        return false;
    }

    // Keep playback phase when rendering or scheduling takes longer than an
    // interval. Present the newest due frame once; never replay stale frames
    // in a catch-up burst. Unsigned elapsed/anchor arithmetic also handles a
    // millis() wrap, and zero is a valid anchor set by start/resume.
    const uint32_t dueSteps = elapsedMs / intervalMs;
    runtimeState().lastScrollFrameMs += dueSteps * intervalMs;
    if (runtimeState().scrollLoop) {
        runtimeState().scrollFrameIndex = static_cast<uint16_t>(
            (runtimeState().scrollFrameIndex + dueSteps) % runtimeState().scrollFrameCount);
    } else {
        const uint16_t remaining = runtimeState().scrollFrameCount - 1U - runtimeState().scrollFrameIndex;
        if (dueSteps > remaining) {
            // A late tick may pass the end without ever presenting the last
            // frame. Latch it below once, then publish the usual end pause.
            runtimeState().firmwareScrollUserPaused = true;
            runtimeState().firmwareScrollPaused = true;
            sScrollEndPausePending = true;
        }
        runtimeState().scrollFrameIndex += static_cast<uint16_t>(
            dueSteps < remaining ? dueSteps : remaining);
    }

    const uint8_t* src = runtimeScrollFrameBits(runtimeState().scrollFrameIndex);
    if (!src)
        return false;
    memcpy(outFrameBits, src, FRAME_BYTES);
    return true;
}

void serviceScrollSession() {
    bool acted = false;
    unsigned idxLog = 0, countLog = 0;
    bool grpLog = false;
    char tlLog[13] = {0};
    withScrollLock([&]() {
        if (!sScrollEndPausePending)
            return;
        sScrollEndPausePending = false;
        if (runtimeState().firmwareScrollPaused) {
            runtimeState().paused = true;
            runtimeState().playback = "scroll_paused";
            acted = true;
            idxLog = runtimeState().scrollFrameIndex;
            countLog = runtimeState().scrollFrameCount;
            grpLog = runtimeState().groupTimed;
            rinaLogToken(tlLog, sizeof(tlLog), runtimeScrollMeta().timelineId);
        }
    });

    if (acted) {
        RinaLogOriginScope endOrigin("scroll_end");
        touchRuntimeState();
        RLOG_INFO("SCROLL", "event=end_pause grp=%d idx=%u/%u tl=%.12s", grpLog ? 1 : 0, idxLog,
                  countLog, tlLog);
    }
}
