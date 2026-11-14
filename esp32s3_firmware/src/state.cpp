#include "state.h"
#include "serial_log.h"
#include "utils.h"
#include <esp_heap_caps.h>
#include <string.h>
#include <cctype>
#include <charconv>

static constexpr size_t SCROLL_FRAME_BUFFER_BYTES =
    static_cast<size_t>(MAX_SCROLL_FRAMES) * static_cast<size_t>(FRAME_BYTES);

// Trivial storage. Scroll pointers stay null until initRuntimeScrollFrameBuffer
// allocates source text, then the frame buffer (that order is load-bearing).
static uint16_t sAutoFaceCount = 0;
static uint8_t sFrameBits[FRAME_BYTES] = {};
static uint8_t* sScrollFrameBits = nullptr;
static bool sScrollFrameBitsInPsram = false;
static char* sScrollSourceText = nullptr;
static bool sFsMounted = false;

RuntimeState& runtimeState() {
    static RuntimeState state;
    return state;
}

RuntimeFace* runtimeAutoFaces() {
    static RuntimeFace faces[MAX_AUTO_FACES];
    return faces;
}

uint16_t& runtimeAutoFaceCount() {
    return sAutoFaceCount;
}

uint8_t* runtimeFrameBits() {
    return sFrameBits;
}

bool initRuntimeScrollFrameBuffer() {
    if (sScrollSourceText == nullptr) {
        const size_t textBytes = static_cast<size_t>(MAX_SCROLL_TEXT_BYTES) + 1U;
        if (ESP.getPsramSize() > 0) {
            sScrollSourceText = static_cast<char*>(
                heap_caps_malloc(textBytes, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
        }
        if (sScrollSourceText == nullptr) {
            sScrollSourceText = static_cast<char*>(
                heap_caps_malloc(textBytes, MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT));
        }
        if (sScrollSourceText != nullptr) {
            sScrollSourceText[0] = '\0';
        } else {
            RLOG_WARN("SYS", "event=scroll_buffer kind=text ok=0 text_buf=0");
        }
    }

    if (sScrollFrameBits != nullptr)
        return true;

    if (ESP.getPsramSize() > 0) {
        sScrollFrameBits = static_cast<uint8_t*>(
            heap_caps_malloc(SCROLL_FRAME_BUFFER_BYTES, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
        sScrollFrameBitsInPsram = sScrollFrameBits != nullptr;
    }

    if (sScrollFrameBits == nullptr) {
        sScrollFrameBits = static_cast<uint8_t*>(
            heap_caps_malloc(SCROLL_FRAME_BUFFER_BYTES, MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT));
        sScrollFrameBitsInPsram = false;
        if (sScrollFrameBits == nullptr) {
            RLOG_ERROR("SYS", "event=scroll_buffer ok=0 need=%u",
                       static_cast<unsigned>(SCROLL_FRAME_BUFFER_BYTES));
            return false; // 说明文字滚动、帧缓存或播放状态处理。
        }
    }

    memset(sScrollFrameBits, 0, SCROLL_FRAME_BUFFER_BYTES);
    RLOG_AT(sScrollFrameBitsInPsram && sScrollSourceText ? RINA_LOG_INFO : RINA_LOG_WARN, "SYS",
            "event=scroll_buffer ok=1 bytes=%u where=%s text_buf=%d",
            static_cast<unsigned>(SCROLL_FRAME_BUFFER_BYTES),
            sScrollFrameBitsInPsram ? "psram" : "sram", sScrollSourceText ? 1 : 0);
    return true;
}

bool runtimeScrollFrameBufferReady() {
    return sScrollFrameBits != nullptr;
}

uint8_t* runtimeScrollFrameBits(uint16_t index) {
    if (index >= MAX_SCROLL_FRAMES || sScrollFrameBits == nullptr)
        return nullptr;
    return sScrollFrameBits + (static_cast<size_t>(index) * FRAME_BYTES);
}

ScrollTimelineMeta& runtimeScrollMeta() {
    static ScrollTimelineMeta meta;
    return meta;
}

char* runtimeScrollSourceText() {
    return sScrollSourceText;
}

bool runtimeScrollSourceTextReady() {
    return sScrollSourceText != nullptr;
}

void invalidateScrollUploadLocked() {
    // EH-A：坏帧数据使播放缓存失效，但有意保留 sourceText / timelineId /
    // fontId / generatorVersion，恢复路径仍可从文本重建预览。
    ScrollTimelineMeta& meta = runtimeScrollMeta();
    meta.uploadComplete = false;
    meta.framesReceived = 0;
    meta.totalFramesExpected = 0;
    meta.nextChunkIndex = 0;
}

void clearScrollTimelineMetaLocked() {
    invalidateScrollUploadLocked();
    ScrollTimelineMeta& meta = runtimeScrollMeta();
    meta.timelineId[0] = '\0';
    meta.fontId[0] = '\0';
    meta.generatorVersion[0] = '\0';
    meta.sourceTextByteLength = 0;
    meta.hasSourceText = false;
    meta.uiFps = 0;
    char* text = runtimeScrollSourceText();
    if (text != nullptr)
        text[0] = '\0';
}

bool& runtimeFsMounted() {
    return sFsMounted;
}

uint32_t runtimeStateVersion() {
    return runtimeState().stateVersion;
}

void touchRuntimeState() {
    ++runtimeState().stateVersion;
    if (runtimeState().stateVersion == 0)
        runtimeState().stateVersion = 1;
}

void touchRuntimeStateSlow() {
    runtimeState().slowUiDirty = true;
}

void serviceRuntimeSlowStatePublish() {
    RuntimeState& state = runtimeState();
    if (!state.slowUiDirty)
        return;
    const uint32_t now = millis();
    if (!millisElapsed(now, state.lastSlowUiPublishMs, POWER_SLOW_PUBLISH_MS))
        return;
    state.slowUiDirty = false;
    state.lastSlowUiPublishMs = now;
    touchRuntimeState();
}

static bool outputReasonBase(const char* reason, size_t length, const char*& mode) {
    if (length == 7 && strncmp(reason, "lipsync", length) == 0) {
        mode = "lipSync";
        return true;
    }
    if (length == 11 && strncmp(reason, "live_preset", length) == 0) {
        mode = "performance";
        return true;
    }
    if (length == 5 && strncmp(reason, "video", length) == 0) {
        mode = "video";
        return true;
    }
    return false;
}

static bool canonicalOutputUuid(const char* value, size_t length) {
    if (!value || length != 36)
        return false;
    for (size_t i = 0; i < length; ++i) {
        const bool hyphen = i == 8 || i == 13 || i == 18 || i == 23;
        const char c = value[i];
        if (hyphen) {
            if (c != '-')
                return false;
        } else if (!std::isxdigit(static_cast<unsigned char>(c))) {
            return false;
        }
    }
    return true;
}

static bool outputPosition(const char* value, uint32_t& positionMs) {
    if (!value || !value[0])
        return false;
    // Digits only: from_chars rejects signs and whitespace and reports overflow.
    const char* end = value + strlen(value);
    uint32_t parsed = 0;
    const std::from_chars_result result = std::from_chars(value, end, parsed);
    if (result.ec != std::errc() || result.ptr != end)
        return false;
    positionMs = parsed;
    return true;
}

void parseOutputFrameReason(const char* reason, OutputFrameDescriptor& out) {
    out = OutputFrameDescriptor{};
    if (!reason || !reason[0])
        return;

    const char* firstColon = strchr(reason, ':');
    const size_t baseLength = firstColon ? static_cast<size_t>(firstColon - reason) : strlen(reason);
    const char* mode = nullptr;
    if (!outputReasonBase(reason, baseLength, mode))
        return;
    strlcpy(out.mode, mode, sizeof(out.mode));

    // Legacy exact reasons carry a mode but intentionally have no stream identity.
    if (!firstColon)
        return;
    const char* stream = firstColon + 1;
    const char* secondColon = strchr(stream, ':');
    if (!secondColon)
        return;
    const size_t streamLength = static_cast<size_t>(secondColon - stream);
    uint32_t positionMs = 0;
    if (!canonicalOutputUuid(stream, streamLength) ||
        !outputPosition(secondColon + 1, positionMs))
        return;

    memcpy(out.streamID, stream, streamLength);
    out.streamID[streamLength] = '\0';
    out.positionMs = positionMs;
}

void setRuntimeOutputMode(const char* mode, const char* streamID, uint32_t positionMs) {
    if (!mode || !mode[0])
        mode = "control";
    if (!streamID)
        streamID = "";
    RuntimeState& state = runtimeState();
    const bool changed = state.outputMode != mode ||
                         strcmp(state.outputStreamID, streamID) != 0 ||
                         state.outputPositionMs != positionMs;
    if (!changed)
        return;
    const bool modeOrStream = state.outputMode != mode || strcmp(state.outputStreamID, streamID) != 0;
#if ENABLE_SERIAL_DIAGNOSTICS
    char oldMode[16];
    char oldStream[9];
    if (modeOrStream) {
        snprintf(oldMode, sizeof(oldMode), "%s", state.outputMode.c_str());
        snprintf(oldStream, sizeof(oldStream), "%s", state.outputStreamID);
    }
#endif
    state.outputMode = mode;
    strlcpy(state.outputStreamID, streamID, sizeof(state.outputStreamID));
    state.outputPositionMs = positionMs;
    touchRuntimeState();
#if ENABLE_SERIAL_DIAGNOSTICS
    if (modeOrStream) {
        // Mode transitions always log. A stream-id-only change (clients alternating
        // SET_FRAME) is limited to 1 line/s with a suppressed count.
        static uint32_t sStreamChgLast = 0;
        static uint32_t sStreamChgSup = 0;
        const bool modeChanged = oldMode[0] == 0 || strcmp(oldMode, state.outputMode.c_str()) != 0;
        // Whoever returns the output to "control" while a SET_FRAME stream is live ends it.
        if (modeChanged && g_rinaLogStreamActive && state.outputMode == "control")
            rinaLogNoteStreamStop("%s", rinaLogOrigin());
        if (modeChanged || rinaLogRateReadyCount(sStreamChgLast, 1000, sStreamChgSup)) {
            RLOG_INFO("OUTPUT", "event=change from=%s to=%s from_stream=%.8s stream=%.8s origin=%.32s sup=%lu",
                      oldMode, state.outputMode.c_str(), oldStream, state.outputStreamID, rinaLogOrigin(),
                      static_cast<unsigned long>(sStreamChgSup));
            sStreamChgSup = 0;
        }
    }
#else
    (void)modeOrStream;
#endif
}

void setRuntimeOutputFromFrameReason(const char* reason) {
    OutputFrameDescriptor descriptor;
    parseOutputFrameReason(reason, descriptor);
    setRuntimeOutputMode(descriptor.mode, descriptor.streamID, descriptor.positionMs);
}
