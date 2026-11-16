#include "protocol.h"
#include "transport.h"
#include "config.h"
#include "state.h"
#include "sync.h"
#include "led_renderer.h"
#include "led_driver.h"
#include "storage.h"
#include "faces.h"
#include "buttons.h"
#include "button_animations.h"
#include "power_monitor.h"
#include "scroll_session.h"
#include "wifi_manager.h"
#include "board_identity.h"
#include "group_math.h"
#include "transport_ble.h"
#include "utils.h"
#include "psram_json.h"
#include "serial_log.h"
#include <ArduinoJson.h>
#include <LittleFS.h>
#include <esp_heap_caps.h>
#include <esp_timer.h>
#include <math.h>
#include <string.h>
#include <freertos/task.h>

using rinalink::Carrier;
using rinalink::ClientId;
using rinalink::ITransport;
using rinalink::FRAME_MAGIC;
using rinalink::FRAME_HEADER_BYTES;
using rinalink::MAX_PAYLOAD_BYTES;
using rinalink::MAX_CLIENTS;
using rinalink::INBOUND_BUFFER_BYTES;
using rinalink::FLAG_MORE;
using rinalink::transportFrame;
using rinalink::transportPushInbound;

// --- Message types (docs/RINALINK_PROTOCOL_V1.md §3) --------------------------------
namespace msg {
constexpr uint8_t CMD              = 0x01;
constexpr uint8_t GET_STATUS       = 0x02;
constexpr uint8_t GET_POWER        = 0x03;
constexpr uint8_t GET_SCROLL_META  = 0x04;
constexpr uint8_t GET_PREVIEW_SYNC = 0x05;
constexpr uint8_t PING             = 0x06;
constexpr uint8_t SET_FRAME        = 0x10;
constexpr uint8_t GET_FRAME        = 0x11;
constexpr uint8_t BLOB_BEGIN       = 0x20;
constexpr uint8_t BLOB_CHUNK       = 0x21;
constexpr uint8_t BLOB_END         = 0x22;
constexpr uint8_t BLOB_ABORT       = 0x23;
constexpr uint8_t GET_FACES        = 0x24;
constexpr uint8_t ERR              = 0xFF;
constexpr uint8_t EV_PREVIEW_SYNC  = 0x90;
constexpr uint8_t EV_STATUS        = 0x91;
constexpr uint8_t EV_POWER         = 0x92;
constexpr uint8_t EV_WIFI          = 0x93;
constexpr uint8_t EV_LOG           = 0x94;
constexpr uint8_t EV_WIFI_SCAN     = 0x95;
} // namespace msg

// --- Blob upload/download session (§3.3) --------------------------------------------
enum class BlobKind : uint8_t { None = 0, Scroll, Faces, ScrollBitmap };

struct BlobSession {
    BlobKind kind = BlobKind::None;
    uint32_t expectedOffset = 0;
    uint32_t totalBytes = 0;
    uint32_t lastActivityMs = 0;
    uint32_t generation = 0;

    // scroll
    ScrollUploadTxn txn;
    uint8_t* scrollBuf = nullptr;
    size_t scrollCap = 0;
    uint16_t totalFrames = 0;
    uint16_t framesReceived = 0;
    bool append = false;
    bool hasExplicitTiming = false;
    uint16_t intervalMs = DEFAULT_SCROLL_INTERVAL_MS;
    uint8_t uiFps = 0;
    String scrollTimelineId;
    String scrollFontId;
    String scrollGeneratorVersion;
    String scrollSourceText;

    // faces
    uint8_t* facesBuf = nullptr;
    size_t facesCap = 0;
    bool facesConditional = false;
    uint32_t facesExpectedGen = 0;
    String facesExpectedBootId;

    // scroll_bitmap (§7.1): raw bitmap bytes are staged here. At BLOB_END, every
    // frame is expanded into a full PSRAM staging buffer BEFORE
    // scrollSessionPublishReplace() is called, so a BLOB_ABORT or a validation
    // failure before that point never disturbs the currently-playing timeline.
    // Expansion itself is deterministic bit math. Publish then copies those
    // bytes into the live buffer and flips count and meta together; a rejected
    // publish leaves the old timeline untouched. Staging is freed after publish.
    uint8_t* bitmapBuf = nullptr;
    uint16_t bitmapWidth = 0;
    uint16_t bitmapStride = 0;
    uint32_t bitmapTotalBytes = 0;
    uint16_t bitmapFrameCount = 0;
    String bitmapTimelineId;
    String bitmapFontId;
    String bitmapGeneratorVersion;
    String bitmapSourceText;
    // Board group v1 (§1.4): optional viewport into a wider virtual/stitched
    // screen. bitmapViewportX defaults to 0 so scrollBitmapPixelLit() is
    // unchanged when a legacy (non-group) upload never sets these.
    bool bitmapHasViewport = false;
    uint32_t bitmapVirtualWidth = 0;
    uint32_t bitmapViewportX = 0;

    void reset() {
        if (scrollBuf) {
            heap_caps_free(scrollBuf);
            scrollBuf = nullptr;
        }
        scrollCap = 0;
        scrollTimelineId = "";
        scrollFontId = "";
        scrollGeneratorVersion = "";
        scrollSourceText = "";
        if (facesBuf) {
            heap_caps_free(facesBuf);
            facesBuf = nullptr;
        }
        facesCap = 0;
        facesConditional = false;
        facesExpectedGen = 0;
        facesExpectedBootId = "";
        if (bitmapBuf) {
            heap_caps_free(bitmapBuf);
            bitmapBuf = nullptr;
        }
        bitmapWidth = 0;
        bitmapStride = 0;
        bitmapTotalBytes = 0;
        bitmapFrameCount = 0;
        bitmapTimelineId = "";
        bitmapFontId = "";
        bitmapGeneratorVersion = "";
        bitmapSourceText = "";
        bitmapHasViewport = false;
        bitmapVirtualWidth = 0;
        bitmapViewportX = 0;
        kind = BlobKind::None;
        expectedOffset = 0;
        totalBytes = 0;
        lastActivityMs = 0;
        generation = 0;
        totalFrames = 0;
        framesReceived = 0;
        append = false;
        hasExplicitTiming = false;
    }
};

// --- Client table ---------------------------------------------------------------------
struct ClientSlot {
    bool used = false;
    ITransport* transport = nullptr;
    Carrier carrier = Carrier::None;
    uint8_t* inbound = nullptr;
    size_t inboundLen = 0;
    portMUX_TYPE mux = portMUX_INITIALIZER_UNLOCKED;

    // Registry contract (see transport.h): these flags are set from any task
    // under g_registryMux and consumed/cleared only at the start of
    // serviceProtocol() on the loop task. Inbound fields below use mux instead.
    // No other field here is ever mutated
    // off the loop task once a slot is claimed.
    bool connectPending = false;
    bool disconnectPending = false;
    // Inbound framing loss is guarded by mux, together with inboundLen.
    bool resyncNeeded = false;
    size_t oversizedBytesRemaining = 0;

    bool subPreview = true;
    bool subStatus = true;
    bool subPower = true;
    bool subLog = false;

    bool havePreviewSeq = false;
    uint32_t lastPreviewSeq = 0;
    uint32_t lastPreviewSentMs = 0;

    bool haveStatusVersion = false;
    uint32_t lastStatusVersion = 0;
    uint32_t lastStatusSentMs = 0;

    uint32_t lastPowerSentMs = 0;
    bool haveChargingSent = false;
    bool lastChargingSent = false;
    bool wifiEventPending = false;
    // This client is owed the finished wifi_scan result (EV_WIFI_SCAN).
    bool wifiScanEventPending = false;

    // Logging-only metadata (never read for behaviour).
    const char* disconnectWhy = nullptr; // fixed strings only
    uint32_t logConnId = 0;
    uint32_t connectedAtMs = 0;
    uint32_t logSkipBytes = 0;   // malformed inbound bytes skipped since the last report
    uint32_t logSkipTotal = 0;   // ... and since connect
    uint32_t logSkipLastMs = 0;

    BlobSession blob;
};

static ClientSlot g_clients[MAX_CLIENTS];

// --- Logging helpers (no behaviour) ---------------------------------------------------
// LOG_ONLY(stmt): statement that exists only for the serial log; compiled out (not just
// silenced) when ENABLE_SERIAL_DIAGNOSTICS=0.
#if ENABLE_SERIAL_DIAGNOSTICS
#define LOG_ONLY(...) __VA_ARGS__
#else
#define LOG_ONLY(...)
#endif
static uint32_t g_connSerial = 0;

[[maybe_unused]] static const char* carrierName(Carrier c) {
    switch (c) {
    case Carrier::Tcp: return "tcp";
    case Carrier::Ble: return "ble";
    default: return "none";
    }
}
#define CL_ARGS(c) carrierName((c).carrier), static_cast<unsigned>(&(c) - g_clients)

[[maybe_unused]] static const char* msgTypeName(uint8_t t) {
    switch (t) {
    case msg::CMD: return "cmd";
    case msg::GET_STATUS: return "get_status";
    case msg::GET_POWER: return "get_power";
    case msg::GET_SCROLL_META: return "get_scroll_meta";
    case msg::GET_PREVIEW_SYNC: return "get_preview_sync";
    case msg::PING: return "ping";
    case msg::SET_FRAME: return "set_frame";
    case msg::GET_FRAME: return "get_frame";
    case msg::BLOB_BEGIN: return "blob_begin";
    case msg::BLOB_CHUNK: return "blob_chunk";
    case msg::BLOB_END: return "blob_end";
    case msg::BLOB_ABORT: return "blob_abort";
    case msg::GET_FACES: return "get_faces";
    default: return nullptr;
    }
}

// Polled/high-frequency commands are not INFO: idle INFO volume must stay ~0.
[[maybe_unused]] static RinaLogLevel cmdLogLevel(const char* cmd) {
    if (strncmp(cmd, "set_hint_led", 13) == 0) return RINA_LOG_TRACE;
    if (strcmp(cmd, "clock_sample") == 0 || strcmp(cmd, "get_info") == 0 ||
        strcmp(cmd, "wifi_status") == 0 || strcmp(cmd, "wifi_scan_result") == 0)
        return RINA_LOG_DEBUG;
    return RINA_LOG_INFO;
}

// Request being dispatched on the loop task (logging only).
static struct {
    bool active = false;
    bool replied = false;
    bool errored = false;
    uint8_t type = 0;
    uint8_t seq = 0;
    char cmd[25] = "-";
    uint64_t startUs = 0;
} g_req;

[[maybe_unused]] static unsigned long reqElapsedUs() {
    return g_req.active ? static_cast<unsigned long>(esp_timer_get_time() - g_req.startUs) : 0UL;
}
static bool g_rebootPending = false;
static uint32_t g_rebootAtMs = 0;

// Guards the connect/disconnect claim of g_clients[i].used/transport/carrier plus
// the connectPending/disconnectPending flags. See transport.h for the contract.
static portMUX_TYPE g_registryMux = portMUX_INITIALIZER_UNLOCKED;

static bool clientActive(const ClientSlot& c) {
    portENTER_CRITICAL(&g_registryMux);
    const bool active = c.used && !c.disconnectPending && !c.connectPending;
    portEXIT_CRITICAL(&g_registryMux);
    return active;
}


// Only one client may hold an in-progress "scroll" blob upload at a time (item 10).
static int g_activeScrollBlobSlot = -1;

// Pending wifi_scan requesters (item 4): only one scan can be in flight, but
// several clients may ask for it; each is owed the result. An entry stays set
// until that client has received its EV_WIFI_SCAN (or disconnected). Delivery is
// tracked per client in ClientSlot::wifiScanEventPending.
static bool g_wifiScanRequester[MAX_CLIENTS] = {};
// The finished result has reached at least one client, so a requester that
// leaves while still owed need not hand it to the others.
static bool g_wifiScanResultDelivered = false;

// EV_LOG ring (item 9): filled from any task via the serial_log sink, drained on
// the loop task by serviceProtocolEvents().
struct LogRingEntry {
    char level = 'I';
    char tag[16] = {0};
    char msg[160] = {0};
};
constexpr uint8_t LOG_RING_CAP = 16;
static LogRingEntry* g_logRing = nullptr;
static uint8_t g_logHead = 0;
static uint8_t g_logCount = 0;
static portMUX_TYPE g_logRingMux = portMUX_INITIALIZER_UNLOCKED;

static void protocolLogSink(char level, const char* tag, const char* msg) {
    if (!g_logRing)
        return;
    portENTER_CRITICAL(&g_logRingMux);
    LogRingEntry& e = g_logRing[g_logHead];
    e.level = level;
    strlcpy(e.tag, tag ? tag : "", sizeof(e.tag));
    strlcpy(e.msg, msg ? msg : "", sizeof(e.msg));
    g_logHead = (uint8_t)((g_logHead + 1) % LOG_RING_CAP);
    if (g_logCount < LOG_RING_CAP)
        g_logCount++;
    portEXIT_CRITICAL(&g_logRingMux);
}

// Releases the exclusive scroll-blob slot claim (item 10) if `c` currently holds it,
// then resets the blob session. Use this instead of calling c.blob.reset() directly
// so the exclusivity tracker never gets stuck on a client that aborted/disconnected.
[[maybe_unused]] static const char* blobKindName(BlobKind k) {
    switch (k) {
    case BlobKind::Scroll: return "scroll";
    case BlobKind::ScrollBitmap: return "scroll_bitmap";
    case BlobKind::Faces: return "faces";
    default: return "none";
    }
}

static void resetBlob(ClientSlot& c) {
    int selfSlot = static_cast<int>(&c - g_clients);
    if ((c.blob.kind == BlobKind::Scroll || c.blob.kind == BlobKind::ScrollBitmap) &&
        g_activeScrollBlobSlot == selfSlot) {
        RLOG_DEBUG("BLOB", "event=owner_release from=%d", selfSlot);
        g_activeScrollBlobSlot = -1;
    }
    c.blob.reset();
}

// Loop-task only. A stopped/replaced timeline invalidates outstanding uploads
// from every carrier, including a bitmap still staged before publish.
static void expireBlobSessions() {
    const uint32_t generation = scrollSessionGeneration();
    const uint32_t now = millis();
    for (auto& client : g_clients) {
        const auto& blob = client.blob;
        if (blob.kind == BlobKind::None)
            continue;
        const bool scroll = blob.kind == BlobKind::Scroll || blob.kind == BlobKind::ScrollBitmap;
        if ((scroll && blob.generation != generation) ||
            static_cast<uint32_t>(now - blob.lastActivityMs) >= 30000) {
            RLOG_WARN("BLOB", "event=expired client=%s#%u kind=%s reason=%s at=%lu/%lu gen=%lu->%lu",
                      CL_ARGS(client), blobKindName(blob.kind),
                      (scroll && blob.generation != generation) ? "superseded" : "idle",
                      (unsigned long)blob.expectedOffset, (unsigned long)blob.totalBytes,
                      (unsigned long)blob.generation, (unsigned long)generation);
            resetBlob(client);
        }
    }
}

// --- Framing / reply helpers -----------------------------------------------------------
// isEvent=true marks unsolicited events so a back-pressured carrier (TCP) can drop
// the send instead of blocking loop() (item 6/8). A dropped EVENT (isEvent=true,
// ok=false) is expected under back-pressure and must NOT tear the client down --
// only a failed reply/request-response send (isEvent=false) unregisters the
// client; the actual teardown happens at the top of the next serviceProtocol()
// pass (item 1/8).
static bool sendFrame(ClientSlot& c, uint8_t type, uint8_t seq, uint8_t flags,
                      const uint8_t* payload, uint16_t len, bool isEvent = false) {
    if (!clientActive(c)) return false;
    // A claimed slot's transport is stable until loop-task finalization.
    if (!c.transport) return false;
    static uint8_t buf[FRAME_HEADER_BYTES + MAX_PAYLOAD_BYTES];
    size_t total = transportFrame(buf, type, seq, flags, payload, len);
    uint8_t slot = static_cast<uint8_t>(&c - g_clients);
    bool ok = c.transport->send(ClientId{slot}, buf, total, isEvent);
    if (!ok && !isEvent) {
        RLOG_WARN("PROTO", "event=send_failed client=%s#%u type=0x%02x seq=%u bytes=%u action=disconnect",
                  CL_ARGS(c), (unsigned)type, (unsigned)seq, (unsigned)total);
        rinalink::transportNoteDisconnectReason(ClientId{slot}, "send_failed");
        rinalink::transportUnregisterClient(ClientId{slot});
    }
    return ok;
}

// Single JSON emitter for every reply/event path. Serializes into one shared
// scratch buffer (sized for the largest known reply, GET_SCROLL_META's
// sourceText) and, if the result does not fit in one MAX_PAYLOAD_BYTES frame,
// splits it into multiple frames with FLAG_MORE set on all but the last (same
// type/seq). The iOS client already aggregates MORE frames. Consolidates the
// former sendJsonReply / sendEvent / sendErrorReply / sendJsonReplyChunked.
static bool emitJson(ClientSlot& c, uint8_t type, uint8_t seq, uint8_t flags, JsonDocument& doc,
                     bool isEvent = false) {
    // A source byte can become six JSON bytes (\u00XX). Measure before
    // emitting any frame so MORE never disguises a truncated document.
    constexpr size_t kScratchCap = static_cast<size_t>(MAX_SCROLL_TEXT_BYTES) * 6U + 2048U;
    static char scratch[kScratchCap];
    const size_t required = measureJson(doc);
    if (doc.overflowed() || required >= kScratchCap) {
        if (isEvent) return false;
        RLOG_ERROR("PROTO", "event=reply_overflow client=%s#%u type=0x%02x seq=%u required=%u cap=%u is_event=%d",
                   CL_ARGS(c), (unsigned)type, (unsigned)seq, (unsigned)required,
                   (unsigned)kScratchCap, isEvent ? 1 : 0);
        static const char error[] = "{\"ok\":false,\"code\":507,\"error\":\"JSON response exceeds capacity\"}";
        return sendFrame(c, msg::ERR, seq, 0,
                         reinterpret_cast<const uint8_t*>(error), sizeof(error) - 1);
    }
    const size_t n = serializeJson(doc, scratch, kScratchCap);
    if (n != required) {
        RLOG_ERROR("PROTO", "event=reply_serialize_mismatch client=%s#%u type=0x%02x n=%u required=%u",
                   CL_ARGS(c), (unsigned)type, (unsigned)n, (unsigned)required);
        return false;
    }
    if (n == 0) {
        return sendFrame(c, type, seq, flags, nullptr, 0, isEvent);
    }
    size_t off = 0;
    while (off < n) {
        size_t chunk = n - off;
        if (chunk > MAX_PAYLOAD_BYTES)
            chunk = MAX_PAYLOAD_BYTES;
        bool more = (off + chunk) < n;
        uint8_t outFlags = static_cast<uint8_t>(flags | (more ? FLAG_MORE : 0));
        if (!sendFrame(c, type, seq, outFlags,
                       reinterpret_cast<const uint8_t*>(scratch + off),
                       (uint16_t)chunk, isEvent))
            return false;
        off += chunk;
    }
    return true;
}

#if ENABLE_SERIAL_DIAGNOSTICS
// Slider-driven commands arrive at ~8 Hz from the Mac app. Their OK result is
// rate-limited to 1 line/s (suppressed count included) and the last suppressed
// one is flushed from serviceProtocol(), so the final value is always logged.
static bool isSliderCmd(const char* c) {
    return strcmp(c, "set_brightness") == 0 || strcmp(c, "set_color") == 0 ||
           strcmp(c, "set_auto_interval") == 0 || strcmp(c, "set_scroll_interval") == 0 ||
           strcmp(c, "scroll_seek") == 0;
}

// Resulting board value for the commands that set one (read after the handler ran).
static void cmdValueText(const char* cmd, char* key, size_t kn, char* out, size_t n) {
    snprintf(key, kn, "-");
    if (strcmp(cmd, "set_brightness") == 0)
        snprintf(key, kn, "bri"), snprintf(out, n, "%u", static_cast<unsigned>(runtimeState().brightness));
    else if (strcmp(cmd, "set_color") == 0)
        snprintf(key, kn, "color"), snprintf(out, n, "%.8s", runtimeState().colorHex.c_str());
    else if (strcmp(cmd, "set_auto_interval") == 0)
        snprintf(key, kn, "ivl"), snprintf(out, n, "%lu", static_cast<unsigned long>(runtimeState().autoIntervalMs));
    else if (strcmp(cmd, "set_mode") == 0)
        snprintf(key, kn, "mode"), snprintf(out, n, "%.12s", runtimeState().mode.c_str());
    else if (strcmp(cmd, "apply_saved_face") == 0)
        snprintf(key, kn, "face"), snprintf(out, n, "%u", static_cast<unsigned>(runtimeState().autoFaceIndex + 1));
    else
        snprintf(out, n, "-");
}

static struct {
    bool pending = false;
    char client[12] = "";
    char cmd[25] = "";
    uint8_t seq = 0;
    unsigned long us = 0;
    char vk[8] = "-";   // value key and text snapshotted when the reply was sent
    char val[24] = "-";
    uint32_t lastMs = 0;
    uint32_t suppressed = 0;
} g_sliderLog;

static void emitSliderResult() {
    RLOG_INFO("PROTO", "event=cmd client=%s seq=%u cmd=%.24s res=ok us=%lu err=- vk=%s val=%s sup=%lu",
              g_sliderLog.client,
              (unsigned)g_sliderLog.seq, g_sliderLog.cmd, g_sliderLog.us, g_sliderLog.vk, g_sliderLog.val,
              static_cast<unsigned long>(g_sliderLog.suppressed));
    g_sliderLog.pending = false;
    g_sliderLog.suppressed = 0;
    g_sliderLog.lastMs = millis();
}

// force: also flush a pending result younger than 1 s (used before any other log line
// that must not overtake it, and when a different client/command arrives).
static void flushSliderResult(bool force = false) {
    if (g_sliderLog.pending && (force || millis() - g_sliderLog.lastMs >= 1000))
        emitSliderResult();
}

// Called before a handler can log: a pending (rate-limited) slider result must not be
// overtaken by lines of a different command. The same client repeating the same slider
// command keeps accumulating, so the 1 line/s limit still holds.
static void flushSliderResultBefore(const ClientSlot& c, const char* cmd) {
    if (!g_sliderLog.pending)
        return;
    char who[sizeof(g_sliderLog.client)];
    snprintf(who, sizeof(who), "%s#%u", CL_ARGS(c));
    if (!(isSliderCmd(cmd) && strcmp(who, g_sliderLog.client) == 0 && strcmp(cmd, g_sliderLog.cmd) == 0))
        flushSliderResult(true);
}
#endif

static bool sendJsonReply(ClientSlot& c, uint8_t reqType, uint8_t seq, JsonDocument& doc) {
    const bool sent = emitJson(c, static_cast<uint8_t>(reqType | 0x80), seq, 0, doc, false);
#if ENABLE_SERIAL_DIAGNOSTICS
    if (g_req.active) {
        g_req.replied = true;
        if (reqType == msg::CMD) {
            const bool ok = doc["ok"] | false;
            if (ok && isSliderCmd(g_req.cmd)) {
                char who[sizeof(g_sliderLog.client)];
                snprintf(who, sizeof(who), "%s#%u", CL_ARGS(c));
                if (strcmp(who, g_sliderLog.client) != 0 || strcmp(g_req.cmd, g_sliderLog.cmd) != 0)
                    flushSliderResult(true);
                memcpy(g_sliderLog.client, who, sizeof(who));
                strlcpy(g_sliderLog.cmd, g_req.cmd, sizeof(g_sliderLog.cmd));
                g_sliderLog.seq = seq;
                g_sliderLog.us = reqElapsedUs();
                cmdValueText(g_sliderLog.cmd, g_sliderLog.vk, sizeof(g_sliderLog.vk), g_sliderLog.val,
                             sizeof(g_sliderLog.val));
                if (g_sliderLog.lastMs == 0 || millis() - g_sliderLog.lastMs >= 1000)
                    emitSliderResult();
                else {
                    g_sliderLog.pending = true;
                    ++g_sliderLog.suppressed;
                }
                return sent;
            }
            flushSliderResult(true);
            char vk[8];
            char val[24];
            cmdValueText(g_req.cmd, vk, sizeof(vk), val, sizeof(val));
            char errTok[61];
            rinaLogToken(errTok, sizeof(errTok), ok ? "-" : (doc["error"] | "-"));
            RLOG_AT(ok ? cmdLogLevel(g_req.cmd) : RINA_LOG_WARN, "PROTO",
                    "event=cmd client=%s#%u seq=%u cmd=%.24s res=%s us=%lu err=%.60s vk=%s val=%s",
                    CL_ARGS(c), (unsigned)seq, g_req.cmd, ok ? "ok" : "fail", reqElapsedUs(), errTok, vk, val);
        }
    }
#endif
    return sent;
}

static bool sendEvent(ClientSlot& c, uint8_t evType, JsonDocument& doc) {
    return emitJson(c, evType, 0, 0, doc, true);
}

static void sendErrorReply(ClientSlot& c, uint8_t seq, int code, const String& msg, int32_t expectedOffset = -1) {
    StaticJsonDocument<384> d;
    d["ok"] = false;
    d["error"] = msg;
    d["code"] = code;
    if (expectedOffset >= 0)
        d["expectedOffset"] = expectedOffset;
    emitJson(c, msg::ERR, seq, 0, d, false);
#if ENABLE_SERIAL_DIAGNOSTICS
    {
        g_req.errored = true;
        flushSliderResult(true); // a pending slider result must not be overtaken by an error line
        const bool hot = g_req.active && (g_req.type == msg::SET_FRAME || g_req.type == msg::BLOB_CHUNK);
        static uint32_t sErrLast = 0;
        static uint32_t sErrSuppressed = 0;
        if (!hot || rinaLogRateReadyCount(sErrLast, 1000, sErrSuppressed)) {
            char errTok[61];
            rinaLogToken(errTok, sizeof(errTok), msg.c_str());
            const bool isCmd = g_req.active && g_req.type == msg::CMD;
            const char* tn = g_req.active ? msgTypeName(g_req.type) : "-";
            char typeBuf[8];
            if (!tn) {
                snprintf(typeBuf, sizeof(typeBuf), "0x%02x", (unsigned)g_req.type);
                tn = typeBuf;
            }
            RLOG_WARN("PROTO",
                      "event=%s client=%s#%u seq=%u type=%s cmd=%.24s res=err code=%d err=%.60s xoff=%ld suppressed=%lu",
                      isCmd ? "cmd" : "reply", CL_ARGS(c), (unsigned)seq, tn,
                      g_req.active ? g_req.cmd : "-", code, errTok, (long)expectedOffset,
                      (unsigned long)sErrSuppressed);
            sErrSuppressed = 0;
        }
    }
    if (g_req.active) g_req.replied = true;
#endif
}

// --- JSON builders --------------------------------------------------------------------
static void addScroll(JsonObject o) {
    ScrollSessionSnapshot s = scrollSessionSnapshot();
    o["firmwareScrollActive"] = s.firmwareScrollActive;
    o["firmwareScrollPaused"] = s.firmwareScrollPaused;
    o["firmwareScrollUserPaused"] = s.firmwareScrollUserPaused;
    o["firmwareScrollSystemPaused"] = s.firmwareScrollSystemPaused;
    o["restoreAutoAfterScroll"] = s.restoreAutoAfterScroll;
    o["scrollLoop"] = s.scrollLoop;
    o["groupTimed"] = s.groupTimed;
    o["scrollFrameCount"] = s.scrollFrameCount;
    o["scrollFrameIndex"] = s.scrollFrameIndex;
    o["scrollIntervalMs"] = s.scrollIntervalMs;
    o["uiFps"] = s.uiFps;
    o["scrollFps"] = s.uiFps;
    o["scrollTimelineId"] = String(s.scrollTimelineId);
    o["scrollUploadComplete"] = s.scrollUploadComplete;
    o["scrollHasSourceText"] = s.scrollHasSourceText;
}
static void addFace(JsonObject o) {
    if (runtimeAutoFaceCount() == 0 || runtimeState().autoFaceIndex >= runtimeAutoFaceCount())
        return;
    RuntimeFace& f = runtimeAutoFaces()[runtimeState().autoFaceIndex];
    o["autoFaceId"] = f.id;
    o["autoFaceName"] = f.name;
}
static void addPower(JsonObject p) {
    PowerStatus s = readPowerStatusSnapshot();
    p["ok"] = s.batteryValid || s.chargeValid;
    p["charging"] = s.chargeValid ? s.charging : false;
    p["chargeValid"] = s.chargeValid;
    p["batteryValid"] = s.batteryValid;
    p["batteryPercent"] = s.batteryValid ? s.batteryPercent : 0;
    p["vbat"] = s.batteryValid ? s.vbat : 0.0f;
    p["vcharge"] = s.chargeValid ? s.vcharge : 0.0f;
    p["batteryPowered"] = s.batteryValid && !(s.batteryDisconnected || s.batteryLowVoltageUnpowered);
    p["batteryDisconnected"] = s.batteryDisconnected;
    p["batteryLowVoltageUnpowered"] = s.batteryLowVoltageUnpowered;
    p["battCalibMaxV"] = s.batteryCalibMaxV;
    p["battCalibCutoffV"] = s.batteryCalibMinV;
    p["battCalibMaxLearned"] = s.batteryCalibMaxLearned;
    p["battCalibCutoffLearned"] = s.batteryCalibCutoffLearned;
    p["batteryAdcSaturated"] = s.batteryAdcMv >= BATTERY_ADC_CLIP_MV;
}

// Include all nested object slots plus copied runtime strings. Slot size is
// target-dependent (the host regression harness uses wider pointers).
static size_t statusJsonCapacity(bool lite) {
    return JSON_OBJECT_SIZE(lite ? 72 : 104) + 1024;
}

static void buildStatusJson(JsonDocument& d, bool lite) {
    FrameStateSnapshot fs = readFrameStateSnapshot();
    d["ok"] = true;
    d["v"] = runtimeStateVersion();
    d["version"] = runtimeStateVersion();
    d["bootId"] = boardBootId();
    d["facesGeneration"] = savedFacesGeneration();
    if (!lite) {
        d["device"] = "RinaChanBoard";
        d["uuid"] = boardUuid();
        d["uptimeMs"] = millis() - runtimeState().bootMs;
        wifiManagerGetStatusJson(d.createNestedObject("wifi"));
    }
    addPower(d.createNestedObject("power"));
    JsonObject r = d.createNestedObject("renderer");
    r["color"] = fs.colorHex;
    r["brightness"] = fs.brightness;
    r["brightnessMin"] = MIN_BRIGHTNESS;
    r["brightnessMax"] = MAX_BRIGHTNESS;
    r["mode"] = runtimeState().mode;
    r["outputMode"] = runtimeState().outputMode;
    r["outputStreamID"] = runtimeState().outputStreamID;
    r["outputPositionMs"] = runtimeState().outputPositionMs;
    r["playback"] = runtimeState().playback;
    r["paused"] = runtimeState().paused;
    r["autoIntervalMs"] = runtimeState().autoIntervalMs;
    r["autoFaceCount"] = runtimeAutoFaceCount();
    r["autoFaceIndex"] = runtimeState().autoFaceIndex;
    r["frameEncoding"] = "packed-lsb-first";
    r["frameBytes"] = FRAME_BYTES;
    r["frameBits"] = LED_COUNT;
    r["frameQueueDepth"] = PACKED_FRAME_QUEUE_DEPTH;
    r["frameQueueCount"] = queuedPackedFrameCount();
    r["lit"] = fs.litLeds;
    r["lastReason"] = fs.lastReason;
    r["ledBackend"] = leddrv::backendName();
    r["ledDma"] = leddrv::dmaEnabled();
    r["ledRefreshUs"] = leddrv::lastRefreshUs();
    r["ledRefreshMaxUs"] = leddrv::maxRefreshUs();
    r["ledRefreshFail"] = leddrv::refreshFailCount();
    addFace(r);
    addScroll(r);
    if (!lite) {
        JsonObject m = d.createNestedObject("matrix");
        m["leds"] = LED_COUNT;
        m["frameBytes"] = FRAME_BYTES;
        m["frameEncoding"] = "packed-lsb-first";
        JsonObject st = d.createNestedObject("stats");
        st["framesAccepted"] = fs.framesAccepted;
        st["framesRejected"] = runtimeState().framesRejected;
        st["framesQueued"] = runtimeState().framesQueued;
        st["framesDequeued"] = runtimeState().framesDequeued;
        st["framesDropped"] = runtimeState().framesDropped;
        st["commandsAccepted"] = runtimeState().commandsAccepted;
        st["commandsRejected"] = runtimeState().commandsRejected;
    }
}

static const char* cstr(JsonDocument& d, JsonVariant p, const char* k, const char* fb = "") {
    if (!p.isNull() && p[k].is<const char*>())
        return p[k].as<const char*>();
    if (d[k].is<const char*>())
        return d[k].as<const char*>();
    return fb;
}
static int cint(JsonDocument& d, JsonVariant p, const char* k, int fb) {
    if (!p.isNull() && p[k].is<int>())
        return p[k].as<int>();
    if (d[k].is<int>())
        return d[k].as<int>();
    return fb;
}
static bool cbool(JsonDocument& d, JsonVariant p, const char* k, bool fb) {
    if (!p.isNull() && p[k].is<bool>())
        return p[k].as<bool>();
    if (d[k].is<bool>())
        return d[k].as<bool>();
    return fb;
}
// u64 fields (group_start's atUs) can exceed the int32 range cint() handles, so
// presence is checked by null-ness (like cstr()) rather than is<int>().
static uint64_t cu64(JsonDocument& d, JsonVariant p, const char* k, uint64_t fb) {
    if (!p.isNull() && !p[k].isNull())
        return p[k].as<uint64_t>();
    if (!d[k].isNull())
        return d[k].as<uint64_t>();
    return fb;
}
static uint8_t cUiFps(JsonDocument& d, JsonVariant p, uint16_t intervalMs) {
    int f = cint(d, p, "fps", 0);
    if (f <= 0)
        f = cint(d, p, "uiFps", 0);
    if (f > 0)
        return (uint8_t)constrain(f, 1, 60);
    if (intervalMs > 0)
        return (uint8_t)constrain((int)lroundf(1000.0f / (float)intervalMs), 1, 60);
    return 0;
}
// Explicit intervalMs wins; an fps-only request derives the interval from it. Falling back to
// the current interval there left the board ticking at the old speed while reporting the new fps.
static uint16_t cScrollInterval(JsonDocument& d, JsonVariant p) {
    const int interval = cint(d, p, "intervalMs", 0);
    if (interval > 0)
        return (uint16_t)constrain(interval, (int)MIN_SCROLL_INTERVAL_MS, (int)MAX_SCROLL_INTERVAL_MS);
    int f = cint(d, p, "fps", 0);
    if (f <= 0)
        f = cint(d, p, "uiFps", 0);
    if (f > 0)
        return (uint16_t)constrain((int)lroundf(1000.0f / (float)f), (int)MIN_SCROLL_INTERVAL_MS,
                                   (int)MAX_SCROLL_INTERVAL_MS);
    return runtimeState().scrollIntervalMs;
}
static void reply(JsonDocument& d) {
    d["ok"] = true;
    // Always present so B1/B2 can resolve the slot. autoFaceId matches addFace:
    // omitted when no saved face is in range. autoFaceName stays on GET_STATUS.
    d["autoFaceIndex"] = runtimeState().autoFaceIndex;
    if (runtimeAutoFaceCount() != 0 && runtimeState().autoFaceIndex < runtimeAutoFaceCount())
        d["autoFaceId"] = runtimeAutoFaces()[runtimeState().autoFaceIndex].id;
}

// --- CMD dispatcher (docs/RINALINK_PROTOCOL_V1.md §3.4) ---------------------------------
static void handleWifiCmd(ClientSlot& c, uint8_t seq, const char* cmd, JsonDocument& d, JsonVariant p) {
    if (strcmp(cmd, "wifi_status") == 0) {
        DynamicJsonDocument out(768);
        wifiManagerGetStatusJson(out.to<JsonObject>());
        sendJsonReply(c, msg::CMD, seq, out);
    } else if (strcmp(cmd, "wifi_scan") == 0) {
        // Joining a running scan adds this client to its requesters; it must
        // not displace the client that started it.
        if (wifiManagerScanInProgress() || wifiManagerStartScan()) {
            g_wifiScanRequester[&c - g_clients] = true;
            DynamicJsonDocument out(64);
            out["ok"] = true;
            out["scanning"] = true;
            sendJsonReply(c, msg::CMD, seq, out);
        } else {
            sendErrorReply(c, seq, 500, "failed to start wifi scan");
        }
    } else if (strcmp(cmd, "wifi_scan_result") == 0) {
        DynamicJsonDocument out(2560);
        out["ok"] = true;
        out["scanning"] = wifiManagerScanInProgress();
        JsonArray arr = out.createNestedArray("networks");
        wifiManagerGetScanJson(arr);
        sendJsonReply(c, msg::CMD, seq, out);
    } else if (strcmp(cmd, "wifi_set_credentials") == 0) {
        bool ok = wifiManagerSetCredentials(cstr(d, p, "ssid", ""), cstr(d, p, "password", ""));
        DynamicJsonDocument out(128);
        out["ok"] = ok;
        if (!ok)
            out["error"] = "invalid ssid or password";
        sendJsonReply(c, msg::CMD, seq, out);
    } else if (strcmp(cmd, "wifi_clear_credentials") == 0) {
        wifiManagerClearCredentials(c.carrier == Carrier::Tcp);
        DynamicJsonDocument out(64);
        out["ok"] = true;
        sendJsonReply(c, msg::CMD, seq, out);
    } else if (strcmp(cmd, "wifi_set_hotspot_credentials") == 0) {
        bool ok = wifiManagerSetHotspotCredentials(cstr(d, p, "ssid", ""), cstr(d, p, "password", ""));
        DynamicJsonDocument out(128);
        out["ok"] = ok;
        if (!ok)
            out["error"] = "invalid ssid or password";
        sendJsonReply(c, msg::CMD, seq, out);
    } else if (strcmp(cmd, "wifi_clear_hotspot_credentials") == 0) {
        wifiManagerClearHotspotCredentials(c.carrier == Carrier::Tcp);
        DynamicJsonDocument out(64);
        out["ok"] = true;
        sendJsonReply(c, msg::CMD, seq, out);
    } else if (strcmp(cmd, "wifi_set_mode") == 0) {
        bool ok = wifiManagerSetMode(cstr(d, p, "mode", ""), c.carrier == Carrier::Tcp);
        DynamicJsonDocument out(128);
        out["ok"] = ok;
        if (!ok)
            out["error"] = "invalid mode";
        sendJsonReply(c, msg::CMD, seq, out);
    } else if (strcmp(cmd, "wifi_connect") == 0) {
        wifiManagerConnect();
        DynamicJsonDocument out(64);
        out["ok"] = true;
        sendJsonReply(c, msg::CMD, seq, out);
    } else if (strcmp(cmd, "wifi_set_ap") == 0) {
        const bool hasIp = (!p.isNull() && p.containsKey("ip")) || d.containsKey("ip");
        const char* ip = cstr(d, p, "ip", nullptr);
        DynamicJsonDocument out(256);
        // The shared settings UI uses BLE for an IP edit. A TCP reply cannot
        // survive changing its own AP interface, so reject before any mutation.
        if (hasIp && ip && String(ip) != apIP().toString() && c.carrier == Carrier::Tcp) {
            out["ok"] = false;
            out["error"] = "AP IP changes require Bluetooth";
            out["apIp"] = apIP().toString();
            sendJsonReply(c, msg::CMD, seq, out);
            return;
        }
        const bool ok = !(hasIp && !ip) &&
            wifiManagerSetAp(cstr(d, p, "ssid", ""), cstr(d, p, "password", ""), ip);
        out["ok"] = ok;
        out["apIp"] = apIP().toString();
        if (!ok)
            out["error"] = "invalid AP settings (private canonical IPv4 host 1-254 required) or AP start failed";
        sendJsonReply(c, msg::CMD, seq, out);
    } else {
        sendErrorReply(c, seq, 400, String("unknown command: ") + cmd);
    }
}

static void handleGetInfo(ClientSlot& c, uint8_t seq) {
    DynamicJsonDocument out(1024);
    out["ok"] = true;
    out["device"] = "RinaChanBoard";
    // `uuid` is the board's only identity. `name` is display only (what the
    // board advertises and the app lists it under); `defaultName`
    // ("Rina-XXXX") is what clearing the custom name would restore.
    char nameBuf[MAX_DEVICE_NAME_BYTES + 1];
    char defaultNameBuf[MAX_DEVICE_NAME_BYTES + 1];
    bleTransportDeviceName(nameBuf, sizeof(nameBuf));
    bleTransportDefaultDeviceName(defaultNameBuf, sizeof(defaultNameBuf));
    out["name"] = nameBuf;
    out["defaultName"] = defaultNameBuf;
    out["customName"] = runtimeState().deviceName.length() > 0;
    out["uuid"] = boardUuid();
    out["fw"] = FIRMWARE_VERSION;
    out["build"] = String(__DATE__) + " " + String(__TIME__);
    out["ledBackend"] = leddrv::backendName();
    out["ledDma"] = leddrv::dmaEnabled();
    out["heapFree"] = ESP.getFreeHeap();
    out["psramFree"] = ESP.getFreePsram();
    out["psramSize"] = ESP.getPsramSize();
    out["uptimeMs"] = millis() - runtimeState().bootMs;
    out["proto"] = 1;
    // Board group v1 (docs/BOARD_GROUP_SPEC.md §1.1).
    out["bootId"] = boardBootId();
    JsonArray caps = out.createNestedArray("caps");
    caps.add("identify");
    caps.add("clock_sample");
    caps.add("scroll_viewport");
    caps.add("group_start");
    // group_start accepts intervalMs down to MIN_SCROLL_INTERVAL_MS (17 ms,
    // 60 fps); firmware without this cap rejects anything below 20 ms.
    caps.add("group_60fps");
    // Optional. Tells a later client that apply_saved_face success carries
    // frameHex. Unknown tokens stay in the app's [String] caps list.
    caps.add("apply_face_frame");
    caps.add("faces_parts_v4");
    caps.add("faces_conditional_v1");
    caps.add("faces_snapshot_v1");
    caps.add("faces_conditional_read_v1");
    sendJsonReply(c, msg::CMD, seq, out);
}

static bool checkFacesWriteVersion(ClientSlot& c, uint8_t seq, JsonDocument& d, JsonVariant p) {
    JsonVariant boot = !p.isNull() && p.containsKey("expectedBootId") ? p["expectedBootId"].as<JsonVariant>() : d["expectedBootId"].as<JsonVariant>();
    JsonVariant gen = !p.isNull() && p.containsKey("expectedGen") ? p["expectedGen"].as<JsonVariant>() : d["expectedGen"].as<JsonVariant>();
    if (boot.isNull() && gen.isNull())
        return true; // legacy clients retain their existing unconditional behavior
    if (!boot.is<const char*>() || !gen.is<uint32_t>()) {
        sendErrorReply(c, seq, 400, "expectedBootId and expectedGen must be supplied together");
        return false;
    }
    if (strcmp(boot.as<const char*>(), boardBootId()) != 0 || gen.as<uint32_t>() != savedFacesGeneration()) {
        sendErrorReply(c, seq, 409, "saved faces changed; reload before writing");
        return false;
    }
    return true;
}

// --- Incremental saved-face commands (docs/RINALINK_PROTOCOL_V1.md §7.2) ---------------
// Copies the record `id` as stored (after canonicalization) into `dst`, in the
// expanded GET_FACES form: an ID-only parts record gets its composed frameBytes.
static void addStoredFace(JsonObject dst, JsonVariant document, const String& id) {
    for (JsonObject face : document["faces"].as<JsonArray>()) {
        if (id != (const char*)(face["id"] | "")) continue;
        dst.set(face);
        if (dst["frameBytes"].isNull()) {
            uint8_t frame[FRAME_BYTES];
            String error;
            if (!materializeSavedFace(face, frame, error)) return; // validated by writeSavedFaces
            JsonArray bytes = dst.createNestedArray("frameBytes");
            for (uint8_t byte : frame) bytes.add(byte);
        }
        return;
    }
}

// Read saved_faces.json -> mutate in place -> validate -> atomic write -> install the
// in-memory document -> gen++ -> reply {ok,v,gen,count[,face]}. `mutate` returns false with (errCode,errMsg) set to
// abort before any write; a false result with errCode==0 is treated as 400. When `replyFaceId`
// names the written record, the reply carries it as stored (`face`).
#if ENABLE_SERIAL_DIAGNOSTICS
// Logging only: face id of the pending face_rename / face_delete (set by the handler before
// mutateFacesDocument, consumed by its success log line).
static char g_faceOpId[25] = "-";
#endif

template <typename Fn>
static void mutateFacesDocument(ClientSlot& c, uint8_t seq, const char* cmdName, Fn mutate,
                                const String* replyFaceId = nullptr) {
    if (!runtimeFsMounted()) {
        sendErrorReply(c, seq, 503, "LittleFS is not mounted");
        return;
    }
    size_t fileSize = 0;
    char* contentBuf = nullptr;
    if (!readBufferFromFileLocked(SAVED_FACES_PATH, contentBuf, fileSize)) {
        sendErrorReply(c, seq, 500, String(cmdName) + ": saved_faces.json not found or unreadable");
        return;
    }
    PsramJsonDocument doc(savedFacesJsonCapacityFor(fileSize) + 8192);
    // Deserialize in copy mode (const char*) so doc's string storage is independent
    // of contentBuf: zero-copy mode (non-const char*) would leave doc's strings
    // pointing into contentBuf, which is freed below (item A2: use-after-free).
    DeserializationError de = deserializeJson(doc, (const char*)contentBuf, fileSize, DeserializationOption::NestingLimit(32));
    free(contentBuf);
    if (de) {
        sendErrorReply(c, seq, 500, String(cmdName) + ": saved_faces.json parse failed: " + de.c_str());
        return;
    }

    int errCode = 400;
    String errMsg;
    if (!mutate(doc, errCode, errMsg)) {
        sendErrorReply(c, seq, errCode ? errCode : 400, errMsg);
        return;
    }

    String err;
    if (!validateSavedFaces(doc.as<JsonVariant>(), err)) {
        sendErrorReply(c, seq, 400, err);
        return;
    }
    if (measureJson(doc) > MAX_FACES_DOCUMENT_BYTES) {
        sendErrorReply(c, seq, 413, "saved_faces.json exceeds firmware size limit");
        return;
    }
    size_t written = writeSavedFaces(doc.as<JsonVariant>(), err);
    if (written == 0) {
        sendErrorReply(c, seq, 500, err);
        return;
    }
    touchRuntimeState();

    const size_t count = doc["faces"].as<JsonArray>().size();
#if ENABLE_SERIAL_DIAGNOSTICS
    {
        char idTok[25];
        RLOG_INFO("FACE", "event=%s client=%s#%u id=%.24s faces=%u gen=%lu ok=1", cmdName, CL_ARGS(c),
                  replyFaceId ? rinaLogToken(idTok, sizeof(idTok), replyFaceId->c_str()) : g_faceOpId,
                  static_cast<unsigned>(count), static_cast<unsigned long>(savedFacesGeneration()));
        strlcpy(g_faceOpId, "-", sizeof(g_faceOpId));
    }
#endif
    DynamicJsonDocument out(replyFaceId ? 3072 : 160);
    auto fillSummary = [&]() {
        out["ok"] = true;
        out["v"] = runtimeStateVersion();
        out["gen"] = savedFacesGeneration();
        out["count"] = count;
    };
    fillSummary();
    if (replyFaceId) {
        addStoredFace(out.createNestedObject("face"), doc.as<JsonVariant>(), *replyFaceId);
        // A record padded with unknown fields can outgrow the reply; a partial
        // copy must not be mistaken for the stored face (clients read back).
        // remove() would leave the overflow flag set and turn this committed
        // write into ERR 507, so start the reply over without `face`.
        if (out.overflowed()) {
            out.clear();
            fillSummary();
        }
    }
    sendJsonReply(c, msg::CMD, seq, out);
}

// Inverse of the frameHex decode in parseFaceFrameInput: 47 bytes -> 94 lowercase hex chars.
static void writePackedFrameHex(const uint8_t* bits, char* out) {
    static const char kHex[] = "0123456789abcdef";
    for (size_t i = 0; i < FRAME_BYTES; ++i) {
        out[i * 2] = kHex[bits[i] >> 4];
        out[i * 2 + 1] = kHex[bits[i] & 0x0F];
    }
    out[FRAME_BYTES * 2] = '\0';
}

static void sendApplySavedFaceReply(ClientSlot& c, uint8_t seq) {
    const uint16_t index = runtimeState().autoFaceIndex;
    const uint16_t count = runtimeAutoFaceCount();
    DynamicJsonDocument out(1024);
    out["ok"] = true;
    if (count > 0 && index < count) {
        const RuntimeFace& face = runtimeAutoFaces()[index];
        out["autoFaceId"] = face.id;
        out["autoFaceIndex"] = index;
        out["frameEncoding"] = "packed-lsb-first";
        char hex[FRAME_BYTES * 2 + 1];
        writePackedFrameHex(face.frameBits, hex);
        out["frameHex"] = hex;
    }
    sendJsonReply(c, msg::CMD, seq, out);
}

static bool parseFaceFrameInput(JsonVariant faceIn, uint8_t* out, String& error) {
    if (faceIn["frameHex"].is<const char*>()) {
        const char* hex = faceIn["frameHex"].as<const char*>();
        const size_t hexLen = hex ? strlen(hex) : 0;
        if (hexLen != (size_t)FRAME_BYTES * 2) {
            error = "face.frameHex must be 94 hex chars";
            return false;
        }
        for (size_t i = 0; i < FRAME_BYTES; ++i) {
            const int hi = hexNibble(hex[i * 2]);
            const int lo = hexNibble(hex[i * 2 + 1]);
            if (hi < 0 || lo < 0) {
                error = "face.frameHex contains invalid hex digit";
                return false;
            }
            out[i] = static_cast<uint8_t>((hi << 4) | lo);
        }
    } else if (faceIn["frameBytes"].is<JsonArray>()) {
        JsonArray bytes = faceIn["frameBytes"].as<JsonArray>();
        if (bytes.size() != FRAME_BYTES) {
            error = String("face.frameBytes must contain ") + FRAME_BYTES + " bytes";
            return false;
        }
        size_t i = 0;
        for (JsonVariant v : bytes) {
            if (!v.is<int>()) {
                error = "face.frameBytes entries must be 0..255";
                return false;
            }
            const int iv = v.as<int>();
            if (iv < 0 || iv > 255) {
                error = "face.frameBytes entries must be 0..255";
                return false;
            }
            out[i++] = static_cast<uint8_t>(iv);
        }
    } else {
        return materializeSavedFace(faceIn.as<JsonObject>(), out, error);
    }
    return validatePackedFrame(out, error);
}

static String millisBase36() {
    uint32_t v = millis();
    char buf[14];
    int i = static_cast<int>(sizeof(buf)) - 1;
    buf[i--] = '\0';
    static const char kDigits[] = "0123456789abcdefghijklmnopqrstuvwxyz";
    if (v == 0) {
        buf[i--] = '0';
    } else {
        while (v > 0 && i >= 0) {
            buf[i--] = kDigits[v % 36];
            v /= 36;
        }
    }
    return String(&buf[i + 1]);
}

static void handleFaceRename(ClientSlot& c, uint8_t seq, JsonDocument& d, JsonVariant p) {
    const String id = cstr(d, p, "id", "");
    const String name = cstr(d, p, "name", "");
    if (id.isEmpty()) {
        sendErrorReply(c, seq, 400, "id is required");
        return;
    }
    if (name.length() < 1 || name.length() > MAX_FACE_NAME_BYTES) {
        sendErrorReply(c, seq, 400, "name must be 1..64 chars");
        return;
    }
    LOG_ONLY(rinaLogToken(g_faceOpId, sizeof(g_faceOpId), id.c_str()));
    mutateFacesDocument(c, seq, "face_rename", [&](PsramJsonDocument& doc, int& errCode, String& errMsg) -> bool {
        JsonArray faces = doc["faces"].as<JsonArray>();
        for (JsonObject face : faces) {
            if (id == (const char*)(face["id"] | "")) {
                // Same protection as face_delete / face_upsert overwrite.
                if (strcmp(face["type"] | "", "default") == 0) {
                    errCode = 400;
                    errMsg = "cannot rename a default face";
                    return false;
                }
                face["name"] = name;
                face["updatedAtMs"] = millis();
                return true;
            }
        }
        errCode = 404;
        errMsg = "unknown face id";
        return false;
    });
}

static void handleFaceReorder(ClientSlot& c, uint8_t seq, JsonDocument& d, JsonVariant p) {
    JsonVariant idsVar = (!p.isNull() && !p["ids"].isNull()) ? p["ids"].as<JsonVariant>() : d["ids"].as<JsonVariant>();
    JsonArray ids = idsVar.as<JsonArray>();
    if (ids.isNull()) {
        sendErrorReply(c, seq, 400, "ids array is required");
        return;
    }
    mutateFacesDocument(c, seq, "face_reorder", [&](PsramJsonDocument& doc, int& errCode, String& errMsg) -> bool {
        JsonArray faces = doc["faces"].as<JsonArray>();
        const size_t faceCount = faces.size();
        if (faceCount > MAX_AUTO_FACES) {
            errCode = 413;
            errMsg = "too many faces on disk for reorder";
            return false;
        }
        if (ids.size() != faceCount) {
            errCode = 400;
            errMsg = "ids must list every face exactly once";
            return false;
        }
        bool used[MAX_AUTO_FACES] = {false};
        int32_t order = 1;
        for (JsonVariant idVar : ids) {
            if (!idVar.is<const char*>()) {
                errCode = 400;
                errMsg = "ids must be strings";
                return false;
            }
            const char* wantId = idVar.as<const char*>();
            bool found = false;
            size_t idx = 0;
            for (JsonObject face : faces) {
                if (!used[idx] && strcmp(face["id"] | "", wantId) == 0) {
                    face["order"] = order;
                    used[idx] = true;
                    found = true;
                    break;
                }
                ++idx;
            }
            if (!found) {
                errCode = 400;
                errMsg = String("ids must list every face exactly once (bad id: ") + wantId + ")";
                return false;
            }
            ++order;
        }
        if (doc.containsKey("updatedAt"))
            doc["updatedAt"] = (uint32_t)millis();
        return true;
    });
}

static void handleFaceDelete(ClientSlot& c, uint8_t seq, JsonDocument& d, JsonVariant p) {
    const String id = cstr(d, p, "id", "");
    if (id.isEmpty()) {
        sendErrorReply(c, seq, 400, "id is required");
        return;
    }
    LOG_ONLY(rinaLogToken(g_faceOpId, sizeof(g_faceOpId), id.c_str()));
    mutateFacesDocument(c, seq, "face_delete", [&](PsramJsonDocument& doc, int& errCode, String& errMsg) -> bool {
        JsonArray faces = doc["faces"].as<JsonArray>();
        int foundIdx = -1;
        int defaultCount = 0;
        size_t idx = 0;
        for (JsonObject face : faces) {
            if (strcmp(face["type"] | "", "default") == 0)
                ++defaultCount;
            if (foundIdx < 0 && id == (const char*)(face["id"] | ""))
                foundIdx = (int)idx;
            ++idx;
        }
        if (foundIdx < 0) {
            errCode = 404;
            errMsg = "unknown face id";
            return false;
        }
        JsonObject target = faces[foundIdx];
        const bool targetIsDefault = strcmp(target["type"] | "", "default") == 0;
        if (targetIsDefault) {
            errCode = 400;
            errMsg = "cannot delete a default face";
            return false;
        }
        const int remainingDefaults = defaultCount - (targetIsDefault ? 1 : 0);
        if (remainingDefaults <= 0) {
            errCode = 400;
            errMsg = "cannot remove the last default face";
            return false;
        }
        faces.remove(foundIdx);
        return true;
    });
}

static void handleFaceUpsert(ClientSlot& c, uint8_t seq, JsonDocument& d, JsonVariant p) {
    JsonVariant faceIn = (!p.isNull() && !p["face"].isNull()) ? p["face"].as<JsonVariant>() : d["face"].as<JsonVariant>();
    if (faceIn.isNull()) {
        sendErrorReply(c, seq, 400, "face object is required");
        return;
    }
    const char* type = faceIn["type"] | "";
    if (strcmp(type, "custom") != 0 && strcmp(type, "parts") != 0) {
        sendErrorReply(c, seq, 400, "face.type must be custom or parts");
        return;
    }
    const char* name = faceIn["name"] | "";
    const size_t nameBytes = strlen(name);
    if (nameBytes < 1 || nameBytes > MAX_FACE_NAME_BYTES) {
        sendErrorReply(c, seq, 400, "face.name must be 1..64 bytes");
        return;
    }
    uint8_t frame[FRAME_BYTES];
    String ferr;
    if (!parseFaceFrameInput(faceIn, frame, ferr)) {
        sendErrorReply(c, seq, 400, ferr);
        return;
    }
    const char* idIn = faceIn["id"] | "";
    const String nameStr(name);
    const String typeStr(type);
    const String idInStr(idIn);
    JsonVariant callIn = faceIn["call"];
    const bool createOnly = cbool(d, p, "createOnly", false);
    if (createOnly && idInStr.isEmpty()) {
        sendErrorReply(c, seq, 400, "createOnly requires a stable face id");
        return;
    }
    const char* savedAt = faceIn["savedAt"] | "";
    const String savedAtStr(savedAt);

    // Optional optimistic-concurrency guard (face.expect = {name, frameHex}):
    // an editor that loaded face X can assert what it expects to still be
    // stored so a second client's save in between is not silently clobbered.
    JsonVariant expectIn = faceIn["expect"];
    const bool hasExpect = !expectIn.isNull();
    String expectNameStr;
    uint8_t expectFrame[FRAME_BYTES] = {};
    if (hasExpect) {
        const char* expectName = expectIn["name"] | "";
        if (strlen(expectName) < 1) {
            sendErrorReply(c, seq, 400, "face.expect.name is required");
            return;
        }
        expectNameStr = String(expectName);
        String eerr;
        if (!parseFaceFrameInput(expectIn, expectFrame, eerr)) {
            sendErrorReply(c, seq, 400, String("face.expect: ") + eerr);
            return;
        }
    }

    String writtenId;
    mutateFacesDocument(c, seq, "face_upsert", [&](PsramJsonDocument& doc, int& errCode, String& errMsg) -> bool {
        JsonArray faces = doc["faces"].as<JsonArray>();
        JsonObject existing;
        int32_t maxOrder = 0;
        for (JsonObject face : faces) {
            const int32_t ord = face["order"].is<int32_t>() ? face["order"].as<int32_t>() : 0;
            if (ord > maxOrder)
                maxOrder = ord;
            if (!idInStr.isEmpty() && idInStr == (const char*)(face["id"] | ""))
                existing = face;
        }
        if (!idInStr.isEmpty() && !existing.isNull()) {
            if (createOnly) {
                errCode = 409; errMsg = "face id already exists"; return false;
            }
            if (strcmp(existing["type"] | "", "default") == 0) {
                errCode = 400;
                errMsg = "cannot overwrite a default face";
                return false;
            }
            if (hasExpect) {
                const String curName = String((const char*)(existing["name"] | ""));
                uint8_t curFrame[FRAME_BYTES] = {};
                String cerr;
                const bool frameMatches = parseFaceFrameInput(JsonVariant(existing), curFrame, cerr) &&
                                           memcmp(curFrame, expectFrame, FRAME_BYTES) == 0;
                if (curName != expectNameStr || !frameMatches) {
                    errCode = 409;
                    errMsg = "face changed since it was loaded; reload before overwriting";
                    return false;
                }
            }
            existing["name"] = nameStr;
            existing["type"] = typeStr;
            existing.remove("frameHex");
            JsonArray fb = existing.createNestedArray("frameBytes");
            fb.clear();
            for (size_t i = 0; i < FRAME_BYTES; ++i)
                fb.add(frame[i]);
            existing.remove("partsCatalog");
            existing.remove("partsVersion");
            if (!faceIn["partsCatalog"].isNull()) existing["partsCatalog"] = faceIn["partsCatalog"];
            if (!faceIn["partsVersion"].isNull()) existing["partsVersion"] = faceIn["partsVersion"];
            existing.remove("call");
            if (!callIn.isNull())
                existing["call"] = callIn;
            existing["updatedAtMs"] = (uint32_t)millis();
            writtenId = idInStr;
            return true;
        }
        if (faces.size() >= MAX_AUTO_FACES) {
            errCode = 413;
            errMsg = String("too many faces; firmware max is ") + MAX_AUTO_FACES;
            return false;
        }
        JsonObject nf = faces.createNestedObject();
        const String newId = !idInStr.isEmpty() ? idInStr : (String("custom_") + millisBase36());
        nf["id"] = newId;
        nf["name"] = nameStr;
        nf["type"] = typeStr;
        if (!faceIn["partsCatalog"].isNull()) nf["partsCatalog"] = faceIn["partsCatalog"];
        if (!faceIn["partsVersion"].isNull()) nf["partsVersion"] = faceIn["partsVersion"];
        JsonArray fb = nf.createNestedArray("frameBytes");
        for (size_t i = 0; i < FRAME_BYTES; ++i)
            fb.add(frame[i]);
        if (!callIn.isNull())
            nf["call"] = callIn;
        nf["order"] = maxOrder + 1;
        nf["editable"] = true;
        nf["deletable"] = true;
        nf["locked"] = false;
        nf["is_startup_default"] = false;
        nf["sourceFile"] = "saved_faces.json";
        nf["savedAtMs"] = (uint32_t)millis();
        if (!savedAtStr.isEmpty())
            nf["savedAt"] = savedAtStr;
        writtenId = newId;
        return true;
    }, &writtenId);
}

static void handleFacesClearUser(ClientSlot& c, uint8_t seq) {
    mutateFacesDocument(c, seq, "faces_clear_user", [](PsramJsonDocument& doc, int& errCode, String& errMsg) -> bool {
        (void)errCode;
        (void)errMsg;
        JsonArray faces = doc["faces"].as<JsonArray>();
        for (int i = (int)faces.size() - 1; i >= 0; --i) {
            JsonObject face = faces[i];
            if (strcmp(face["type"] | "", "default") != 0)
                faces.remove(i);
        }
        return true;
    });
}

static void handleCmd(ClientSlot& c, uint8_t seq, const uint8_t* payload, uint16_t len) {
    // clock_sample (§1.3) wants rxUs "as early as possible when the command is
    // dispatched"; sampling here (before JSON parsing) is the earliest point at
    // which handleCmd is entered for every command, not just clock_sample.
    const uint64_t cmdRxUs = static_cast<uint64_t>(esp_timer_get_time());
    if (len == 0) {
        sendErrorReply(c, seq, 400, "empty CMD payload");
        return;
    }
    constexpr size_t kCmdDocCeiling = (size_t)MAX_SCROLL_TEXT_BYTES + 4096;
    const size_t cmdDocCap = (size_t)len * 3U + 512U;
    PsramJsonDocument d(cmdDocCap < kCmdDocCeiling ? cmdDocCap : kCmdDocCeiling);
    DeserializationError e = deserializeJson(d, payload, len);
    if (e) {
        sendErrorReply(c, seq, 400, String("invalid JSON: ") + e.c_str());
        return;
    }
    const char* cmd = d["cmd"] | "";
    JsonVariant p = d["payload"];
#if ENABLE_SERIAL_DIAGNOSTICS
    strlcpy(g_req.cmd, cmd[0] ? cmd : "-", sizeof(g_req.cmd));
    char cmdTok[25];
    rinaLogToken(cmdTok, sizeof(cmdTok), g_req.cmd);
    strlcpy(g_req.cmd, cmdTok, sizeof(g_req.cmd));
    flushSliderResultBefore(c, g_req.cmd);
#endif
    RinaLogOriginScope cmdOrigin("%s#%u:%.24s", CL_ARGS(c), g_req.cmd);
    RLOG_DEBUG("PROTO", "event=cmd_rx client=%s#%u seq=%u cmd=%.24s bytes=%u",
            CL_ARGS(c), static_cast<unsigned>(seq), g_req.cmd, static_cast<unsigned>(len));

    if (strncmp(cmd, "wifi_", 5) == 0) {
        handleWifiCmd(c, seq, cmd, d, p);
        return;
    }
    if (strcmp(cmd, "get_info") == 0) {
        handleGetInfo(c, seq);
        return;
    }
    // Board group v1 (docs/BOARD_GROUP_SPEC.md §1.3): cheap, never rate-limited
    // or coalesced -- answered directly here, not through the ok/err chain below.
    if (strcmp(cmd, "clock_sample") == 0) {
        DynamicJsonDocument out(160);
        out["ok"] = true;
        out["rxUs"] = cmdRxUs;
        out["txUs"] = static_cast<uint64_t>(esp_timer_get_time());
        out["bootId"] = boardBootId();
        RLOG_DEBUG("GROUP", "event=clock_sample client=%s#%u seq=%u rx_us=%llu tx_us=%llu", CL_ARGS(c),
                   static_cast<unsigned>(seq), static_cast<unsigned long long>(cmdRxUs),
                   static_cast<unsigned long long>(out["txUs"].as<uint64_t>()));
        sendJsonReply(c, msg::CMD, seq, out);
        return;
    }
    // §1.2: a render overlay, not board state -- no touchRuntimeState() call,
    // matching set_hint_led's style below.
    if (strcmp(cmd, "identify") == 0) {
        const int number = cint(d, p, "number", -1);
        const int ttlMs = cint(d, p, "ttlMs", 5000);
        if (number < 1 || number > 9 || ttlMs < 0 || ttlMs > 30000) {
            ++runtimeState().commandsRejected;
            sendErrorReply(c, seq, 400, "identify requires number 1..9 and ttlMs 0..30000");
            return;
        }
        setIdentifyOverlay(number, ttlMs);
        RLOG_INFO("GROUP", "event=identify client=%s#%u number=%d ttl_ms=%d", CL_ARGS(c), number, ttlMs);
        ++runtimeState().commandsAccepted;
        StaticJsonDocument<96> out;
        out["ok"] = true;
        out["shown"] = ttlMs > 0;
        out["number"] = number;
        out["ttlMs"] = ttlMs;
        sendJsonReply(c, msg::CMD, seq, out);
        return;
    }
    // §1.5: enter/re-anchor group-timed playback.
    if (strcmp(cmd, "group_start") == 0) {
        const char* bootId = cstr(d, p, "bootId", "");
        if (strcmp(bootId, boardBootId()) != 0) {
            char gb[13];
            RLOG_WARN("GROUP", "event=start_rejected client=%s#%u reason=boot_mismatch got_boot=%.12s ivl=%d start=%d frames=%u",
                      CL_ARGS(c), rinaLogToken(gb, sizeof(gb), bootId), cint(d, p, "intervalMs", -1),
                      cint(d, p, "startFrame", 0), static_cast<unsigned>(runtimeState().scrollFrameCount));
            ++runtimeState().commandsRejected;
            sendErrorReply(c, seq, 409, "boot_mismatch");
            return;
        }
        // F4: atUs must be an explicit unsigned integer -- a missing or
        // wrong-typed atUs silently defaulting to 0 (via cu64()) would anchor
        // the schedule at time zero instead of being rejected. Check it on
        // whichever object (payload or top-level) the other fields are read
        // from, same selection cu64()/cint() use.
        JsonVariant atUsSrc = (!p.isNull() && !p["atUs"].isNull())
            ? static_cast<JsonVariant>(p["atUs"])
            : static_cast<JsonVariant>(d["atUs"]);
        const int intervalMs = cint(d, p, "intervalMs", -1);
        const int startFrame = cint(d, p, "startFrame", 0);
        const bool loop = cbool(d, p, "loop", true);
        if (!atUsSrc.is<uint64_t>() || intervalMs < static_cast<int>(MIN_SCROLL_INTERVAL_MS) || intervalMs > 2000 ||
            startFrame < 0 || startFrame > 65535) {
            RLOG_WARN("GROUP", "event=start_rejected client=%s#%u reason=bad_args got_boot=- ivl=%d start=%d frames=%u",
                      CL_ARGS(c), intervalMs, startFrame, static_cast<unsigned>(runtimeState().scrollFrameCount));
            ++runtimeState().commandsRejected;
            sendErrorReply(c, seq, 400,
                           "group_start requires atUs (u64), intervalMs 17..2000, startFrame 0..65535");
            return;
        }
        const uint64_t atUs = cu64(d, p, "atUs", 0);
        const uint16_t frameCount = runtimeState().scrollFrameCount;
        if (frameCount > 0 && static_cast<uint32_t>(startFrame) > static_cast<uint32_t>(frameCount - 1)) {
            RLOG_WARN("GROUP", "event=start_rejected client=%s#%u reason=start_frame got_boot=- ivl=%d start=%d frames=%u",
                      CL_ARGS(c), intervalMs, startFrame, static_cast<unsigned>(frameCount));
            ++runtimeState().commandsRejected;
            sendErrorReply(c, seq, 400, "startFrame exceeds frameCount-1");
            return;
        }
        if (!scrollSessionGroupStart(atUs, static_cast<uint16_t>(startFrame),
                                     static_cast<uint16_t>(intervalMs), loop)) {
            RLOG_WARN("GROUP", "event=start_rejected client=%s#%u reason=no_timeline got_boot=- ivl=%d start=%d frames=%u",
                      CL_ARGS(c), intervalMs, startFrame, static_cast<unsigned>(frameCount));
            ++runtimeState().commandsRejected;
            sendErrorReply(c, seq, 409, "no_timeline");
            return;
        }
#if ENABLE_SERIAL_DIAGNOSTICS
        {
            char tag[12];
            snprintf(tag, sizeof(tag), "%s#%u", CL_ARGS(c));
            rinaLogNoteOwner(tag);
        }
#endif
        ++runtimeState().commandsAccepted;
        DynamicJsonDocument out(128);
        out["ok"] = true;
        out["nowUs"] = static_cast<uint64_t>(esp_timer_get_time());
        out["frameCount"] = runtimeState().scrollFrameCount;
        sendJsonReply(c, msg::CMD, seq, out);
        return;
    }
    if (strcmp(cmd, "reboot") == 0) {
        RLOG_WARN("PROTO", "event=reboot_scheduled client=%s#%u in_ms=200", CL_ARGS(c));
        g_rebootPending = true;
        g_rebootAtMs = millis() + 200;
        DynamicJsonDocument out(64);
        out["ok"] = true;
        sendJsonReply(c, msg::CMD, seq, out);
        return;
    }
    if (strcmp(cmd, "subscribe") == 0 || strcmp(cmd, "log_subscribe") == 0) {
        if (strcmp(cmd, "log_subscribe") == 0) {
            c.subLog = cbool(d, p, "on", c.subLog);
        } else {
            if (!p.isNull() && p["preview"].is<bool>()) c.subPreview = p["preview"].as<bool>();
            else if (d["preview"].is<bool>()) c.subPreview = d["preview"].as<bool>();
            if (!p.isNull() && p["status"].is<bool>()) c.subStatus = p["status"].as<bool>();
            else if (d["status"].is<bool>()) c.subStatus = d["status"].as<bool>();
            if (!p.isNull() && p["power"].is<bool>()) c.subPower = p["power"].as<bool>();
            else if (d["power"].is<bool>()) c.subPower = d["power"].as<bool>();
            if (!p.isNull() && p["log"].is<bool>()) c.subLog = p["log"].as<bool>();
            else if (d["log"].is<bool>()) c.subLog = d["log"].as<bool>();
        }
        RLOG_INFO("PROTO", "event=subscribe client=%s#%u preview=%d status=%d power=%d log=%d", CL_ARGS(c),
                  c.subPreview ? 1 : 0, c.subStatus ? 1 : 0, c.subPower ? 1 : 0, c.subLog ? 1 : 0);
        DynamicJsonDocument out(128);
        out["ok"] = true;
        sendJsonReply(c, msg::CMD, seq, out);
        return;
    }
    const bool faceWrite = strcmp(cmd, "face_rename") == 0 || strcmp(cmd, "face_reorder") == 0 ||
                           strcmp(cmd, "face_delete") == 0 || strcmp(cmd, "face_upsert") == 0 ||
                           strcmp(cmd, "faces_clear_user") == 0;
    if (faceWrite && !checkFacesWriteVersion(c, seq, d, p))
        return;
    if (strcmp(cmd, "face_rename") == 0) {
        handleFaceRename(c, seq, d, p);
        return;
    }
    if (strcmp(cmd, "face_reorder") == 0) {
        handleFaceReorder(c, seq, d, p);
        return;
    }
    if (strcmp(cmd, "face_delete") == 0) {
        handleFaceDelete(c, seq, d, p);
        return;
    }
    if (strcmp(cmd, "face_upsert") == 0) {
        handleFaceUpsert(c, seq, d, p);
        return;
    }
    if (strcmp(cmd, "faces_clear_user") == 0) {
        handleFacesClearUser(c, seq);
        return;
    }

    if (strcmp(cmd, "set_device_name") == 0) {
        // Absent/null `name` clears the override and restores the default "Rina-XXXX".
        const char* requested = cstr(d, p, "name", "");
        String nameErr;
        if (!bleTransportSetDeviceName(requested, nameErr)) {
            ++runtimeState().commandsRejected;
            touchRuntimeStateSlow();
            sendErrorReply(c, seq, 400, nameErr);
            return;
        }
        const bool persisted = saveRuntimeSettings();
        wifiManagerRefreshServiceName();
        char effective[MAX_DEVICE_NAME_BYTES + 1];
        bleTransportDeviceName(effective, sizeof(effective));
        ++runtimeState().commandsAccepted;
        touchRuntimeState();
        DynamicJsonDocument out(256);
        out["ok"] = true;
        out["name"] = effective;
        out["customName"] = runtimeState().deviceName.length() > 0;
        // Report persistence separately: the name is already live over BLE even
        // if LittleFS was unavailable, but it would not survive a reboot.
        out["persisted"] = persisted;
        sendJsonReply(c, msg::CMD, seq, out);
        return;
    }

    // Sent on every LED a hovering pencil crosses: answered with a bare ack,
    // not the status document, and it is not board state, so no state bump.
    if (strcmp(cmd, "set_hint_led") == 0) {
        int led = cint(d, p, "led", -1);
        int mirror = cint(d, p, "mirror", -1);
        // Range first, so a bad LED (either field) is a 400 in every output mode.
        if (led < -1 || led >= static_cast<int>(LED_COUNT)) {
            ++runtimeState().commandsRejected;
            sendErrorReply(c, seq, 400, "led must be -1 or 0.." + String(LED_COUNT - 1));
            return;
        }
        if (mirror < -1 || mirror >= static_cast<int>(LED_COUNT)) {
            ++runtimeState().commandsRejected;
            sendErrorReply(c, seq, 400, "mirror must be -1 or 0.." + String(LED_COUNT - 1));
            return;
        }
        bool shown = false;
        const bool isControlOutput = runtimeState().outputMode == "control";
        if (led >= 0 && !isControlOutput) {
            // Only the control output shows the hint LED; silently decline
            // without touching the renderer while another output owns it.
            shown = false;
        } else {
            String hintErr;
            if (!setHintLed(led, mirror, static_cast<uint8_t>(&c - g_clients), hintErr)) {
                ++runtimeState().commandsRejected;
                sendErrorReply(c, seq, 400, hintErr);
                return;
            }
            shown = (led >= 0) && isControlOutput;
        }
        ++runtimeState().commandsAccepted;
        StaticJsonDocument<48> out;
        out["ok"] = true;
        out["shown"] = shown;
        sendJsonReply(c, msg::CMD, seq, out);
        return;
    }

    String err;
    bool ok = true;
    int errCode = 400;
    if (strcmp(cmd, "set_color") == 0)
        ok = setColor(cstr(d, p, "hex", ""), err);
    else if (strcmp(cmd, "set_brightness") == 0)
        setBrightness(cint(d, p, "raw", cint(d, p, "brightness", DEFAULT_BRIGHTNESS)));
    else if (strcmp(cmd, "set_mode") == 0) {
        ok = setMode(cstr(d, p, "mode", DEFAULT_MODE), true);
        if (ok)
            stopFirmwareScroll(false, false, false);
        else
            err = "invalid mode";
    }
    else if (strcmp(cmd, "set_auto_interval") == 0)
        setAutoInterval((uint32_t)cint(d, p, "ms", DEFAULT_AUTO_INTERVAL_MS), true);
    else if (strcmp(cmd, "set_scroll_interval") == 0) {
        uint16_t interval = cScrollInterval(d, p);
        scrollSessionSetInterval(interval, cUiFps(d, p, interval));
    } else if (strcmp(cmd, "start_scroll") == 0) {
        uint16_t interval = cScrollInterval(d, p);
        uint8_t uiFps = cUiFps(d, p, interval);
        const char* st = cstr(d, p, "sourceText", nullptr);
        if (st && st[0]) {
            size_t sl = strlen(st);
            if (sl > MAX_SCROLL_TEXT_BYTES) {
                sendErrorReply(c, seq, 413, "sourceText too large");
                return;
            }
            scrollSessionSetSourceText(st, (uint16_t)sl);
        }
        if ((!p.isNull() && p["loop"].is<bool>()) || d["loop"].is<bool>())
            scrollSessionSetLoop(cbool(d, p, "loop", true));
        const bool started = startFirmwareScroll(interval, uiFps);
        RLOG_AT(started ? RINA_LOG_INFO : RINA_LOG_WARN, "PROTO",
                "event=start_scroll client=%s#%u ivl=%u fps=%u started=%d frames=%u text_len=%u", CL_ARGS(c),
                static_cast<unsigned>(interval), static_cast<unsigned>(uiFps), started ? 1 : 0,
                static_cast<unsigned>(runtimeState().scrollFrameCount),
                static_cast<unsigned>(runtimeScrollMeta().hasSourceText
                                          ? runtimeScrollMeta().sourceTextByteLength : 0));
    } else if (strcmp(cmd, "set_scroll_loop") == 0) {
        scrollSessionSetLoop(cbool(d, p, "loop", true));
    } else if (strcmp(cmd, "scroll_step") == 0) {
        uint8_t f[FRAME_BYTES];
        if (scrollSessionStep(cint(d, p, "direction", 1) < 0 ? -1 : 1, f)) {
            clearQueuedPackedFrames();
            LedPresentationContext stepCtx;
            scrollSessionFillPresentationContext(stepCtx, LedPresentationSource::ScrollStep, "firmware_text_scroll_step", false);
            applyPackedFrameImmediate(f, "firmware_text_scroll_step", &stepCtx);
        }
    } else if (strcmp(cmd, "scroll_seek") == 0) {
        scrollSessionSeek(static_cast<uint16_t>(constrain(cint(d, p, "frameIndex", 0), 0, 0xFFFF)));
    } else if (strcmp(cmd, "pause_scroll") == 0)
        scrollSessionSetUserPaused(true);
    else if (strcmp(cmd, "resume_scroll") == 0) {
        scrollSessionRewindIfEnded();
        scrollSessionSetUserPaused(false);
    } else if (strcmp(cmd, "stop_scroll") == 0)
        stopFirmwareScroll(cbool(d, p, "restoreAuto", scrollSessionGetRestoreAuto()), cbool(d, p, "clear", true), true);
    else if (strcmp(cmd, "pause") == 0) {
        runtimeState().paused = true;
        runtimeState().playback = "paused";
        touchRuntimeState();
    } else if (strcmp(cmd, "resume") == 0) {
        scrollSessionRewindIfEnded();
        scrollSessionSetUserPaused(false);
        // A firmware scroll owns paused/playback: the call above has just set
        // them ("scroll", or "scroll_paused" while a system pause remains).
        if (!runtimeState().firmwareScrollActive && !runtimeState().firmwareScrollPaused) {
            runtimeState().paused = false;
            if (runtimeState().playback == "paused")
                runtimeState().playback = isAutoMode() ? "auto_saved_face" : DEFAULT_PLAYBACK;
        }
        touchRuntimeState();
    } else if (strcmp(cmd, "apply_saved_face") == 0) {
        // A saved face `id` (when present) pins the apply to a specific face
        // rather than its position in the list: another client's reorder or
        // delete between this client's list refresh and its tap would
        // otherwise make a plain `index` apply the wrong face.
        const String idIn = String(cstr(d, p, "id", ""));
        if (!idIn.isEmpty()) {
            if (!ensureSavedFacesLoaded()) {
                ok = false;
                errCode = 503;
                err = "saved faces unavailable";
            } else {
                int foundIndex = -1;
                const uint16_t count = runtimeAutoFaceCount();
                RuntimeFace* faces = runtimeAutoFaces();
                for (uint16_t i = 0; i < count; ++i) {
                    if (idIn == faces[i].id) {
                        foundIndex = (int)i;
                        break;
                    }
                }
                if (foundIndex < 0) {
                    ok = false;
                    errCode = 404;
                    err = String("saved face not found: ") + idIn;
                } else {
                    stopFirmwareScroll(false, false, false);
                    setMode("manual", false);
                    scrollSessionSetRestoreAuto(false);
                    ok = applySavedFaceIndex(
                        static_cast<uint16_t>(foundIndex),
                        String(cstr(d, p, "reason", "rinalink_apply_saved_face")),
                        cstr(d, p, "playback", DEFAULT_PLAYBACK));
                    if (!ok)
                        err = "saved face apply failed";
                }
            }
        } else if (!ensureSavedFacesLoaded()) {
            // Reject before the scroll/mode changes below, as the id form does.
            ok = false;
            errCode = 503;
            err = "saved faces unavailable";
        } else {
            stopFirmwareScroll(false, false, false);
            setMode("manual", false);
            scrollSessionSetRestoreAuto(false);
            const int index = cint(d, p, "index", runtimeState().autoFaceIndex);
            ok = applySavedFaceIndex(
                static_cast<uint16_t>(index < 0 ? 0 : index),
                String(cstr(d, p, "reason", "rinalink_apply_saved_face")),
                cstr(d, p, "playback", DEFAULT_PLAYBACK));
            if (!ok)
                err = "saved face apply failed";
        }
    } else if (strcmp(cmd, "button") == 0) {
        // §1.5 / v1.2: a button ends group-timed playback, even if this
        // particular button does not itself stop/replace the scroll --
        // except the brightness buttons (B4/B5), which do not affect scroll
        // timing and so must not exit group-timed mode, matching what the
        // physical gpio buttons already do for every button.
        const String buttonCode = String(cstr(d, p, "button", ""));
        const bool grpBefore = runtimeState().groupTimed;
        if (!isBrightnessButtonCode(buttonCode))
            scrollSessionExitGroupTimed();
        if (grpBefore && !runtimeState().groupTimed)
            RLOG_INFO("GROUP", "event=exit reason=button origin=%.32s idx=%u/%u", rinaLogOrigin(),
                      static_cast<unsigned>(runtimeState().scrollFrameIndex),
                      static_cast<unsigned>(runtimeState().scrollFrameCount));
        ok = runButtonAction(buttonCode, "rinalink");
        if (!ok)
            err = "button action failed";
    }
    else if (strcmp(cmd, "terminate_other_activities") == 0) {
        // setMode validates targetMode before changing anything (and stops an
        // active scroll itself), so an unknown mode is rejected with no effect.
        ok = setMode(cstr(d, p, "targetMode", "manual"), false);
        if (ok)
            stopFirmwareScroll(false, true, false);
        else
            err = "invalid targetMode";
    } else if (strcmp(cmd, "reset_battery_min") == 0)
        resetBatteryVoltageMinimum();
    else if (strcmp(cmd, "reset_battery_max") == 0)
        resetBatteryVoltageMaximum();
    else if (strcmp(cmd, "battery_overlay") == 0)
        showBatteryOverlay(cbool(d, p, "singleShot", true));
    else {
        ok = false;
        err = String("unknown command: ") + cmd;
    }
    if (!ok) {
        ++runtimeState().commandsRejected;
        touchRuntimeStateSlow();
        sendErrorReply(c, seq, errCode, err);
        return;
    }
    ++runtimeState().commandsAccepted;
    touchRuntimeState();
#if ENABLE_SERIAL_DIAGNOSTICS
    {
        static const char* const kOwnerCmds[] = {"set_mode", "apply_saved_face", "start_scroll",
                                                 "stop_scroll", "pause", "resume", "pause_scroll",
                                                 "resume_scroll", "scroll_step", "scroll_seek",
                                                 "terminate_other_activities"};
        bool takes = false;
        for (const char* name : kOwnerCmds)
            takes = takes || strcmp(cmd, name) == 0;
        if (strcmp(cmd, "button") == 0) {
            const char* b = cstr(d, p, "button", "");
            // Brightness (B4/B5) and the battery overlay (B6) do not take the pixels.
            takes = !isBrightnessButtonCode(String(b)) && strcasecmp(b, "B6") != 0;
        }
        if (takes) {
            char tag[12];
            snprintf(tag, sizeof(tag), "%s#%u", CL_ARGS(c));
            rinaLogNoteOwner(tag);
        }
    }
#endif
    if (strcmp(cmd, "apply_saved_face") == 0) {
        sendApplySavedFaceReply(c, seq);
        return;
    }
    DynamicJsonDocument out(512);
    reply(out);
    sendJsonReply(c, msg::CMD, seq, out);
}

// --- GET_* handlers ------------------------------------------------------------------
static void handleGetStatus(ClientSlot& c, uint8_t seq, const uint8_t* payload, uint16_t len) {
    bool lite = false;
    if (len > 0) {
        StaticJsonDocument<128> d;
        if (!deserializeJson(d, payload, len))
            lite = d["lite"] | false;
    }
    PsramJsonDocument d(statusJsonCapacity(lite));
    buildStatusJson(d, lite);
    sendJsonReply(c, msg::GET_STATUS, seq, d);
}

static void handleGetPower(ClientSlot& c, uint8_t seq) {
    DynamicJsonDocument d(1024);
    d["ok"] = true;
    addPower(d.createNestedObject("power"));
    sendJsonReply(c, msg::GET_POWER, seq, d);
}

static void handleGetScrollMeta(ClientSlot& c, uint8_t seq) {
    const size_t textCap = static_cast<size_t>(MAX_SCROLL_TEXT_BYTES) + 1U;
    char* text = static_cast<char*>(heap_caps_malloc(textCap, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
    if (!text)
        text = static_cast<char*>(malloc(textCap));
    if (!text) {
        sendErrorReply(c, seq, 507, "insufficient memory for scroll meta");
        return;
    }
    PsramJsonDocument d(static_cast<size_t>(MAX_SCROLL_TEXT_BYTES) + 2048);
    ScrollMetaOut o;
    bool copied = scrollSessionCopyMeta(o, text, textCap);
    d["ok"] = true;
    d["scrollTimelineId"] = o.meta.timelineId;
    d["hasSourceText"] = o.meta.hasSourceText && copied;
    if (o.meta.hasSourceText && copied)
        d["sourceText"] = text;
    d["sourceTextBytes"] = o.meta.sourceTextByteLength;
    d["fontId"] = o.meta.fontId;
    d["generatorVersion"] = o.meta.generatorVersion;
    d["uiFps"] = o.meta.uiFps;
    d["scrollIntervalMs"] = o.scrollIntervalMs;
    d["frameCount"] = o.frameCount;
    d["frameIndex"] = o.frameIndex;
    d["uploadComplete"] = o.meta.uploadComplete;
    d["firmwareScrollActive"] = o.active;
    d["firmwareScrollPaused"] = o.paused;
    d["firmwareScrollUserPaused"] = o.userPaused;
    d["firmwareScrollSystemPaused"] = o.systemPaused;
    d["scrollLoop"] = o.loop;
    d["groupTimed"] = o.groupTimed;

    // The serialized JSON (sourceText up to 4 KB) can exceed MAX_PAYLOAD_BYTES;
    // emitJson (via sendJsonReply) spans it across multiple FLAG_MORE frames as
    // needed (item 2).
    sendJsonReply(c, msg::GET_SCROLL_META, seq, d);
    free(text);
}

static void buildPreviewSyncJson(JsonDocument& d) {
    // Presentation identity/timing comes from the last successful LED latch.
    // Control flags come from a fresh scroll-lock snapshot because pause/loop
    // commands do not themselves render a frame and would otherwise leave the
    // reply advertising stale state until the next presentation.
    ScrollSessionSnapshot live = scrollSessionSnapshot();
    FrameStateSnapshot fs = readFrameStateSnapshot();
    // Read the latch sample last, immediately before sampledAtUs, so a Core-1
    // tick concurrent with the slower state snapshots cannot make the reply
    // one presentation older than necessary.
    LedPresentedSample s = readLedPresentedSample();
    const uint64_t sampledAtUs = static_cast<uint64_t>(esp_timer_get_time());
    d["ok"] = true;
    d["v"] = runtimeStateVersion();
    d["mode"] = runtimeState().mode;
    d["outputMode"] = runtimeState().outputMode;
    d["outputStreamID"] = runtimeState().outputStreamID;
    d["outputPositionMs"] = runtimeState().outputPositionMs;
    d["playback"] = runtimeState().playback;
    d["autoFaceIndex"] = runtimeState().autoFaceIndex;
    d["autoFaceCount"] = runtimeAutoFaceCount();
    d["lastReason"] = fs.lastReason;
    d["valid"] = s.valid;
    d["presentedSeq"] = s.presentedSeq;
    d["scrollAdvanceSeq"] = s.scrollAdvanceSeq;
    d["source"] = ledPresentationSourceName(s.source);
    d["reason"] = s.reason;
    d["scrollTimelineId"] = s.timelineId;
    d["presentedFrameIndex"] = s.presentedFrameIndex;
    d["presentedFrameCount"] = s.presentedFrameCount;
    d["frameIndex"] = s.presentedFrameIndex;
    d["frameCount"] = s.presentedFrameCount;
    d["presentedAtUs"] = s.presentedAtUs;
    d["sampledAtUs"] = sampledAtUs;
    d["renderStartUs"] = s.renderStartUs;
    d["renderDurationUs"] = s.renderDurationUs;
    d["scrollIntervalMs"] = s.nominalIntervalMs;
    d["uiFps"] = s.uiFps;
    d["firmwareScrollActive"] = live.firmwareScrollActive;
    d["firmwareScrollPaused"] = live.firmwareScrollPaused;
    d["firmwareScrollUserPaused"] = live.firmwareScrollUserPaused;
    d["firmwareScrollSystemPaused"] = live.firmwareScrollSystemPaused;
    d["scrollLoop"] = live.scrollLoop;
    d["groupTimed"] = live.groupTimed;
    d["rateEligible"] = s.rateEligible;
}

static void handleGetPreviewSync(ClientSlot& c, uint8_t seq) {
    DynamicJsonDocument d(1280);
    buildPreviewSyncJson(d);
    sendJsonReply(c, msg::GET_PREVIEW_SYNC, seq, d);
}

static void handlePing(ClientSlot& c, uint8_t seq) {
    DynamicJsonDocument d(96);
    d["ok"] = true;
    d["uptimeMs"] = millis() - runtimeState().bootMs;
    sendJsonReply(c, msg::PING, seq, d);
}

// --- SET_FRAME / GET_FRAME (binary, §3.2) ---------------------------------------------
static const char* playbackForEnum(uint8_t v) {
    switch (v) {
    case 0: return "idle";
    case 1: return "paused";
    case 2: return "scroll";
    case 3: return "auto";
    default: return DEFAULT_PLAYBACK;
    }
}

// Logging-only SET_FRAME stream tracker (loop task). Per frame it only bumps
// counters; formatting happens at stream start/stop and at most once a second.
static struct {
    int8_t slot = -1;
    char kind[12] = "";
    char stream[9] = "";
    uint32_t startMs = 0, lastMs = 0, frames = 0, winStartMs = 0, winFrames = 0;
    uint32_t rej = 0, winRej = 0, dropBase = 0, statsLast = 0, statsSuppressed = 0;
} g_frameStream;

#if ENABLE_SERIAL_DIAGNOSTICS
// `origin` is who ended the stream; a NULL origin uses what the output-mode / button path
// recorded in g_rinaLogStreamStopOrigin ("-" when nobody did, e.g. idle timeout).
static void logStreamStop(const char* reason, const char* origin = nullptr) {
    if (g_frameStream.slot < 0) return;
    const uint32_t dur = g_frameStream.lastMs - g_frameStream.startMs;
    const uint32_t avg = dur ? static_cast<uint32_t>((uint64_t)g_frameStream.frames * 1000U / dur) : 0;
    const ClientSlot& sc = g_clients[g_frameStream.slot];
    if (!origin)
        origin = g_rinaLogStreamStopOrigin[0] ? g_rinaLogStreamStopOrigin : "-";
    RLOG_INFO("STREAM",
              "event=stop client=%s#%u kind=%s frames=%lu dur_ms=%lu avg_fps=%u drop=%lu rej=%lu reason=%s origin=%.32s",
              carrierName(sc.carrier), static_cast<unsigned>(g_frameStream.slot), g_frameStream.kind,
              (unsigned long)g_frameStream.frames, (unsigned long)dur, (unsigned)avg,
              (unsigned long)(runtimeState().framesDropped - g_frameStream.dropBase),
              (unsigned long)g_frameStream.rej, reason, origin);
    g_frameStream.slot = -1;
    g_rinaLogStreamActive = false;
    g_rinaLogStreamStopOrigin[0] = '\0';
}

static void noteStreamFrame(ClientSlot& c, const char* prevOut, const char* prevOwner) {
    const uint32_t now = millis();
    const int8_t slot = static_cast<int8_t>(&c - g_clients);
    char kind[12];
    char stream[9];
    snprintf(kind, sizeof(kind), "%s", runtimeState().outputMode.c_str());
    snprintf(stream, sizeof(stream), "%s", runtimeState().outputStreamID);
    const bool changed = g_frameStream.slot != slot || strcmp(g_frameStream.kind, kind) != 0 ||
                         strcmp(g_frameStream.stream, stream) != 0;
    // sPrevSlot: the client that owned the stream before the last ownership change. Contention
    // is ownership alternating back (A -> B -> A within 1 s); a single change is a takeover and
    // always prints stop (old owner) and start (new owner).
    static int8_t sPrevSlot = -1;
    static uint32_t sLastChangeMs = 0;
    static uint32_t sSwitches = 0;
    static uint32_t sContLast = 0;
    static uint32_t sContSup = 0;
    if (changed) {
        const int8_t oldSlot = g_frameStream.slot;
        const bool alternating = oldSlot >= 0 && slot != oldSlot && slot == sPrevSlot && sLastChangeMs != 0 &&
                                 now - sLastChangeMs < 1000;
        sLastChangeMs = now;
        if (slot != oldSlot && oldSlot >= 0)
            sPrevSlot = oldSlot;
        if (alternating) {
            ++sSwitches;
            if (rinaLogRateReadyCount(sContLast, 1000, sContSup)) {
                RLOG_WARN("STREAM", "event=contended a=%s#%d b=%s#%u kind=%s switches=%lu",
                          oldSlot >= 0 ? carrierName(g_clients[oldSlot].carrier) : "-",
                          static_cast<int>(oldSlot), CL_ARGS(c), kind, (unsigned long)sSwitches);
                sSwitches = 0;
            }
            g_frameStream.slot = slot;
            snprintf(g_frameStream.kind, sizeof(g_frameStream.kind), "%s", kind);
            snprintf(g_frameStream.stream, sizeof(g_frameStream.stream), "%s", stream);
            g_frameStream.startMs = now;
            g_frameStream.frames = 0;
            g_frameStream.winFrames = 0;
            g_frameStream.winStartMs = now;
            g_frameStream.rej = 0;
            g_frameStream.winRej = 0;
            g_frameStream.dropBase = runtimeState().framesDropped;
            g_rinaLogStreamActive = true;
            g_rinaLogStreamStopOrigin[0] = '\0';
            char qtag[12];
            snprintf(qtag, sizeof(qtag), "%s#%u", CL_ARGS(c));
            rinaLogNoteOwner(qtag, true);
        } else {
            char takeover[33];
            snprintf(takeover, sizeof(takeover), "%s#%u:set_frame", CL_ARGS(c));
            if (g_frameStream.slot >= 0)
                logStreamStop("takeover", takeover);
            g_frameStream.slot = slot;
            g_rinaLogStreamActive = true;
            g_rinaLogStreamStopOrigin[0] = '\0';
            snprintf(g_frameStream.kind, sizeof(g_frameStream.kind), "%s", kind);
            snprintf(g_frameStream.stream, sizeof(g_frameStream.stream), "%s", stream);
            g_frameStream.startMs = now;
            g_frameStream.frames = 0;
            g_frameStream.winFrames = 0;
            g_frameStream.winStartMs = now;
            g_frameStream.rej = 0;
            g_frameStream.winRej = 0;
            g_frameStream.statsLast = now;
            g_frameStream.dropBase = runtimeState().framesDropped;
            char pbTok[17];
            RLOG_INFO("STREAM",
                      "event=start client=%s#%u kind=%s stream=%.8s playback=%.16s prev_out=%s prev_owner=%s",
                      CL_ARGS(c), kind, stream,
                      rinaLogToken(pbTok, sizeof(pbTok), runtimeState().playback.c_str()), prevOut,
                      prevOwner);
            char tag[12];
            snprintf(tag, sizeof(tag), "%s#%u", CL_ARGS(c));
            rinaLogNoteOwner(tag);
        }
    }
    g_frameStream.lastMs = now;
    ++g_frameStream.frames;
    ++g_frameStream.winFrames;
    if (now - g_frameStream.winStartMs >= 1000) {
        const uint32_t win = now - g_frameStream.winStartMs;
        RLOG_INFO("STREAM",
                  "event=stats client=%s#%u kind=%s fps=%u frames=%lu drop=+%lu rej=+%lu q=%u pos_ms=%lu",
                  CL_ARGS(c), kind, (unsigned)((uint64_t)g_frameStream.winFrames * 1000U / win),
                  (unsigned long)g_frameStream.frames,
                  (unsigned long)(runtimeState().framesDropped - g_frameStream.dropBase),
                  (unsigned long)g_frameStream.winRej, (unsigned)queuedPackedFrameCount(),
                  (unsigned long)runtimeState().outputPositionMs);
        g_frameStream.winStartMs = now;
        g_frameStream.winFrames = 0;
        g_frameStream.winRej = 0;
    }
}
#endif

static void handleSetFrame(ClientSlot& c, uint8_t seq, const uint8_t* payload, uint16_t len) {
    if (len < 2) {
        sendErrorReply(c, seq, 400, "SET_FRAME payload too short");
        return;
    }
    uint8_t playbackEnum = payload[0];
    uint8_t reasonLen = payload[1];
    if (len < (size_t)2 + reasonLen + FRAME_BYTES) {
        sendErrorReply(c, seq, 400, "SET_FRAME payload truncated");
        return;
    }
    String reason;
    if (reasonLen)
        reason = String(reinterpret_cast<const char*>(payload + 2), reasonLen);
    else
        reason = "rinalink_frame";
    const uint8_t* frameBits = payload + 2 + reasonLen;

    String err;
    if (!validatePackedFrame(frameBits, err)) {
        ++runtimeState().framesRejected;
#if ENABLE_SERIAL_DIAGNOSTICS
        // Counted against the stream only when the sender owns it.
        if (g_frameStream.slot == static_cast<int8_t>(&c - g_clients)) {
            ++g_frameStream.rej;
            ++g_frameStream.winRej;
        }
#endif
        touchRuntimeStateSlow();
        sendErrorReply(c, seq, 400, err);
        return;
    }
    String playback = playbackForEnum(playbackEnum);
#if ENABLE_SERIAL_DIAGNOSTICS
    char prevOut[16];
    char prevOwner[33];
    snprintf(prevOut, sizeof(prevOut), "%s", runtimeState().outputMode.c_str());
    snprintf(prevOwner, sizeof(prevOwner), "%s", rinaLogOwner());
#endif
    // SET_FRAME is an externally driven stream in every playback enum. It
    // replaces firmware scroll/auto ownership regardless of a caller's reason.
    takeOverExternalFrame();
    runtimeState().playback = playback;
    if (!applyPackedFrameQueued(frameBits, reason, err)) {
        sendErrorReply(c, seq, 400, err);
        return;
    }
    setRuntimeOutputFromFrameReason(reason.c_str());
#if ENABLE_SERIAL_DIAGNOSTICS
    noteStreamFrame(c, prevOut, prevOwner);
#endif
    DynamicJsonDocument d(128);
    d["ok"] = true;
    sendJsonReply(c, msg::SET_FRAME, seq, d);
}

static void handleGetFrame(ClientSlot& c, uint8_t seq) {
    uint8_t f[FRAME_BYTES];
    withFrameLock([&]() { memcpy(f, runtimeFrameBits(), FRAME_BYTES); });
    sendFrame(c, static_cast<uint8_t>(msg::GET_FRAME | 0x80), seq, 0, f, FRAME_BYTES);
}

// --- Blob handlers (§3.3) --------------------------------------------------------------
constexpr size_t MAX_FACES_BLOB_BYTES = MAX_FACES_DOCUMENT_BYTES;

static void handleBlobBegin(ClientSlot& c, uint8_t seq, const uint8_t* payload, uint16_t len) {
    expireBlobSessions();
    resetBlob(c);
    int selfSlot = static_cast<int>(&c - g_clients);
    if (len == 0) {
        resetBlob(c);
        sendErrorReply(c, seq, 400, "empty BLOB_BEGIN payload");
        return;
    }
    PsramJsonDocument d(jsonCapacityFor(len));
    if (deserializeJson(d, payload, len)) {
        resetBlob(c);
        sendErrorReply(c, seq, 400, "invalid BLOB_BEGIN JSON");
        return;
    }
    const char* kind = d["kind"] | "";
    if (!d["totalBytes"].is<uint32_t>()) {
        sendErrorReply(c, seq, 400, "invalid totalBytes");
        return;
    }
    uint32_t totalBytes = d["totalBytes"].as<uint32_t>();
    uint16_t chunkMax = c.transport->preferredChunkBytes(ClientId{static_cast<uint8_t>(selfSlot)});
    if (chunkMax == 0 || chunkMax > 4032)
        chunkMax = 4032;

    if (strcmp(kind, "scroll") == 0) {
        // Item 10: only one client may hold an in-progress scroll upload at a time.
        if (g_activeScrollBlobSlot != -1 && g_activeScrollBlobSlot != selfSlot) {
            RLOG_WARN("BLOB", "event=busy client=%s#%u kind=%s owner=%s#%d", CL_ARGS(c), kind,
                      carrierName(g_clients[g_activeScrollBlobSlot].carrier), g_activeScrollBlobSlot);
            resetBlob(c);
            sendErrorReply(c, seq, 409, "scroll upload already in progress");
            return;
        }
        if (!runtimeScrollFrameBufferReady()) {
            resetBlob(c);
            sendErrorReply(c, seq, 507, "scroll frame buffer unavailable");
            return;
        }
        bool append = d["append"] | false;
        JsonVariant noPayload;
        uint16_t interval = cScrollInterval(d, noPayload);
        uint8_t uiFps = cUiFps(d, noPayload, interval);
        uint32_t implied = totalBytes / FRAME_BYTES;
        uint32_t totalFrames = d["totalFrames"] | (append ? runtimeState().scrollFrameCount + implied : implied);
        const uint32_t existingFrames = append ? runtimeState().scrollFrameCount : 0;
        if (totalFrames > MAX_SCROLL_FRAMES || implied > MAX_SCROLL_FRAMES ||
            existingFrames > MAX_SCROLL_FRAMES || implied > MAX_SCROLL_FRAMES - existingFrames) {
            resetBlob(c);
            sendErrorReply(c, seq, 413, "too many scroll frames");
            return;
        }
        if (totalBytes % FRAME_BYTES != 0 || totalFrames < existingFrames + implied) {
            resetBlob(c);
            sendErrorReply(c, seq, 400, "scroll totalBytes/totalFrames mismatch");
            return;
        }
        // Gather + validate everything (including sourceText length) BEFORE marking
        // the session live, so a validation failure never leaves c.blob.kind set to
        // Scroll with a half-initialized txn (item 5: BLOB_CHUNK would otherwise
        // write into the live scroll buffer after a failed BLOB_BEGIN).
        const char* tid = d["timelineId"] | "";
        const char* fid = d["fontId"] | "";
        const char* gen = d["generatorVersion"] | "";
        const char* txt = d["sourceText"] | (const char*)nullptr;
        if (!append && txt && strlen(txt) > MAX_SCROLL_TEXT_BYTES) {
            resetBlob(c);
            sendErrorReply(c, seq, 413, "sourceText too large");
            return;
        }
        uint8_t* scrollBuf = static_cast<uint8_t*>(heap_caps_malloc(
            totalBytes ? totalBytes : 1, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
        if (!scrollBuf)
            scrollBuf = static_cast<uint8_t*>(malloc(totalBytes ? totalBytes : 1));
        if (!scrollBuf) {
            resetBlob(c);
            sendErrorReply(c, seq, 507, "insufficient memory for scroll upload");
            return;
        }
        c.blob.kind = BlobKind::Scroll;
        c.blob.append = append;
        c.blob.hasExplicitTiming = d["intervalMs"].is<int>() || d["fps"].is<int>() || d["uiFps"].is<int>();
        c.blob.intervalMs = interval;
        c.blob.uiFps = uiFps;
        c.blob.totalFrames = (uint16_t)totalFrames;
        c.blob.framesReceived = 0;
        c.blob.expectedOffset = 0;
        c.blob.scrollBuf = scrollBuf;
        c.blob.scrollCap = totalBytes;
        c.blob.scrollTimelineId = tid;
        c.blob.scrollFontId = fid;
        c.blob.scrollGeneratorVersion = gen;
        c.blob.scrollSourceText = txt ? txt : "";
        g_activeScrollBlobSlot = selfSlot;
    } else if (strcmp(kind, "scroll_bitmap") == 0) {
        // Item 10 (shared with kind:"scroll"): only one client may hold an
        // in-progress scroll upload of either kind at a time.
        if (g_activeScrollBlobSlot != -1 && g_activeScrollBlobSlot != selfSlot) {
            RLOG_WARN("BLOB", "event=busy client=%s#%u kind=%s owner=%s#%d", CL_ARGS(c), kind,
                      carrierName(g_clients[g_activeScrollBlobSlot].carrier), g_activeScrollBlobSlot);
            resetBlob(c);
            sendErrorReply(c, seq, 409, "scroll upload already in progress");
            return;
        }
        if (!runtimeScrollFrameBufferReady()) {
            resetBlob(c);
            sendErrorReply(c, seq, 507, "scroll frame buffer unavailable");
            return;
        }
        uint32_t width = d["width"] | 0;
        uint32_t rows = d["rows"] | 0;
        if (width < 22 || width > 3093) {
            resetBlob(c);
            sendErrorReply(c, seq, 400, "scroll_bitmap width out of range");
            return;
        }
        if (rows != MATRIX_ROWS) {
            resetBlob(c);
            sendErrorReply(c, seq, 400, "scroll_bitmap rows must be 18");
            return;
        }
        uint32_t stride = (width + 7) / 8;
        if (totalBytes != MATRIX_ROWS * stride) {
            resetBlob(c);
            sendErrorReply(c, seq, 400, "scroll_bitmap totalBytes mismatch");
            return;
        }
        // Board group v1 (§1.4): optional viewport into a wider virtual/stitched
        // screen. Both fields must be present and valid together, else 400.
        const bool hasVirtualWidth = !d["virtualWidth"].isNull();
        const bool hasViewportX = !d["viewportX"].isNull();
        bool hasViewport = false;
        uint32_t virtualWidth = 22;
        uint32_t viewportX = 0;
        if (hasVirtualWidth || hasViewportX) {
            if (!hasVirtualWidth || !hasViewportX) {
                resetBlob(c);
                sendErrorReply(c, seq, 400, "scroll_bitmap viewportX/virtualWidth must both be present");
                return;
            }
            const int vw = d["virtualWidth"] | 0;
            const int vx = d["viewportX"] | -1;
            if (vw < 22 || vw > 200) {
                resetBlob(c);
                sendErrorReply(c, seq, 400, "scroll_bitmap virtualWidth out of range");
                return;
            }
            if (vx < 0 || vx > vw - 22) {
                resetBlob(c);
                sendErrorReply(c, seq, 400, "scroll_bitmap viewportX out of range");
                return;
            }
            if (width < (uint32_t)vw) {
                resetBlob(c);
                sendErrorReply(c, seq, 400, "scroll_bitmap width must be >= virtualWidth");
                return;
            }
            hasViewport = true;
            virtualWidth = (uint32_t)vw;
            viewportX = (uint32_t)vx;
        }
        // frameCount = max(1, width-V) + 1, computed without unsigned underflow.
        // V defaults to 22 (the legacy single-board width) when no viewport is given.
        uint32_t frameCount = group_math::viewportFrameCount(width, virtualWidth);
        if (frameCount > MAX_SCROLL_FRAMES) {
            resetBlob(c);
            sendErrorReply(c, seq, 413, "too many scroll frames");
            return;
        }
        const char* txt = d["sourceText"] | (const char*)nullptr;
        if (txt && strlen(txt) > MAX_SCROLL_TEXT_BYTES) {
            resetBlob(c);
            sendErrorReply(c, seq, 413, "sourceText too large");
            return;
        }
        uint8_t* bmBuf = static_cast<uint8_t*>(heap_caps_malloc(totalBytes ? totalBytes : 1, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
        if (!bmBuf)
            bmBuf = static_cast<uint8_t*>(malloc(totalBytes ? totalBytes : 1));
        if (!bmBuf) {
            resetBlob(c);
            sendErrorReply(c, seq, 507, "insufficient memory for scroll_bitmap upload");
            return;
        }
        JsonVariant noPayload;
        uint16_t interval = cScrollInterval(d, noPayload);
        uint8_t uiFps = cUiFps(d, noPayload, interval);
        c.blob.kind = BlobKind::ScrollBitmap;
        c.blob.bitmapBuf = bmBuf;
        c.blob.bitmapWidth = (uint16_t)width;
        c.blob.bitmapStride = (uint16_t)stride;
        c.blob.bitmapTotalBytes = totalBytes;
        c.blob.bitmapFrameCount = (uint16_t)frameCount;
        c.blob.bitmapTimelineId = d["timelineId"] | "";
        c.blob.bitmapFontId = d["fontId"] | "";
        c.blob.bitmapGeneratorVersion = d["generatorVersion"] | "";
        c.blob.bitmapSourceText = txt ? txt : "";
        c.blob.hasExplicitTiming = d["intervalMs"].is<int>() || d["fps"].is<int>() || d["uiFps"].is<int>();
        c.blob.intervalMs = interval;
        c.blob.uiFps = uiFps;
        c.blob.expectedOffset = 0;
        c.blob.bitmapHasViewport = hasViewport;
        c.blob.bitmapVirtualWidth = virtualWidth;
        c.blob.bitmapViewportX = viewportX;
        g_activeScrollBlobSlot = selfSlot;
    } else if (strcmp(kind, "faces") == 0) {
        JsonVariant noPayload;
        if (!checkFacesWriteVersion(c, seq, d, noPayload)) { resetBlob(c); return; }
        if (totalBytes > MAX_FACES_DOCUMENT_BYTES) {
            resetBlob(c);
            sendErrorReply(c, seq, 413, "faces document too large");
            return;
        }
        uint8_t* buf = static_cast<uint8_t*>(heap_caps_malloc(totalBytes ? totalBytes : 1, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
        if (!buf)
            buf = static_cast<uint8_t*>(malloc(totalBytes ? totalBytes : 1));
        if (!buf) {
            resetBlob(c);
            sendErrorReply(c, seq, 507, "insufficient memory for faces upload");
            return;
        }
        c.blob.kind = BlobKind::Faces;
        c.blob.facesConditional = !d["expectedGen"].isNull();
        c.blob.facesExpectedGen = d["expectedGen"] | 0U;
        c.blob.facesExpectedBootId = d["expectedBootId"] | "";
        c.blob.facesBuf = buf;
        c.blob.facesCap = totalBytes;
        c.blob.expectedOffset = 0;
    } else {
        resetBlob(c);
        sendErrorReply(c, seq, 400, "unknown blob kind");
        return;
    }
    c.blob.totalBytes = totalBytes;
    c.blob.lastActivityMs = millis();
    c.blob.generation = scrollSessionGeneration();
    {
        char tl[13];
        RLOG_INFO("BLOB",
                  "event=begin client=%s#%u kind=%s total=%lu frames=%u text_len=%u append=%d tl=%.12s ivl=%u chunk=%u",
                  CL_ARGS(c), blobKindName(c.blob.kind), (unsigned long)totalBytes,
                  static_cast<unsigned>(c.blob.totalFrames),
                  static_cast<unsigned>(c.blob.kind == BlobKind::Scroll ? c.blob.scrollSourceText.length() : 0),
                  c.blob.append ? 1 : 0,
                  rinaLogToken(tl, sizeof(tl), c.blob.kind == BlobKind::Scroll
                                                   ? c.blob.scrollTimelineId.c_str()
                                                   : c.blob.bitmapTimelineId.c_str()),
                  static_cast<unsigned>(c.blob.intervalMs), static_cast<unsigned>(chunkMax));
    }
    DynamicJsonDocument out(128);
    out["ok"] = true;
    out["chunkMax"] = chunkMax;
    out["offset"] = 0; // always 0: BLOB_BEGIN never resumes a prior session.
    sendJsonReply(c, msg::BLOB_BEGIN, seq, out);
}

static void handleBlobChunk(ClientSlot& c, uint8_t seq, const uint8_t* payload, uint16_t len) {
    expireBlobSessions();
    if (c.blob.kind == BlobKind::None) {
        sendErrorReply(c, seq, 400, "no active blob session");
        return;
    }
    if (len < 4) {
        sendErrorReply(c, seq, 400, "BLOB_CHUNK payload too short");
        return;
    }
    uint32_t offset = (uint32_t)payload[0] | ((uint32_t)payload[1] << 8) |
                       ((uint32_t)payload[2] << 16) | ((uint32_t)payload[3] << 24);
    const uint8_t* data = payload + 4;
    uint16_t dataLen = len - 4;
    if (offset != c.blob.expectedOffset) {
        sendErrorReply(c, seq, 400, "unexpected chunk offset", (int32_t)c.blob.expectedOffset);
        return;
    }
    {
        static uint32_t sChunkLast = 0;
        if (rinaLogRateReady(sChunkLast, 1000))
            RLOG_TRACE("BLOB", "event=chunk client=%s#%u off=%lu len=%u at=%lu/%lu", CL_ARGS(c),
                       (unsigned long)offset, (unsigned)dataLen, (unsigned long)offset,
                       (unsigned long)c.blob.totalBytes);
    }
    if (static_cast<uint64_t>(offset) + dataLen > c.blob.totalBytes) {
        sendErrorReply(c, seq, 413, "chunk exceeds declared blob size");
        return;
    }
    if (c.blob.kind == BlobKind::Scroll) {
        if (dataLen % FRAME_BYTES != 0) {
            sendErrorReply(c, seq, 400, "scroll chunk must be a multiple of 47 bytes");
            return;
        }
        uint16_t n = dataLen / FRAME_BYTES;
        if ((uint32_t)c.blob.framesReceived + n > c.blob.totalFrames) {
            sendErrorReply(c, seq, 413, "scroll chunk exceeds totalFrames");
            return;
        }
        String err;
        for (uint16_t i = 0; i < n; i++) {
            if (!validatePackedFrame(data + (size_t)i * FRAME_BYTES, err)) {
                sendErrorReply(c, seq, 400, String("invalid scroll frame: ") + err);
                return;
            }
        }
        if (c.blob.expectedOffset + dataLen > c.blob.scrollCap) {
            sendErrorReply(c, seq, 413, "scroll upload too large");
            return;
        }
        memcpy(c.blob.scrollBuf + c.blob.expectedOffset, data, dataLen);
        c.blob.framesReceived += n;
        c.blob.expectedOffset += dataLen;
        c.blob.lastActivityMs = millis();
        DynamicJsonDocument out(128);
        out["ok"] = true;
        out["offset"] = c.blob.expectedOffset;
        out["frames"] = c.blob.framesReceived;
        sendJsonReply(c, msg::BLOB_CHUNK, seq, out);
    } else if (c.blob.kind == BlobKind::ScrollBitmap) {
        if ((uint64_t)c.blob.expectedOffset + dataLen > c.blob.bitmapTotalBytes) {
            sendErrorReply(c, seq, 413, "scroll_bitmap upload too large");
            return;
        }
        memcpy(c.blob.bitmapBuf + c.blob.expectedOffset, data, dataLen);
        c.blob.expectedOffset += dataLen;
        c.blob.lastActivityMs = millis();
        DynamicJsonDocument out(64);
        out["ok"] = true;
        out["offset"] = c.blob.expectedOffset;
        sendJsonReply(c, msg::BLOB_CHUNK, seq, out);
    } else {
        if (c.blob.expectedOffset + dataLen > c.blob.facesCap) {
            sendErrorReply(c, seq, 413, "faces document too large");
            return;
        }
        memcpy(c.blob.facesBuf + c.blob.expectedOffset, data, dataLen);
        c.blob.expectedOffset += dataLen;
        c.blob.lastActivityMs = millis();
        DynamicJsonDocument out(64);
        out["ok"] = true;
        out["offset"] = c.blob.expectedOffset;
        sendJsonReply(c, msg::BLOB_CHUNK, seq, out);
    }
}

// --- scroll_bitmap expansion (§7.1, §1.4) ---------------------------------------------
// Maps a bitmap column `x` (0..21, absolute grid coordinate) at row `y` through the
// centred valid-x-range + logical LED index math (config.h ROW_LENGTHS/ROW_OFFSETS,
// mirrors MatrixGeometry.swift: xStart = (22 - rowLength) / 2, logical index =
// ROW_OFFSETS[y] + (x - xStart)). bitmapViewportX (default 0) folds in the
// board-group viewport offset (§1.4: pixel = (f + X + x, y)) via the same pure
// math used by the host tests.
static inline bool scrollBitmapPixelLit(const BlobSession& b, uint32_t offset, uint8_t x, uint8_t y) {
    uint32_t srcX = 0;
    if (!group_math::viewportColumnFor(offset, b.bitmapViewportX, x, b.bitmapWidth, srcX))
        return false;
    uint32_t byteIndex = (uint32_t)y * b.bitmapStride + (srcX >> 3);
    return ((b.bitmapBuf[byteIndex] >> (srcX & 7)) & 1U) != 0;
}

static bool scrollBitmapFrameHasAnyLit(const BlobSession& b, uint32_t offset) {
    for (uint8_t y = 0; y < MATRIX_ROWS; ++y) {
        const uint8_t rowLength = ROW_LENGTHS[y];
        const uint8_t xStart = (uint8_t)((22 - rowLength) / 2);
        for (uint8_t lx = 0; lx < rowLength; ++lx) {
            if (scrollBitmapPixelLit(b, offset, (uint8_t)(xStart + lx), y))
                return true;
        }
    }
    return false;
}

static void scrollBitmapBuildFrame(const BlobSession& b, uint32_t offset, uint8_t* outFrame) {
    memset(outFrame, 0, FRAME_BYTES);
    for (uint8_t y = 0; y < MATRIX_ROWS; ++y) {
        const uint8_t rowLength = ROW_LENGTHS[y];
        const uint8_t xStart = (uint8_t)((22 - rowLength) / 2);
        const uint16_t rowOffset = ROW_OFFSETS[y];
        for (uint8_t lx = 0; lx < rowLength; ++lx) {
            if (scrollBitmapPixelLit(b, offset, (uint8_t)(xStart + lx), y)) {
                uint16_t idx = rowOffset + lx;
                outFrame[idx >> 3] |= (uint8_t)(1U << (idx & 7));
            }
        }
    }
}

#if ENABLE_SERIAL_DIAGNOSTICS
// The upload carries no checksum: the integrity check is the received size matching the
// declared size (verified before BLOB_END is processed), reported as size_ok.
static void logBlobEnd(ClientSlot& c, const ScrollSessionSnapshot& pre,
                       const ScrollSessionSnapshot& post, unsigned frames, bool started, bool start) {
    char tl[13];
    const uint32_t declared = c.blob.kind == BlobKind::ScrollBitmap ? c.blob.bitmapTotalBytes
                                                                    : c.blob.totalBytes;
    RLOG_INFO("BLOB",
              "event=end client=%s#%u kind=%s frames=%u append=%d tl=%.12s start=%d started=%d ivl=%u pu=%d->%d ps=%d->%d grp=%d->%d size_ok=%d",
              CL_ARGS(c), blobKindName(c.blob.kind), frames, c.blob.append ? 1 : 0,
              rinaLogToken(tl, sizeof(tl), post.scrollTimelineId), start ? 1 : 0, started ? 1 : 0,
              static_cast<unsigned>(post.scrollIntervalMs), pre.firmwareScrollUserPaused ? 1 : 0,
              post.firmwareScrollUserPaused ? 1 : 0, pre.firmwareScrollSystemPaused ? 1 : 0,
              post.firmwareScrollSystemPaused ? 1 : 0, pre.groupTimed ? 1 : 0, post.groupTimed ? 1 : 0,
              c.blob.expectedOffset == declared ? 1 : 0);
    if (started) {
        char tag[12];
        snprintf(tag, sizeof(tag), "%s#%u", CL_ARGS(c));
        rinaLogNoteOwner(tag);
    }
}
#endif

static void handleBlobEnd(ClientSlot& c, uint8_t seq, const uint8_t* payload, uint16_t len) {
    expireBlobSessions();
    if (c.blob.kind == BlobKind::None) {
        sendErrorReply(c, seq, 400, "no active blob session");
        return;
    }
    if (c.blob.expectedOffset != c.blob.totalBytes) {
        resetBlob(c);
        sendErrorReply(c, seq, 400, "incomplete blob upload");
        return;
    }
    bool start = false;
    if (len > 0) {
        StaticJsonDocument<128> d;
        if (!deserializeJson(d, payload, len))
            start = d["start"] | false;
    }
#if ENABLE_SERIAL_DIAGNOSTICS
    const ScrollSessionSnapshot preBlob = scrollSessionSnapshot();
    const uint32_t blobEndMs0 = millis();
#endif
    if (c.blob.kind == BlobKind::Scroll) {
        // BEGIN and CHUNK only fill a PSRAM staging buffer. Replace publishes
        // that buffer into the live timeline in one locked section. Append
        // still uses BeginAppend + WriteFrames + Commit.
        ScrollUploadResult res;
        if (c.blob.append) {
            c.blob.txn = scrollSessionBeginAppend();
            if (c.blob.framesReceived > 0 &&
                !scrollSessionWriteFrames(c.blob.txn, c.blob.txn.baseIndex,
                                          c.blob.scrollBuf, c.blob.framesReceived)) {
                resetBlob(c);
                sendErrorReply(c, seq, 500, "failed to write scroll frames");
                return;
            }
            res = scrollSessionCommitUpload(c.blob.txn, c.blob.framesReceived,
                                            c.blob.hasExplicitTiming, c.blob.intervalMs, c.blob.uiFps);
            if (!res.valid) {
                resetBlob(c);
                sendErrorReply(c, seq, 409, "scroll upload was superseded");
                return;
            }
        } else {
            ScrollUploadMeta meta;
            meta.timelineId = c.blob.scrollTimelineId.c_str();
            meta.fontId = c.blob.scrollFontId.c_str();
            meta.generatorVersion = c.blob.scrollGeneratorVersion.c_str();
            meta.sourceText = c.blob.scrollSourceText.length()
                                  ? c.blob.scrollSourceText.c_str() : nullptr;
            meta.sourceTextBytes = (uint16_t)c.blob.scrollSourceText.length();
            meta.totalFrames = c.blob.totalFrames;
            meta.uiFps = c.blob.uiFps;
            res = scrollSessionPublishReplace(meta, c.blob.scrollBuf, c.blob.framesReceived,
                                              c.blob.hasExplicitTiming, c.blob.intervalMs, c.blob.uiFps);
            if (!res.valid) {
                resetBlob(c);
                sendErrorReply(c, seq, 500, "failed to write scroll frames");
                return;
            }
        }
        const bool started = start &&
            startFirmwareScroll(c.blob.intervalMs, c.blob.uiFps);
        ScrollSessionSnapshot snap = scrollSessionSnapshot();
        DynamicJsonDocument out(768);
        out["ok"] = true;
        out["frames"] = res.frameCount;
        out["chunkFrames"] = c.blob.framesReceived;
        out["append"] = c.blob.append;
        out["started"] = started;
        out["timelineId"] = res.timelineId;
        out["uploadComplete"] = res.uploadComplete;
        out["frameBytes"] = FRAME_BYTES;
        out["scrollIntervalMs"] = snap.scrollIntervalMs;
        out["uiFps"] = snap.uiFps;
        out["scrollFps"] = snap.uiFps;
        LOG_ONLY(logBlobEnd(c, preBlob, snap, res.frameCount, started, start));
        resetBlob(c);
        sendJsonReply(c, msg::BLOB_END, seq, out);
    } else if (c.blob.kind == BlobKind::ScrollBitmap) {
        if (c.blob.expectedOffset != c.blob.bitmapTotalBytes) {
            resetBlob(c);
            sendErrorReply(c, seq, 400, "incomplete scroll_bitmap upload");
            return;
        }
        if (!runtimeScrollFrameBufferReady()) {
            resetBlob(c);
            sendErrorReply(c, seq, 507, "scroll frame buffer unavailable");
            return;
        }
        const uint16_t frameCount = c.blob.bitmapFrameCount;

        // Rotate so index 0 is the first frame with any lit LED (0 if nothing lit).
        // §1.4: viewport uploads never rotate (every board must show frame f at
        // the same instant; rotating would desync the group), so rotation stays 0.
        uint32_t t0 = micros();
        uint16_t rotation = 0;
        if (!c.blob.bitmapHasViewport) {
            for (uint16_t i = 0; i < frameCount; ++i) {
                if (scrollBitmapFrameHasAnyLit(c.blob, i)) {
                    rotation = i;
                    break;
                }
                if ((i & 0xFF) == 0xFF)
                    vTaskDelay(pdMS_TO_TICKS(1));
            }
        }

        // Expand every frame into a staging buffer BEFORE touching the live
        // timeline. Expansion is deterministic bit math over c.blob.bitmapBuf.
        // scrollSessionPublishReplace() copies that buffer and flips count and
        // meta together; a rejected publish leaves the old timeline alone.
        // Free the staging buffer only after publish returns.
        const size_t stagingBytes = (size_t)frameCount * FRAME_BYTES;
        uint8_t* stagingBuf = static_cast<uint8_t*>(heap_caps_malloc(stagingBytes, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
        if (!stagingBuf)
            stagingBuf = static_cast<uint8_t*>(malloc(stagingBytes));
        if (!stagingBuf) {
            resetBlob(c);
            sendErrorReply(c, seq, 507, "insufficient memory for scroll_bitmap expansion");
            return;
        }
        uint16_t framesSinceYield = 0;
        for (uint16_t i = 0; i < frameCount; ++i) {
            uint32_t srcOffset = (uint32_t)(i + rotation) % frameCount;
            scrollBitmapBuildFrame(c.blob, srcOffset, stagingBuf + (size_t)i * FRAME_BYTES);
            // Yield roughly every 256 frames so a large expansion never starves loop().
            if (++framesSinceYield >= 256) {
                framesSinceYield = 0;
                vTaskDelay(pdMS_TO_TICKS(1));
            }
        }
        uint32_t dt = micros() - t0;
        RLOG_DEBUG("BLOB", "event=bitmap_expand client=%s#%u frames=%u width=%u rotation=%u durationUs=%lu",
                  CL_ARGS(c), (unsigned)frameCount, (unsigned)c.blob.bitmapWidth, (unsigned)rotation, (unsigned long)dt);

        ScrollUploadMeta meta;
        meta.timelineId = c.blob.bitmapTimelineId.c_str();
        meta.fontId = c.blob.bitmapFontId.c_str();
        meta.generatorVersion = c.blob.bitmapGeneratorVersion.c_str();
        meta.sourceText = c.blob.bitmapSourceText.length() ? c.blob.bitmapSourceText.c_str() : nullptr;
        meta.sourceTextBytes = (uint16_t)c.blob.bitmapSourceText.length();
        meta.totalFrames = frameCount;
        meta.uiFps = c.blob.uiFps;
        ScrollUploadResult res = scrollSessionPublishReplace(meta, stagingBuf, frameCount,
                                                              c.blob.hasExplicitTiming, c.blob.intervalMs, c.blob.uiFps);
        heap_caps_free(stagingBuf);
        if (!res.valid) {
            resetBlob(c);
            sendErrorReply(c, seq, 500, "failed to write scroll frames");
            return;
        }
        uint16_t written = frameCount;
        const bool started = start &&
            startFirmwareScroll(c.blob.intervalMs, c.blob.uiFps);
        ScrollSessionSnapshot snap = scrollSessionSnapshot();
        DynamicJsonDocument out(768);
        out["ok"] = true;
        out["frames"] = res.frameCount;
        out["chunkFrames"] = written;
        out["append"] = false;
        out["started"] = started;
        out["timelineId"] = res.timelineId;
        out["uploadComplete"] = res.uploadComplete;
        out["frameBytes"] = FRAME_BYTES;
        out["scrollIntervalMs"] = snap.scrollIntervalMs;
        out["uiFps"] = snap.uiFps;
        out["scrollFps"] = snap.uiFps;
        out["width"] = c.blob.bitmapWidth;
        out["rotation"] = rotation;
        if (c.blob.bitmapHasViewport) {
            out["viewportX"] = c.blob.bitmapViewportX;
            out["virtualWidth"] = c.blob.bitmapVirtualWidth;
        }
        LOG_ONLY(logBlobEnd(c, preBlob, snap, res.frameCount, started, start));
        resetBlob(c);
        sendJsonReply(c, msg::BLOB_END, seq, out);
    } else {
        if (c.blob.facesConditional && (c.blob.facesExpectedGen != savedFacesGeneration() ||
            c.blob.facesExpectedBootId != boardBootId())) {
            resetBlob(c);
            sendErrorReply(c, seq, 409, "saved faces changed during upload");
            return;
        }
        PsramJsonDocument d(savedFacesJsonCapacityFor(c.blob.expectedOffset));
        DeserializationError e = deserializeJson(d, c.blob.facesBuf, c.blob.expectedOffset, DeserializationOption::NestingLimit(32));
        if (e) {
            resetBlob(c);
            sendErrorReply(c, seq, 400, String("invalid JSON: ") + e.c_str());
            return;
        }
        JsonVariant doc = d["document"];
        if (doc.isNull())
            doc = d.as<JsonVariant>();
        String err;
        if (!validateSavedFaces(doc, err)) {
            resetBlob(c);
            sendErrorReply(c, seq, 400, err);
            return;
        }
        size_t written = writeSavedFaces(doc, err);
        if (written == 0) {
            resetBlob(c);
            sendErrorReply(c, seq, 500, err);
            return;
        }
        DynamicJsonDocument out(384);
        out["ok"] = true;
        out["v"] = runtimeStateVersion();
        out["path"] = SAVED_FACES_PATH;
        out["bytes"] = written;
        RLOG_INFO("BLOB", "event=end client=%s#%u kind=faces bytes=%u conditional=%d dur_ms=%lu",
                  CL_ARGS(c), static_cast<unsigned>(written), c.blob.facesConditional ? 1 : 0,
                  (unsigned long)(millis() - blobEndMs0));
        resetBlob(c);
        sendJsonReply(c, msg::BLOB_END, seq, out);
    }
}

static void handleBlobAbort(ClientSlot& c, uint8_t seq) {
    if (c.blob.kind != BlobKind::None)
        RLOG_INFO("BLOB", "event=abort client=%s#%u kind=%s at=%lu/%lu was_owner=%d reason=client", CL_ARGS(c),
                  blobKindName(c.blob.kind), (unsigned long)c.blob.expectedOffset,
                  (unsigned long)c.blob.totalBytes,
                  g_activeScrollBlobSlot == static_cast<int>(&c - g_clients) ? 1 : 0);
    resetBlob(c);
    DynamicJsonDocument out(64);
    out["ok"] = true;
    sendJsonReply(c, msg::BLOB_ABORT, seq, out);
}

// A shared immutable projection is bounded to one document, independent of client
// count. Only the Core-0 dispatcher owns it. Pages never touch flash or the live
// framebuffer; mutations invalidate it through savedFacesGeneration().
static char* g_facesReadSnapshot = nullptr;
static size_t g_facesReadSnapshotBytes = 0;
static uint32_t g_facesReadSnapshotGen = 0;

static bool prepareFacesReadSnapshot(String& error) {
    const uint32_t generation = savedFacesGeneration();
    if (g_facesReadSnapshot && g_facesReadSnapshotGen == generation)
        return true;
    // An old generation cannot serve any new request; free before allocating
    // to keep peak snapshot memory independent of how many clients reconnect.
    free(g_facesReadSnapshot);
    g_facesReadSnapshot = nullptr;
    g_facesReadSnapshotBytes = 0;
    char* fileBytes = nullptr;
    size_t fileSize = 0;
    if (!readBufferFromFileLocked(SAVED_FACES_PATH, fileBytes, fileSize)) {
        error = "saved faces file unavailable";
        return false;
    }
    PsramJsonDocument doc(savedFacesJsonCapacityFor(fileSize) + 16384);
    const auto parsed = deserializeJson(doc, static_cast<const char*>(fileBytes), fileSize,
                                       DeserializationOption::NestingLimit(32));
    free(fileBytes);
    if (parsed || !expandSavedFacesDocument(doc.as<JsonVariant>(), error) || doc.overflowed()) {
        if (error.isEmpty()) error = "failed to expand saved faces";
        return false;
    }
    const size_t bytes = measureJson(doc);
    if (bytes > MAX_FACES_DOCUMENT_BYTES) {
        error = "expanded saved faces exceed size limit";
        return false;
    }
    // Bulk data must not consume the internal heap reserved for radio/RMT.
    char* snapshot = static_cast<char*>(heap_caps_malloc(bytes + 1, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
    if (!snapshot) {
        error = "insufficient PSRAM for saved faces snapshot";
        return false;
    }
    if (serializeJson(doc, snapshot, bytes + 1) != bytes) {
        free(snapshot);
        error = "incomplete saved faces snapshot";
        return false;
    }
    g_facesReadSnapshot = snapshot;
    g_facesReadSnapshotBytes = bytes;
    g_facesReadSnapshotGen = generation;
    return true;
}

// Legacy payload remains [gen:4 LE][expanded file bytes]. A write between
// pages returns 409; all clients share the same stable generation snapshot.
static void handleGetFaces(ClientSlot& c, uint8_t seq, const uint8_t* payload, uint16_t len) {
    uint32_t offset = 0;
    bool haveGen = false;
    uint32_t reqGen = 0;
    bool ifUnchanged = false;
    String requestBootId;
    if (len > 0) {
        StaticJsonDocument<384> d;
        if (deserializeJson(d, payload, len) ||
            (!d["offset"].isNull() && !d["offset"].is<uint32_t>()) ||
            (!d["gen"].isNull() && !d["gen"].is<uint32_t>())) {
            sendErrorReply(c, seq, 400, "invalid faces read cursor");
            return;
        }
        offset = d["offset"] | 0U;
        haveGen = !d["gen"].isNull();
        reqGen = d["gen"] | 0U;
        ifUnchanged = d["ifUnchanged"] | false;
        requestBootId = d["bootId"] | "";
    }
    if (!runtimeFsMounted()) {
        sendErrorReply(c, seq, 503, "LittleFS is not mounted");
        return;
    }
    const uint32_t curGen = savedFacesGeneration();
    if (haveGen && reqGen != curGen) {
        sendErrorReply(c, seq, 409, "saved_faces.json changed mid-transfer");
        return;
    }
    if (ifUnchanged && offset == 0 && haveGen && requestBootId == boardBootId()) {
        RLOG_INFO("FACE", "event=get_faces client=%s#%u gen=%lu if_unchanged=1 hit=1 count=%u", CL_ARGS(c),
                  static_cast<unsigned long>(curGen), static_cast<unsigned>(runtimeAutoFaceCount()));
        const uint8_t unchanged[4] = {static_cast<uint8_t>(curGen), static_cast<uint8_t>(curGen >> 8),
                                      static_cast<uint8_t>(curGen >> 16), static_cast<uint8_t>(curGen >> 24)};
        sendFrame(c, static_cast<uint8_t>(msg::GET_FACES | 0x80), seq, 0, unchanged, sizeof(unchanged));
        return;
    }
    String error;
    if (!prepareFacesReadSnapshot(error)) {
        sendErrorReply(c, seq, 503, error);
        return;
    }
    const size_t total = g_facesReadSnapshotBytes;
    if (offset > total) offset = static_cast<uint32_t>(total);
    uint16_t chunkMax = c.transport->preferredChunkBytes(ClientId{static_cast<uint8_t>(&c - g_clients)});
    if (chunkMax == 0 || chunkMax > MAX_PAYLOAD_BYTES) chunkMax = 2048;
    if (chunkMax < 5) chunkMax = 5;
    static uint8_t buf[MAX_PAYLOAD_BYTES];
    buf[0] = static_cast<uint8_t>(curGen);
    buf[1] = static_cast<uint8_t>(curGen >> 8);
    buf[2] = static_cast<uint8_t>(curGen >> 16);
    buf[3] = static_cast<uint8_t>(curGen >> 24);
    size_t n = total - offset;
    const size_t cap = static_cast<size_t>(chunkMax) - 4;
    if (n > cap) n = cap;
    memcpy(buf + 4, g_facesReadSnapshot + offset, n);
    // One summary per transfer: the first page carries the whole size and page count.
    if (offset == 0)
        RLOG_INFO("FACE", "event=get_faces client=%s#%u gen=%lu if_unchanged=%d hit=0 count=%u bytes=%u pages=%u",
                  CL_ARGS(c), static_cast<unsigned long>(curGen), ifUnchanged ? 1 : 0,
                  static_cast<unsigned>(runtimeAutoFaceCount()), static_cast<unsigned>(total),
                  static_cast<unsigned>(cap ? (total + cap - 1) / cap : 1));
    sendFrame(c, static_cast<uint8_t>(msg::GET_FACES | 0x80), seq,
              offset + n < total ? FLAG_MORE : 0, buf, static_cast<uint16_t>(n + 4));
}

// --- Top-level dispatch ----------------------------------------------------------------
static void dispatch(ClientSlot& c, uint8_t type, uint8_t seq, uint8_t /*flags*/,
                      const uint8_t* payload, uint16_t len) {
#if ENABLE_SERIAL_DIAGNOSTICS
    g_req.active = true;
    g_req.replied = false;
    g_req.errored = false;
    g_req.type = type;
    g_req.seq = seq;
    strlcpy(g_req.cmd, "-", sizeof(g_req.cmd));
    g_req.startUs = static_cast<uint64_t>(esp_timer_get_time());
    // A pending slider result is flushed before any handler can log. CMD handlers do it
    // per command (flushSliderResultBefore), pure polling reads do not log INFO.
    if (type != msg::CMD && type != msg::GET_STATUS && type != msg::GET_POWER &&
        type != msg::GET_SCROLL_META && type != msg::GET_PREVIEW_SYNC && type != msg::PING &&
        type != msg::GET_FRAME)
        flushSliderResult(true);
    else
        flushSliderResult();
    char tnBuf[8];
    const char* tnm = msgTypeName(type);
    if (!tnm) {
        snprintf(tnBuf, sizeof(tnBuf), "0x%02x", (unsigned)type);
        tnm = tnBuf;
    }
    RinaLogOriginScope typeOrigin("%s#%u:%.24s", CL_ARGS(c), tnm);
#endif
    switch (type) {
    case msg::CMD: handleCmd(c, seq, payload, len); break;
    case msg::GET_STATUS: handleGetStatus(c, seq, payload, len); break;
    case msg::GET_POWER: handleGetPower(c, seq); break;
    case msg::GET_SCROLL_META: handleGetScrollMeta(c, seq); break;
    case msg::GET_PREVIEW_SYNC: handleGetPreviewSync(c, seq); break;
    case msg::PING: handlePing(c, seq); break;
    case msg::SET_FRAME: handleSetFrame(c, seq, payload, len); break;
    case msg::GET_FRAME: handleGetFrame(c, seq); break;
    case msg::BLOB_BEGIN: handleBlobBegin(c, seq, payload, len); break;
    case msg::BLOB_CHUNK: handleBlobChunk(c, seq, payload, len); break;
    case msg::BLOB_END: handleBlobEnd(c, seq, payload, len); break;
    case msg::BLOB_ABORT: handleBlobAbort(c, seq); break;
    case msg::GET_FACES: handleGetFaces(c, seq, payload, len); break;
    default:
        sendErrorReply(c, seq, 400, String("unknown message type: ") + String(type));
        break;
    }
#if ENABLE_SERIAL_DIAGNOSTICS
    if (type == msg::CMD) {
        if (!g_req.replied)
            RLOG_WARN("PROTO", "event=cmd client=%s#%u seq=%u cmd=%.24s res=noreply us=%lu", CL_ARGS(c),
                      (unsigned)seq, g_req.cmd, reqElapsedUs());
    } else if (!g_req.errored) {
        RLOG_TRACE("PROTO", "event=reply client=%s#%u type=%s seq=%u res=ok us=%lu", CL_ARGS(c), tnm,
                   (unsigned)seq, reqElapsedUs());
    }
    g_req.active = false;
#endif
}

// --- Registry (transport.h contract) ---------------------------------------------------
// See the contract comment in transport.h. transportRegisterClient/
// transportUnregisterClient may run on any task (notably the NimBLE host task) and
// only ever touch used/transport/carrier/connectPending/disconnectPending, all
// under g_registryMux. Everything else (blob teardown, sub resets, freeing
// buffers) happens exclusively in finalizePendingRegistryChanges(), called once at
// the very start of serviceProtocol() on the loop task.
namespace rinalink {

bool transportRegisterClient(ITransport* transport, Carrier carrier, ClientId* outId) {
    bool claimed = false;
    uint8_t claimedSlot = 0;
    portENTER_CRITICAL(&g_registryMux);
    for (uint8_t i = 0; i < MAX_CLIENTS; i++) {
        ClientSlot& c = g_clients[i];
        if (c.used || c.connectPending)
            continue;
        // Item 14: refuse the connection if this slot never got a usable inbound
        // buffer (allocated once, eagerly, in protocolBegin()) rather than trying
        // to allocate here off the loop task.
        if (!c.inbound)
            continue;
        c.used = true;
        c.transport = transport;
        c.carrier = carrier;
        c.disconnectPending = false;
        c.connectPending = true; // finalized (subs reset etc.) on the loop task
        c.disconnectWhy = nullptr;
        c.logConnId = ++g_connSerial;
        c.connectedAtMs = millis();
        c.logSkipBytes = 0;
        c.logSkipTotal = 0;
        c.logSkipLastMs = 0;
        claimed = true;
        claimedSlot = i;
        break;
    }
    unsigned usedSlots = 0;
    for (uint8_t i = 0; i < MAX_CLIENTS; i++)
        usedSlots += g_clients[i].used ? 1U : 0U;
    const uint32_t connId = claimed ? g_clients[claimedSlot].logConnId : 0;
    portEXIT_CRITICAL(&g_registryMux);
    if (!claimed) {
        RLOG_WARN("PROTO", "event=client_reject carrier=%s reason=no_slot clients=%u", carrierName(carrier),
                  usedSlots);
        return false;
    }
    if (outId)
        *outId = ClientId{claimedSlot};
    RLOG_INFO("PROTO", "event=client_connect client=%s#%u conn=%lu clients=%u", carrierName(carrier),
              (unsigned)claimedSlot, (unsigned long)connId, usedSlots);
    return true;
}

void transportNoteDisconnectReason(ClientId id, const char* why) {
#if ENABLE_SERIAL_DIAGNOSTICS
    if (id.slot >= MAX_CLIENTS)
        return;
    ClientSlot& c = g_clients[id.slot];
    portENTER_CRITICAL(&g_registryMux);
    if (c.used && !c.disconnectWhy)
        c.disconnectWhy = why;
    portEXIT_CRITICAL(&g_registryMux);
#else
    (void)id;
    (void)why;
#endif
}

void transportUnregisterClient(ClientId id) {
    if (id.slot >= MAX_CLIENTS)
        return;
    ClientSlot& c = g_clients[id.slot];
    portENTER_CRITICAL(&g_registryMux);
    if (c.used)
        c.disconnectPending = true;
    portEXIT_CRITICAL(&g_registryMux);
}

size_t transportPushInbound(ClientId id, const uint8_t* data, size_t len) {
    if (id.slot >= MAX_CLIENTS)
        return 0;
    ClientSlot& c = g_clients[id.slot];
    portENTER_CRITICAL(&g_registryMux);
    if (!c.used || c.disconnectPending || !c.inbound) {
        portEXIT_CRITICAL(&g_registryMux);
        return 0;
    }
    portENTER_CRITICAL(&c.mux);
    size_t room = INBOUND_BUFFER_BYTES - c.inboundLen;
    size_t take = len > room ? room : len;
    if (take > 0) {
        memcpy(c.inbound + c.inboundLen, data, take);
        c.inboundLen += take;
    }
    portEXIT_CRITICAL(&c.mux);
    portEXIT_CRITICAL(&g_registryMux);
    if (take < len) {
        RLOG_WARN("PROTO", "event=inbound_overflow client=%s#%u dropped=%u", carrierName(c.carrier),
                  (unsigned)id.slot, (unsigned)(len - take));
    }
    return take;
}

size_t transportInboundFree(ClientId id) {
    if (id.slot >= MAX_CLIENTS)
        return 0;
    ClientSlot& c = g_clients[id.slot];
    portENTER_CRITICAL(&g_registryMux);
    if (!c.used || c.disconnectPending || !c.inbound) {
        portEXIT_CRITICAL(&g_registryMux);
        return 0;
    }
    portENTER_CRITICAL(&c.mux);
    size_t freeBytes = INBOUND_BUFFER_BYTES - c.inboundLen;
    portEXIT_CRITICAL(&c.mux);
    portEXIT_CRITICAL(&g_registryMux);
    return freeBytes;
}

void transportMarkResyncNeeded(ClientId id) {
    if (id.slot >= MAX_CLIENTS)
        return;
    ClientSlot& c = g_clients[id.slot];
    portENTER_CRITICAL(&g_registryMux);
    if (!c.used || c.disconnectPending) {
        portEXIT_CRITICAL(&g_registryMux);
        return;
    }
    portENTER_CRITICAL(&c.mux);
    c.inboundLen = 0;
    c.oversizedBytesRemaining = 0;
    c.resyncNeeded = true;
    portEXIT_CRITICAL(&c.mux);
    portEXIT_CRITICAL(&g_registryMux);
}

size_t transportFrame(uint8_t* out, uint8_t type, uint8_t seq, uint8_t flags,
                      const uint8_t* payload, uint16_t payloadLen) {
    out[0] = FRAME_MAGIC;
    out[1] = type;
    out[2] = seq;
    out[3] = flags;
    out[4] = (uint8_t)(payloadLen & 0xFF);
    out[5] = (uint8_t)((payloadLen >> 8) & 0xFF);
    if (payloadLen && payload)
        memcpy(out + FRAME_HEADER_BYTES, payload, payloadLen);
    return FRAME_HEADER_BYTES + payloadLen;
}

} // namespace rinalink

// --- Per-client inbound processing ------------------------------------------------------
// Caps frames dispatched per client per serviceProtocol() pass (item 7) so one
// chatty client cannot starve the others sharing the loop() budget. Remaining
// complete frames retain their buffer space until the next pass.
constexpr uint8_t MAX_FRAMES_PER_CLIENT_PASS = 8;

#if ENABLE_SERIAL_DIAGNOSTICS
// Bytes that popInboundFrame() discarded because they were not a frame header (garbage or a
// desynchronised stream). Reported at most once a second per client with the accumulated count.
static void reportInboundSkip(ClientSlot& c, size_t newlySkipped) {
    c.logSkipBytes += static_cast<uint32_t>(newlySkipped);
    c.logSkipTotal += static_cast<uint32_t>(newlySkipped);
    if (c.logSkipBytes == 0 || !rinaLogRateReady(c.logSkipLastMs, 1000))
        return;
    RLOG_WARN("PROTO", "event=inbound_skip client=%s#%u bytes=%lu total=%lu", CL_ARGS(c),
              static_cast<unsigned long>(c.logSkipBytes), static_cast<unsigned long>(c.logSkipTotal));
    c.logSkipBytes = 0;
}
#endif

static void processClientInbound(ClientSlot& c) {
    static uint8_t frame[FRAME_HEADER_BYTES + MAX_PAYLOAD_BYTES];
    for (uint8_t dispatched = 0; dispatched < MAX_FRAMES_PER_CLIENT_PASS; ++dispatched) {
        portENTER_CRITICAL(&g_registryMux);
        const bool active = c.used && !c.disconnectPending;
        portEXIT_CRITICAL(&g_registryMux);
        if (!active)
            return;

        portENTER_CRITICAL(&c.mux);
        const bool needsResync = c.resyncNeeded;
        c.resyncNeeded = false;
        const rinalink::InboundFrameResult popped = rinalink::popInboundFrame(
            c.inbound, c.inboundLen, frame, c.oversizedBytesRemaining);
        portEXIT_CRITICAL(&c.mux);
#if ENABLE_SERIAL_DIAGNOSTICS
        if (popped.skippedBytes > 0)
            reportInboundSkip(c, popped.skippedBytes);
#endif
        if (needsResync) {
            RLOG_WARN("PROTO", "event=inbound_resync client=%s#%u", CL_ARGS(c));
            sendErrorReply(c, 0, 413, "inbound overflow");
        }
        if (popped.oversized) {
            sendErrorReply(c, popped.rejectedSeq, 413, "frame payload too large");
            uint8_t slot = static_cast<uint8_t>(&c - g_clients);
            RLOG_WARN("PROTO", "event=oversized_frame_disconnect client=%s#%u seq=%u", CL_ARGS(c),
                      (unsigned)popped.rejectedSeq);
            rinalink::transportNoteDisconnectReason(ClientId{slot}, "oversized_frame");
            rinalink::transportUnregisterClient(ClientId{slot});
            return;
        }
        if (popped.frameBytes == 0 || !clientActive(c))
            return;
        dispatch(c, frame[1], frame[2], frame[3], frame + FRAME_HEADER_BYTES,
                 static_cast<uint16_t>(popped.frameBytes - FRAME_HEADER_BYTES));
    }
}

// --- Event fan-out (§3.5) ---------------------------------------------------------------
static void serviceProtocolEvents() {
    uint32_t now = millis();
    bool wifiChanged = wifiManagerStateChanged();
    bool wifiScanReady = wifiManagerScanResultReady();
    if (wifiChanged) {
        for (auto& client : g_clients) {
            if (clientActive(client))
                client.wifiEventPending = true;
        }
    }
    if (wifiScanReady) {
        // Sent once to each requester, or to every connected client if all
        // requesters have since disconnected (§3.5). A failed scan completes
        // here too (empty list), so requesters are always released.
        g_wifiScanResultDelivered = false;
        bool anyRequester = false;
        for (uint8_t i = 0; i < MAX_CLIENTS; i++) {
            if (!g_wifiScanRequester[i])
                continue;
            if (clientActive(g_clients[i])) {
                g_clients[i].wifiScanEventPending = true;
                anyRequester = true;
            } else {
                g_wifiScanRequester[i] = false;
            }
        }
        if (!anyRequester) {
            for (auto& client : g_clients) {
                if (clientActive(client))
                    client.wifiScanEventPending = true;
            }
        }
    }

    // Drain the EV_LOG ring (item 9): copy out under the lock, then fan out to
    // subscribed clients without holding it.
    if (g_logRing) {
        static LogRingEntry local[LOG_RING_CAP]; // loop-task only; avoid ~2.8 KB of stack
        uint8_t count;
        portENTER_CRITICAL(&g_logRingMux);
        count = g_logCount;
        uint8_t start = (uint8_t)((g_logHead + LOG_RING_CAP - count) % LOG_RING_CAP);
        for (uint8_t i = 0; i < count; i++)
            local[i] = g_logRing[(start + i) % LOG_RING_CAP];
        g_logCount = 0;
        portEXIT_CRITICAL(&g_logRingMux);
        for (uint8_t i = 0; i < count; i++) {
            char lvl[2] = {local[i].level ? local[i].level : 'I', 0};
            for (uint8_t ci = 0; ci < MAX_CLIENTS; ci++) {
                ClientSlot& lc = g_clients[ci];
                if (!clientActive(lc) || !lc.subLog)
                    continue;
                DynamicJsonDocument d(256);
                d["level"] = lvl;
                d["tag"] = local[i].tag;
                d["msg"] = local[i].msg;
                sendEvent(lc, msg::EV_LOG, d);
            }
        }
    }

    // A dropped send (back-pressure) is retried for that client only; clients
    // that already received the result never get it again.
    bool wifiScanOwed = false;
    for (auto& client : g_clients)
        wifiScanOwed = wifiScanOwed || (clientActive(client) && client.wifiScanEventPending);
    if (wifiScanOwed) {
        DynamicJsonDocument out(2560);
        out["ok"] = true;
        JsonArray arr = out.createNestedArray("networks");
        wifiManagerGetScanJson(arr);
        for (uint8_t i = 0; i < MAX_CLIENTS; i++) {
            ClientSlot& sc = g_clients[i];
            if (!clientActive(sc) || !sc.wifiScanEventPending)
                continue;
            if (sendEvent(sc, msg::EV_WIFI_SCAN, out)) {
                sc.wifiScanEventPending = false;
                g_wifiScanRequester[i] = false;
                g_wifiScanResultDelivered = true;
            }
        }
    }

    for (uint8_t i = 0; i < MAX_CLIENTS; i++) {
        ClientSlot& c = g_clients[i];
        if (!clientActive(c))
            continue;

        if (c.subPreview) {
            LedPresentedSample s = readLedPresentedSample();
            uint32_t minGapMs = (c.carrier == Carrier::Ble) ? 250 : 100; // 4 Hz / 10 Hz
            if ((!c.havePreviewSeq || s.presentedSeq != c.lastPreviewSeq) &&
                millisElapsed(now, c.lastPreviewSentMs, minGapMs)) {
                DynamicJsonDocument d(1280);
                buildPreviewSyncJson(d);
                if (sendEvent(c, msg::EV_PREVIEW_SYNC, d)) {
                    c.lastPreviewSeq = s.presentedSeq;
                    c.havePreviewSeq = true;
                    c.lastPreviewSentMs = now;
                }
            }
        }

        if (c.subStatus) {
            uint32_t v = runtimeStateVersion();
            if ((!c.haveStatusVersion || v != c.lastStatusVersion) && millisElapsed(now, c.lastStatusSentMs, 200)) {
                PsramJsonDocument d(statusJsonCapacity(true));
                buildStatusJson(d, true);
                if (sendEvent(c, msg::EV_STATUS, d)) {
                    c.lastStatusVersion = v;
                    c.haveStatusVersion = true;
                    c.lastStatusSentMs = now;
                }
            }
        }

        if (c.subPower) {
            PowerStatus ps = readPowerStatusSnapshot();
            bool chargingFlipped = c.haveChargingSent && ps.charging != c.lastChargingSent;
            if (chargingFlipped || millisElapsed(now, c.lastPowerSentMs, 1000)) {
                DynamicJsonDocument d(1024);
                d["ok"] = true;
                addPower(d.createNestedObject("power"));
                if (sendEvent(c, msg::EV_POWER, d)) {
                    c.lastPowerSentMs = now;
                    c.lastChargingSent = ps.charging;
                    c.haveChargingSent = true;
                }
            }
        }

        if (c.wifiEventPending) {
            DynamicJsonDocument d(768);
            wifiManagerGetStatusJson(d.to<JsonObject>());
            if (sendEvent(c, msg::EV_WIFI, d))
                c.wifiEventPending = false;
        }
    }
}

void protocolBegin() {
    for (auto& requested : g_wifiScanRequester)
        requested = false;
    g_wifiScanResultDelivered = false;
    for (auto& c : g_clients)
        c = ClientSlot{};
    // Item 14: pre-allocate every slot's inbound buffer eagerly here (loop task,
    // before any carrier starts) so transportRegisterClient() (which may run on
    // the NimBLE host task) never has to allocate off the loop task.
    for (auto& c : g_clients) {
        c.inbound = static_cast<uint8_t*>(heap_caps_malloc(INBOUND_BUFFER_BYTES, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
        if (!c.inbound)
            c.inbound = static_cast<uint8_t*>(malloc(INBOUND_BUFFER_BYTES));
    }
    if (!g_logRing) {
        g_logRing = static_cast<LogRingEntry*>(
            heap_caps_malloc(sizeof(LogRingEntry) * LOG_RING_CAP, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
        if (!g_logRing)
            g_logRing = static_cast<LogRingEntry*>(malloc(sizeof(LogRingEntry) * LOG_RING_CAP));
        if (g_logRing)
            memset(g_logRing, 0, sizeof(LogRingEntry) * LOG_RING_CAP);
    }
    g_logHead = 0;
    g_logCount = 0;
    rinaLogSetSink(protocolLogSink);
}


// Loop-task half of the registry contract (transport.h). Consumes the
// connectPending/disconnectPending flags set by carriers on any task and performs
// all per-slot (re)initialisation and teardown here, so no protocol-owned state is
// ever touched off the loop task. Must be the first thing serviceProtocol() does.
static void resetSlotSessionState(ClientSlot& c, bool clearInbound = true) {
    resetBlob(c);
    if (clearInbound) {
        portENTER_CRITICAL(&c.mux);
        c.inboundLen = 0;
        c.resyncNeeded = false;
        c.oversizedBytesRemaining = 0;
        portEXIT_CRITICAL(&c.mux);
    }
    c.subPreview = true;
    c.subStatus = true;
    c.subPower = true;
    c.subLog = false;
    c.havePreviewSeq = false;
    c.lastPreviewSeq = 0;
    c.lastPreviewSentMs = 0;
    c.haveStatusVersion = false;
    c.lastStatusVersion = 0;
    c.lastStatusSentMs = 0;
    c.lastPowerSentMs = 0;
    c.haveChargingSent = false;
    c.lastChargingSent = false;
    c.wifiEventPending = false;
    const bool wifiScanOwed = c.wifiScanEventPending;
    c.wifiScanEventPending = false;
    const bool wasScanRequester = g_wifiScanRequester[&c - g_clients];
    g_wifiScanRequester[&c - g_clients] = false;
    if (wasScanRequester) {
        bool otherRequester = false;
        for (bool requested : g_wifiScanRequester)
            otherRequester = otherRequester || requested;
        // The last requester left before the finished scan result reached
        // anyone: hand it to the clients that are still connected.
        if (wifiScanOwed && !otherRequester && !g_wifiScanResultDelivered) {
            for (auto& other : g_clients) {
                if (&other != &c && clientActive(other))
                    other.wifiScanEventPending = true;
            }
        }
    }
}

static void finalizePendingRegistryChanges() {
    for (uint8_t i = 0; i < MAX_CLIENTS; i++) {
        ClientSlot& c = g_clients[i];
        bool doConnect = false;
        bool doDisconnect = false;
        portENTER_CRITICAL(&g_registryMux);
        if (c.used) {
            if (c.disconnectPending) {
                doDisconnect = true;
            } else if (c.connectPending) {
                doConnect = true;
                c.connectPending = false;
            }
        }
        portEXIT_CRITICAL(&g_registryMux);

        if (doDisconnect) {
            Carrier carrier = c.carrier;
#if ENABLE_SERIAL_DIAGNOSTICS
            {
                RinaLogOriginScope dcOrigin("disconnect:%s#%u", carrierName(carrier), (unsigned)i);
                if (g_frameStream.slot == static_cast<int8_t>(i))
                    logStreamStop("disconnect", rinaLogOrigin());
                if (c.blob.kind != BlobKind::None)
                    RLOG_INFO("BLOB", "event=abort client=%s#%u kind=%s at=%lu/%lu was_owner=%d reason=disconnect",
                              carrierName(carrier), (unsigned)i, blobKindName(c.blob.kind),
                              (unsigned long)c.blob.expectedOffset, (unsigned long)c.blob.totalBytes,
                              g_activeScrollBlobSlot == static_cast<int>(i) ? 1 : 0);
                if (c.logSkipBytes) {
                    c.logSkipLastMs = 0; // report what is still pending before the client is gone
                    reportInboundSkip(c, 0);
                }
                unsigned others = 0;
                for (uint8_t k = 0; k < MAX_CLIENTS; k++)
                    others += (k != i && g_clients[k].used) ? 1U : 0U;
                RLOG_INFO("PROTO",
                          "event=client_disconnect client=%s#%u conn=%lu reason=%s dur_ms=%lu scroll_owner=%d scan_req=%d clients=%u",
                          carrierName(carrier), (unsigned)i, (unsigned long)c.logConnId,
                          c.disconnectWhy ? c.disconnectWhy : "unknown",
                          (unsigned long)(millis() - c.connectedAtMs),
                          g_activeScrollBlobSlot == static_cast<int>(i) ? 1 : 0,
                          g_wifiScanRequester[i] ? 1 : 0, others);
            }
#endif
            // Keep the slot claimed until the carrier clears its old mapping.
            // A BLE connect callback can run during disconnect(); it must not
            // reuse this slot before the old teardown has finished targeting it.
            ITransport* transport = c.transport;
            // A hint left lit by a client that is gone would never be cleared.
            clearHintLedOwnedBy(static_cast<uint8_t>(i));
            resetSlotSessionState(c);
            if (transport)
                transport->disconnect(ClientId{i});
            portENTER_CRITICAL(&g_registryMux);
            c.transport = nullptr;
            c.carrier = Carrier::None;
            c.connectPending = false;
            c.disconnectPending = false;
            c.used = false;
            portEXIT_CRITICAL(&g_registryMux);
        } else if (doConnect) {
            // The peer can send between onConnect and this loop pass. Those
            // bytes belong to the new session, not to the prior occupant.
            resetSlotSessionState(c, false);
        }
    }
}

void serviceProtocol() {
    finalizePendingRegistryChanges();
    // The hint LED is only meaningful while the control output is on screen;
    // if a face/text/etc. output has taken over, drop it. Loop task only.
    if (runtimeState().outputMode != "control")
        clearHintLed();
    expireBlobSessions();
#if ENABLE_SERIAL_DIAGNOSTICS
    flushSliderResult();
#endif
#if ENABLE_SERIAL_DIAGNOSTICS
    if (g_frameStream.slot >= 0) {
        if (runtimeState().outputMode != g_frameStream.kind)
            logStreamStop("takeover");
        else if (millis() - g_frameStream.lastMs > 2000)
            logStreamStop("idle");
    }
#endif
    if (g_rebootPending && millisReached(millis(), g_rebootAtMs)) {
        RLOG_WARN("PROTO", "event=reboot_now");
        ESP.restart();
    }
    for (uint8_t i = 0; i < MAX_CLIENTS; i++) {
        if (clientActive(g_clients[i]))
            processClientInbound(g_clients[i]);
#if ENABLE_SERIAL_DIAGNOSTICS
        if (g_clients[i].logSkipBytes)
            reportInboundSkip(g_clients[i], 0);
#endif
    }
    serviceProtocolEvents();
}

// Logging-only accessor for `log state`. Loop task.
void protocolDescribeLinks(char* buf, size_t n, char* stream, size_t sn, unsigned& fps,
                           unsigned long& conns) {
    size_t o = 0;
    if (n) buf[0] = 0;
    for (uint8_t i = 0; i < MAX_CLIENTS; i++) {
        if (!g_clients[i].used || o + 10 >= n) continue;
        o += snprintf(buf + o, n - o, "%s%s#%u", o ? "," : "", carrierName(g_clients[i].carrier),
                      static_cast<unsigned>(i));
    }
    if (o == 0 && n) snprintf(buf, n, "-");
    if (sn) {
        if (g_frameStream.slot >= 0)
            snprintf(stream, sn, "%s#%d", carrierName(g_clients[g_frameStream.slot].carrier),
                     static_cast<int>(g_frameStream.slot));
        else
            snprintf(stream, sn, "-");
    }
    fps = g_frameStream.slot >= 0 ? static_cast<unsigned>(g_frameStream.winFrames) : 0U;
    conns = g_connSerial;
}
