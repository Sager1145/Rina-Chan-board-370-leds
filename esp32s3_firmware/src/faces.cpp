#include "faces.h"
#include "state.h"
#include "config.h"
#include "led_renderer.h"
#include "storage.h"
#include "utils.h"
#include "scroll_session.h"
#include "serial_log.h"

static constexpr uint8_t DEFERRED_RESTORE_NONE = 0;
static constexpr uint8_t DEFERRED_RESTORE_STARTUP_DEFAULT = 1;
static constexpr uint8_t DEFERRED_RESTORE_CURRENT_FACE = 2;

static bool shouldForceClearWhenStoppingScroll();
static void scheduleCurrentSavedFaceRestoreAfterBlank(bool autoMode, const String& reason);

bool isAutoMode() { return runtimeState().mode == "auto"; }

static String normalizedMode(const char* input) {
    String mode = input ? String(input) : String();
    mode.trim();
    if (mode == "自动" || mode == "A")
        return "auto";
    if (mode == "手动" || mode == "M")
        return "manual";
    mode.toLowerCase();
    if (mode == "auto" || mode == "a")
        return "auto";
    if (mode == "manual" || mode == "m")
        return "manual";
    return mode;
}

bool setMode(const char* input, bool persistSettings, bool takeOutputControl) {
    const String mode = normalizedMode(input);
    const String oldMode = runtimeState().mode;
    const bool settingsChanged = runtimeState().mode != mode;
    // A scroll started from auto shows a transient "manual" while flash still
    // holds "auto" (also during the blank before its deferred restore). An
    // explicit manual then is a real change. Read before the stop below clears it.
    const bool endsPendingAuto = mode == "manual" &&
                                 (scrollSessionGetRestoreAuto() ||
                                  (runtimeState().deferredFaceRestoreActive &&
                                   runtimeState().deferredFaceRestoreAutoMode));
    bool changed = false;
    if (mode != "auto" && mode != "manual") {
        char inTok[25];
        RLOG_WARN("MODE", "event=reject input=%.24s origin=%.32s",
                  rinaLogToken(inTok, sizeof(inTok), mode.c_str()), rinaLogOrigin());
        return false;
    }
    if (takeOutputControl)
        setRuntimeOutputMode("control");
    cancelDeferredFaceRestore();
    clearQueuedPackedFrames();
    if (shouldForceClearWhenStoppingScroll())
        stopFirmwareScroll(false, true, false);
    if (mode == "auto") {
        if (runtimeState().mode != "auto") {
            runtimeState().mode = "auto";
            changed = true;
        }
        if (runtimeState().playback != "auto_saved_face") {
            runtimeState().playback = "auto_saved_face";
            changed = true;
        }
        if (runtimeState().paused) {
            runtimeState().paused = false;
            changed = true;
        }
        const uint32_t now = millis();
        if (runtimeState().lastAutoSwitchMs != now) {
            runtimeState().lastAutoSwitchMs = now;
            changed = true;
        }
    } else {
        if (runtimeState().mode != "manual") {
            runtimeState().mode = "manual";
            changed = true;
        }
        if (persistSettings && scrollSessionGetRestoreAuto()) {
            scrollSessionSetRestoreAuto(false);
            changed = true;
        }
        if (runtimeState().playback == "auto_saved_face") {
            runtimeState().playback = DEFAULT_PLAYBACK;
            changed = true;
        }
    }
    if (changed)
        touchRuntimeState();
    if (persistSettings && (settingsChanged || endsPendingAuto))
        scheduleRuntimeSettingsSave();
    if (settingsChanged) {
        char pbTok[17];
        RLOG_INFO("MODE",
                  "event=change from=%s to=%s origin=%.32s persist=%d take_output=%d playback=%.16s ends_pending_auto=%d",
                  oldMode.c_str(), mode.c_str(), rinaLogOrigin(), persistSettings ? 1 : 0,
                  takeOutputControl ? 1 : 0,
                  rinaLogToken(pbTok, sizeof(pbTok), runtimeState().playback.c_str()),
                  endsPendingAuto ? 1 : 0);
    }
    return true;
}

void setAutoInterval(uint32_t ms, bool persistSettings) {
    const uint32_t nextInterval = constrain(ms, MIN_AUTO_INTERVAL_MS, MAX_AUTO_INTERVAL_MS);
    if (runtimeState().autoIntervalMs == nextInterval) {
        RLOG_DEBUG("AUTO", "event=interval_unchanged value=%lu req=%lu origin=%.32s",
                   static_cast<unsigned long>(nextInterval), static_cast<unsigned long>(ms),
                   rinaLogOrigin());
        return;
    }
    const uint32_t prevInterval = runtimeState().autoIntervalMs;
    runtimeState().autoIntervalMs = nextInterval;
    touchRuntimeState();
    if (persistSettings)
        saveRuntimeSettings();
    // Slider drags change this ~8x/s: one line per second; the PROTO cmd line
    // carries the final ivl= value.
    static uint32_t sIvlLast = 0;
    static uint32_t sIvlSuppressed = 0;
    if (rinaLogRateReadyCount(sIvlLast, 1000, sIvlSuppressed)) {
        RLOG_INFO("AUTO", "event=interval from=%lu to=%lu req=%lu clamped=%d persist=%d sup=%lu origin=%.32s",
                  static_cast<unsigned long>(prevInterval), static_cast<unsigned long>(nextInterval),
                  static_cast<unsigned long>(ms), nextInterval != ms ? 1 : 0, persistSettings ? 1 : 0,
                  static_cast<unsigned long>(sIvlSuppressed), rinaLogOrigin());
        sIvlSuppressed = 0;
    }
}

static bool lastReasonStartsWith(const char* prefix) {
    return strncmp(runtimeState().lastReason, prefix, strlen(prefix)) == 0;
}

static bool playbackIsNonFaceActivity() {
    if (runtimeState().firmwareScrollActive || runtimeState().firmwareScrollPaused)
        return true;
    if (isScrollPlayback(runtimeState().playback))
        return true;
    if (lastReasonStartsWith("text_scroll_") || lastReasonStartsWith("custom_") ||
        lastReasonStartsWith("parts_") || lastReasonStartsWith("debug_"))
        return true;
    if (runtimeState().playback == DEFAULT_PLAYBACK || runtimeState().playback == "auto_saved_face")
        return false;
    return true;
}

bool applySavedFaceIndex(uint16_t index, const String& reason, const char* playback) {
    if (!ensureSavedFacesLoaded()) {
        RLOG_WARN("FACE", "event=apply_failed reason=no_faces");
        return false;
    }
    cancelDeferredFaceRestore();
    clearQueuedPackedFrames();
    const unsigned prevFace = runtimeState().autoFaceIndex;
    runtimeState().autoFaceIndex = index % runtimeAutoFaceCount();
    if (playback)
        runtimeState().playback = playback;
    String error;
    if (!applyPackedFrameQueued(runtimeAutoFaces()[runtimeState().autoFaceIndex].frameBits, reason, error)) {
        char errTok[61];
        RLOG_ERROR("FACE", "event=apply_failed idx=%u/%u err=%.60s",
                   static_cast<unsigned>(runtimeState().autoFaceIndex + 1),
                   static_cast<unsigned>(runtimeAutoFaceCount()),
                   rinaLogToken(errTok, sizeof(errTok), error.c_str()));
        return false;
    }
    setRuntimeOutputMode("control");
    {
        char faceId[25];
        char pbTok[17];
        rinaLogToken(faceId, sizeof(faceId), runtimeAutoFaces()[runtimeState().autoFaceIndex].id.c_str());
        RLOG_AT(rinaLogOriginIsRepeat() ? RINA_LOG_DEBUG : RINA_LOG_INFO, "FACE", "event=apply idx=%u/%u prev=%u req=%u id=%.24s playback=%.16s origin=%.32s",
                  static_cast<unsigned>(runtimeState().autoFaceIndex + 1),
                  static_cast<unsigned>(runtimeAutoFaceCount()), prevFace + 1U,
                  static_cast<unsigned>(index), faceId,
                  rinaLogToken(pbTok, sizeof(pbTok), runtimeState().playback.c_str()),
                  rinaLogOrigin());
    }
    return true;
}

bool applyRelativeSavedFace(int8_t delta, const String& reason) {
    if (!ensureSavedFacesLoaded())
        return false;
    int32_t next = static_cast<int32_t>(runtimeState().autoFaceIndex) + delta;
    while (next < 0)
        next += runtimeAutoFaceCount();
    next %= runtimeAutoFaceCount();
    return applySavedFaceIndex(static_cast<uint16_t>(next), reason, DEFAULT_PLAYBACK);
}

static bool applyCurrentSavedFaceForMode(const String& reason, bool autoMode) {
    if (!ensureSavedFacesLoaded())
        return false;
    const char* playback = autoMode ? "auto_saved_face" : DEFAULT_PLAYBACK;
    const uint16_t index = runtimeAutoFaceCount() > 0 ? runtimeState().autoFaceIndex % runtimeAutoFaceCount() : 0;
    const bool applied = applySavedFaceIndex(index, reason, playback);
    if (applied && autoMode)
        runtimeState().lastAutoSwitchMs = millis();
    return applied;
}

bool toggleModeFromButtonAction(const String& source) {
    const bool targetAuto = !isAutoMode();
    const bool hadOtherPlayback = playbackIsNonFaceActivity();
    RLOG_INFO("MODE", "event=toggle origin=%.32s target=%s path=%s", rinaLogOrigin(),
              targetAuto ? "auto" : "manual", hadOtherPlayback ? "blank_then_restore" : "direct");
    stopFirmwareScroll(false, false, false);
    scrollSessionSetRestoreAuto(false);
    if (!setMode(targetAuto ? "auto" : "manual", true))
        return false;
    const String restoreReason = source + (targetAuto ? "_B3_auto_current_saved_face" : "_B3_manual_current_saved_face");
    if (hadOtherPlayback) {
        applyBlankFrame(source + "_B3_clear_before_saved_face");
        scheduleCurrentSavedFaceRestoreAfterBlank(targetAuto, restoreReason);
        return true;
    }
    const bool faceApplied = applyCurrentSavedFaceForMode(restoreReason, targetAuto);
    if (!faceApplied)
        RLOG_WARN("FACE", "event=apply_failed reason=no_faces");
    return true;
}

static int16_t findStartupDefaultFaceIndex() {
    if (!ensureSavedFacesLoaded())
        return -1;
    int16_t firstDefaultIndex = -1;
    for (uint16_t i = 0; i < runtimeAutoFaceCount(); ++i) {
        if (runtimeAutoFaces()[i].isStartupDefault)
            return static_cast<int16_t>(i);
        if (runtimeAutoFaces()[i].isDefault && firstDefaultIndex < 0)
            firstDefaultIndex = static_cast<int16_t>(i);
    }
    return firstDefaultIndex >= 0 ? firstDefaultIndex : 0;
}

static bool applyStartupDefaultFaceAfterScrollStop(bool restoreAutoMode) {
    setMode(restoreAutoMode ? "auto" : "manual", false);
    runtimeState().paused = false;
    const int16_t defaultIndex = findStartupDefaultFaceIndex();
    if (defaultIndex < 0) {
        RLOG_WARN("FACE", "event=restore_failed reason=no_default_face");
        runtimeState().playback = DEFAULT_PLAYBACK;
        return false;
    }
    const char* playback = restoreAutoMode ? "auto_saved_face" : DEFAULT_PLAYBACK;
    if (!applySavedFaceIndex(static_cast<uint16_t>(defaultIndex), "firmware_text_scroll_stop_default_saved_face", playback))
        return false;
    runtimeState().lastAutoSwitchMs = millis();
    return true;
}

void cancelDeferredFaceRestore() {
    const bool changed = runtimeState().deferredFaceRestoreActive || runtimeState().deferredFaceRestoreKind != DEFERRED_RESTORE_NONE || runtimeState().deferredFaceRestoreDueMs != 0;
    runtimeState().deferredFaceRestoreActive = false;
    runtimeState().deferredFaceRestoreKind = DEFERRED_RESTORE_NONE;
    runtimeState().deferredFaceRestoreAutoMode = false;
    runtimeState().deferredFaceRestoreDueMs = 0;
    runtimeState().deferredFaceRestoreReason = String();
    if (changed)
        touchRuntimeState();
}

static void scheduleDeferredFaceRestore(uint8_t kind, bool autoMode, const String& reason) {
    runtimeState().deferredFaceRestoreActive = true;
    runtimeState().deferredFaceRestoreKind = kind;
    runtimeState().deferredFaceRestoreAutoMode = autoMode;
    runtimeState().deferredFaceRestoreDueMs = millis() + LED_STOP_CLEAR_BLANK_HOLD_MS;
    runtimeState().deferredFaceRestoreReason = reason;
    touchRuntimeState();
    RLOG_DEBUG("FACE", "event=restore_scheduled kind=%s due_in_ms=%u",
               kind == DEFERRED_RESTORE_STARTUP_DEFAULT ? "startup_default" : "current_face",
               static_cast<unsigned>(LED_STOP_CLEAR_BLANK_HOLD_MS));
}

static void scheduleStartupDefaultFaceRestoreAfterBlank(bool autoMode) { scheduleDeferredFaceRestore(DEFERRED_RESTORE_STARTUP_DEFAULT, autoMode, "firmware_text_scroll_stop_default_saved_face"); }
static void scheduleCurrentSavedFaceRestoreAfterBlank(bool autoMode, const String& reason) { scheduleDeferredFaceRestore(DEFERRED_RESTORE_CURRENT_FACE, autoMode, reason); }

void serviceDeferredFaceRestore() {
    if (!runtimeState().deferredFaceRestoreActive)
        return;
    const uint32_t now = millis();
    if (!millisReached(now, runtimeState().deferredFaceRestoreDueMs))
        return;
    const uint8_t kind = runtimeState().deferredFaceRestoreKind;
    const bool autoMode = runtimeState().deferredFaceRestoreAutoMode;
    const String reason = runtimeState().deferredFaceRestoreReason;
    cancelDeferredFaceRestore();
    RinaLogOriginScope restoreOrigin("restore_timer");
    if (runtimeState().firmwareScrollActive || runtimeState().firmwareScrollPaused) {
        RLOG_INFO("FACE", "event=restore_skipped reason=scroll_active");
        return;
    }
    if (kind == DEFERRED_RESTORE_STARTUP_DEFAULT)
        applyStartupDefaultFaceAfterScrollStop(autoMode);
    else if (kind == DEFERRED_RESTORE_CURRENT_FACE) {
        const bool faceApplied = applyCurrentSavedFaceForMode(reason, autoMode);
        if (!faceApplied)
            RLOG_WARN("FACE", "event=restore_failed reason=no_faces");
    }
}

static bool shouldForceClearWhenStoppingScroll() { return runtimeState().firmwareScrollActive || runtimeState().firmwareScrollPaused || isScrollPlayback(runtimeState().playback); }

void stopFirmwareScroll(bool restoreAuto, bool clearDisplay, bool restoreDefaultAfterClear) {
    cancelDeferredFaceRestore();
    const bool effectiveClearDisplay = clearDisplay || shouldForceClearWhenStoppingScroll();
    const ScrollStopResult r = scrollSessionStop(restoreAuto, effectiveClearDisplay);
    if (r.cleared) {
        if (restoreDefaultAfterClear && r.shouldRestoreDefault)
            scheduleStartupDefaultFaceRestoreAfterBlank(r.restoreAuto);
    } else if (r.restoreAuto)
        setMode("auto", false);
}

void takeOverExternalFrame() {
    cancelDeferredFaceRestore();
    // Unlike a user-facing scroll stop, replacing the frame has no blank phase.
    // Reset playback before setMode so a streamed "scroll" label cannot trigger
    // its stop-and-clear branch. Stop also invalidates unfinished uploads.
    scrollSessionStop(false, false, false);
    clearQueuedPackedFrames();
    setMode("manual", false, false);
}

bool startFirmwareScroll(uint16_t intervalMs, uint8_t uiFps) {
    cancelDeferredFaceRestore();
    const ScrollStartResult r = scrollSessionStart(intervalMs, isAutoMode(), uiFps);
    if (r.engagedRestoreAuto) {
        runtimeState().mode = "manual";
        RLOG_INFO("MODE", "event=change from=auto to=manual origin=%.32s reason=scroll_start restore_auto=1 persist=0",
                  rinaLogOrigin());
    }
    return r.started;
}

void serviceAutoPlayback() {
    // Edge-only hold/run line: 0 not auto, 1 paused, 2 scroll, 3 deferred, 4 no_faces, 5 run.
    static uint8_t sBlock = 0;
    uint8_t block = 5;
    if (!isAutoMode()) block = 0;
    else if (runtimeState().paused) block = 1;
    else if (runtimeState().firmwareScrollActive || runtimeState().firmwareScrollPaused) block = 2;
    else if (runtimeState().deferredFaceRestoreActive) block = 3;
    else if (runtimeAutoFaceCount() == 0) block = 4;
    if (block != sBlock) {
        sBlock = block;
        static const char* const kWhy[] = {"", "paused", "scroll", "deferred", "no_faces"};
        if (block == 5)
            RLOG_INFO("AUTO", "event=run reason=resumed ivl=%lu idx=%u/%u",
                      static_cast<unsigned long>(runtimeState().autoIntervalMs),
                      static_cast<unsigned>(runtimeState().autoFaceIndex + 1),
                      static_cast<unsigned>(runtimeAutoFaceCount()));
        else if (block != 0)
            RLOG_INFO("AUTO", "event=hold reason=%s ivl=%lu idx=%u/%u", kWhy[block],
                      static_cast<unsigned long>(runtimeState().autoIntervalMs),
                      static_cast<unsigned>(runtimeState().autoFaceIndex + 1),
                      static_cast<unsigned>(runtimeAutoFaceCount()));
    }
    if (block != 5)
        return;
    const uint32_t now = millis();
    if (runtimeState().lastAutoSwitchMs == 0) {
        runtimeState().lastAutoSwitchMs = now;
        return;
    }
    if (now - runtimeState().lastAutoSwitchMs < runtimeState().autoIntervalMs)
        return;
    RinaLogOriginScope autoOrigin("auto_timer");
    const uint32_t lateMs = now - runtimeState().lastAutoSwitchMs - runtimeState().autoIntervalMs;
    runtimeState().lastAutoSwitchMs = now;
    runtimeState().autoFaceIndex = (runtimeState().autoFaceIndex + 1) % runtimeAutoFaceCount();
    runtimeState().playback = "auto_saved_face";
    String error;
    if (!applyPackedFrameQueued(runtimeAutoFaces()[runtimeState().autoFaceIndex].frameBits, "firmware_auto_saved_face", error)) {
        char errTok[61];
        RLOG_ERROR("AUTO", "event=step_failed idx=%u/%u err=%.60s",
                   static_cast<unsigned>(runtimeState().autoFaceIndex + 1),
                   static_cast<unsigned>(runtimeAutoFaceCount()),
                   rinaLogToken(errTok, sizeof(errTok), error.c_str()));
    } else {
        // One INFO line per step. Only intervals under 1 s can exceed the 1 line/s limit; the
        // suppressed steps are counted in sup=.
        static uint32_t sStepLast = 0;
        static uint32_t sStepSup = 0;
        if (rinaLogRateReadyCount(sStepLast, 1000, sStepSup)) {
            char faceId[25];
            rinaLogToken(faceId, sizeof(faceId), runtimeAutoFaces()[runtimeState().autoFaceIndex].id.c_str());
            RLOG_INFO("AUTO", "event=step idx=%u/%u id=%.24s ivl=%lu late_ms=%lu sup=%lu",
                      static_cast<unsigned>(runtimeState().autoFaceIndex + 1),
                      static_cast<unsigned>(runtimeAutoFaceCount()), faceId,
                      static_cast<unsigned long>(runtimeState().autoIntervalMs),
                      static_cast<unsigned long>(lateMs), static_cast<unsigned long>(sStepSup));
            sStepSup = 0;
        }
    }
}
