#pragma once
#include <Arduino.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include "config.h"

// =============================================================================
// serial_log -- structured, leveled, runtime-toggleable diagnostic logger.
//
// All firmware events route through the RLOG_* macros so a host script or AI
// agent can parse a single, machine-readable line per event. Output is always a
// SINGLE Serial.write() call (newline embedded) so lines never interleave even
// when Core-0 and the Core-1 render task both log.
//
// Line format (stable contract -- do not reorder fields):
//   [<millis> ms] [<LEVEL>] [<CATEGORY>] key=value key=value ...
// Example:
//   [123456 ms] [INFO] [BUTTON] source=physical id=B1 event=press
//
// Compile gate: ENABLE_SERIAL_DIAGNOSTICS (default 1). When 0, every RLOG_*
// macro becomes `do {} while (0)` -- byte-for-byte identical to a build with no
// logging, so a production image is unaffected.
// =============================================================================

#ifndef ENABLE_SERIAL_DIAGNOSTICS
#define ENABLE_SERIAL_DIAGNOSTICS 1
#endif

// Log severity. Lower numeric value == higher priority / always shown first.
enum RinaLogLevel : uint8_t {
    RINA_LOG_ERROR = 0,
    RINA_LOG_WARN = 1,
    RINA_LOG_INFO = 2,
    RINA_LOG_DEBUG = 3,
    RINA_LOG_TRACE = 4,
};

// Sink hook: receives every formatted log line (any task) so another subsystem
// (e.g. protocol.cpp's EV_LOG fan-out) can mirror diagnostics without owning
// the Serial port. `level` is a single character ('E','W','I','D','T').
typedef void (*RinaLogSink)(char level, const char* tag, const char* msg);

#if ENABLE_SERIAL_DIAGNOSTICS

// Lifecycle / runtime control (driven by the `log ...` serial commands).
void rinaLogInit();
void rinaLogSetEnabled(bool enabled);
bool rinaLogEnabled();
void rinaLogSetLevel(RinaLogLevel level);
RinaLogLevel rinaLogLevel();
const char* rinaLogLevelName(RinaLogLevel level);
bool rinaLogParseLevel(const char* name, RinaLogLevel& out); // case-insensitive

// True if a message at `level` would currently be printed. Used by the macros
// so the (potentially expensive) argument formatting is skipped when disabled.
bool rinaLogShouldEmit(RinaLogLevel level);

// Emit one fully-formatted line (single Serial.write, newline embedded).
void rinaLogEmit(RinaLogLevel level, const char* category, const char* fmt, ...)
    __attribute__((format(printf, 3, 4)));

// Install (or clear with nullptr) the log sink. Invoked from rinaLogEmit()'s
// formatting path, from any task.
void rinaLogSetSink(RinaLogSink sink);

// Shared diagnostics transport. The primary port is Serial (USB-CDC when
// ARDUINO_USB_CDC_ON_BOOT=1). With ENABLE_SERIAL_UART0_MIRROR=1, writes are
// mirrored to Serial0 and reads drain whichever port has buffered input.
void rinaSerialInit();
void rinaSerialWrite(const uint8_t* data, size_t len);

// Rate-limit helper for high-frequency call sites (e.g. scroll tick). Returns
// true at most once per `intervalMs`; pass a static uint32_t cursor.
bool rinaLogRateReady(uint32_t& lastMs, uint32_t intervalMs);

// Forced emit: ignores enabled/level, uses the console reserve, skips the sink.
// Only for serial_console.cpp, protocol.cpp, main.cpp and serial_log.cpp.
void rinaLogEmitForced(RinaLogLevel level, const char* category, const char* fmt, ...)
    __attribute__((format(printf, 3, 4)));
// Boot-summary callback, re-run on `log boot` and when a USB host attaches.
void rinaLogSetBootSummary(void (*fn)());
void rinaLogRunBootSummary();
void rinaLogDropStats(unsigned long& usbLines, unsigned long& uart0Lines);

// Origin context (loop task only): who caused the side effect being logged.
inline char g_rinaLogOrigin[33] = "loop";
inline const char* rinaLogOrigin() { return g_rinaLogOrigin; }
// True when the current origin is a held-button auto-repeat ("...:rep").
inline bool rinaLogOriginIsRepeat() {
    const size_t n = strlen(g_rinaLogOrigin);
    return n >= 4 && strcmp(g_rinaLogOrigin + n - 4, ":rep") == 0;
}
struct RinaLogOriginScope {
    char prev[33];
    explicit RinaLogOriginScope(const char* fmt, ...) __attribute__((format(printf, 2, 3))) {
        memcpy(prev, g_rinaLogOrigin, sizeof(prev));
        va_list a;
        va_start(a, fmt);
        vsnprintf(g_rinaLogOrigin, sizeof(g_rinaLogOrigin), fmt, a);
        va_end(a);
    }
    ~RinaLogOriginScope() { memcpy(g_rinaLogOrigin, prev, sizeof(prev)); }
    RinaLogOriginScope(const RinaLogOriginScope&) = delete;
    RinaLogOriginScope& operator=(const RinaLogOriginScope&) = delete;
};

// Like rinaLogRateReady, but counts calls refused since the last print.
inline bool rinaLogRateReadyCount(uint32_t& lastMs, uint32_t intervalMs, uint32_t& suppressed) {
    const uint32_t now = millis();
    if (lastMs != 0 && (now - lastMs) < intervalMs) {
        ++suppressed;
        return false;
    }
    lastMs = now;
    return true;
}

// Replace bytes <= 0x20, '=' and '"' with '_' so a value stays one token.
inline const char* rinaLogToken(char* dst, size_t n, const char* src) {
    if (!dst || n == 0) return "";
    size_t i = 0;
    for (; src && src[i] && i + 1 < n; ++i) {
        const unsigned char c = static_cast<unsigned char>(src[i]);
        dst[i] = (c <= 0x20 || c == '=' || c == '"' || c == 0x7f) ? '_' : static_cast<char>(c);
    }
    dst[i] = 0;
    return dst;
}

// SET_FRAME stream state for logging (owned by protocol.cpp, loop task): lets the button
// path report stream=active>stopped, and carries who ended a stream to its STREAM stop line.
inline bool g_rinaLogStreamActive = false;
inline char g_rinaLogStreamStopOrigin[33] = "";
inline bool rinaLogStreamActive() { return g_rinaLogStreamActive; }
inline void rinaLogNoteStreamStop(const char* fmt, ...) __attribute__((format(printf, 1, 2)));
inline void rinaLogNoteStreamStop(const char* fmt, ...) {
    va_list a;
    va_start(a, fmt);
    vsnprintf(g_rinaLogStreamStopOrigin, sizeof(g_rinaLogStreamStopOrigin), fmt, a);
    va_end(a);
}

// Output-owner tracker (log-only label for the last client that took the pixels).
inline char g_rinaLogOwner[33] = "boot";
inline const char* rinaLogOwner() { return g_rinaLogOwner; }

#define RLOG_AT(level, cat, ...)                                                \
    do {                                                                        \
        if (rinaLogShouldEmit(level)) rinaLogEmit((level), (cat), __VA_ARGS__); \
    } while (0)

#define RLOG_ERROR(cat, ...) RLOG_AT(RINA_LOG_ERROR, cat, __VA_ARGS__)
#define RLOG_WARN(cat, ...)  RLOG_AT(RINA_LOG_WARN, cat, __VA_ARGS__)
#define RLOG_INFO(cat, ...)  RLOG_AT(RINA_LOG_INFO, cat, __VA_ARGS__)
#define RLOG_DEBUG(cat, ...) RLOG_AT(RINA_LOG_DEBUG, cat, __VA_ARGS__)
#define RLOG_TRACE(cat, ...) RLOG_AT(RINA_LOG_TRACE, cat, __VA_ARGS__)

inline void rinaLogNoteOwner(const char* who, bool quiet = false) {
    if (!who || strncmp(g_rinaLogOwner, who, sizeof(g_rinaLogOwner) - 1) == 0) return;
    char old[33];
    memcpy(old, g_rinaLogOwner, sizeof(old));
    snprintf(g_rinaLogOwner, sizeof(g_rinaLogOwner), "%s", who);
    if (quiet) return;
    RLOG_INFO("OUTPUT", "event=owner from=%s to=%s origin=%.32s", old, g_rinaLogOwner,
              rinaLogOrigin());
}

#else // ENABLE_SERIAL_DIAGNOSTICS == 0  -> all calls compile away

static inline void rinaLogInit() {}
static inline void rinaLogSetEnabled(bool) {}
static inline bool rinaLogEnabled() { return false; }
static inline void rinaLogSetLevel(RinaLogLevel) {}
static inline RinaLogLevel rinaLogLevel() { return RINA_LOG_INFO; }
static inline const char* rinaLogLevelName(RinaLogLevel) { return "INFO"; }
static inline bool rinaLogParseLevel(const char*, RinaLogLevel&) { return false; }
static inline bool rinaLogShouldEmit(RinaLogLevel) { return false; }
static inline void rinaSerialInit() {}
static inline void rinaSerialWrite(const uint8_t*, size_t) {}
static inline bool rinaLogRateReady(uint32_t&, uint32_t) { return false; }
static inline void rinaLogSetSink(RinaLogSink) {}
static inline void rinaLogEmitForced(RinaLogLevel, const char*, const char*, ...) {}
static inline void rinaLogSetBootSummary(void (*)()) {}
static inline void rinaLogRunBootSummary() {}
static inline void rinaLogDropStats(unsigned long&, unsigned long&) {}
static inline const char* rinaLogOrigin() { return ""; }
static inline bool rinaLogOriginIsRepeat() { return false; }
struct RinaLogOriginScope {
    explicit RinaLogOriginScope(const char*, ...) {}
};
static inline bool rinaLogRateReadyCount(uint32_t&, uint32_t, uint32_t&) { return false; }
static inline const char* rinaLogToken(char* dst, size_t n, const char*) {
    if (dst && n) dst[0] = 0;
    return dst ? dst : "";
}
static inline const char* rinaLogOwner() { return ""; }
static inline void rinaLogNoteOwner(const char*, bool = false) {}

#define RLOG_AT(level, cat, ...) do {} while (0)
#define RLOG_ERROR(cat, ...) do {} while (0)
#define RLOG_WARN(cat, ...)  do {} while (0)
#define RLOG_INFO(cat, ...)  do {} while (0)
#define RLOG_DEBUG(cat, ...) do {} while (0)
#define RLOG_TRACE(cat, ...) do {} while (0)

#endif // ENABLE_SERIAL_DIAGNOSTICS
