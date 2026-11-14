#include <Arduino.h>

#include "config.h"
#include "state.h"
#include "sync.h"
#include "led_renderer.h"
#include "storage.h"
#include "faces.h"
#include "scroll.h"
#include "scroll_session.h"
#include "buttons.h"
#include "button_animations.h"
#include "wifi_manager.h"
#include "web_setup.h"
#include "protocol.h"
#include "transport_tcp.h"
#include "transport_ble.h"
#include "power_monitor.h"
#include "serial_log.h"
#include "serial_console.h"
#include <freertos/task.h>
#include "board_identity.h"
// Host tests include this file against fake platform headers; the detailed boot
// summary needs the real ESP-IDF headers.
#if __has_include(<esp_app_desc.h>) && __has_include(<esp_system.h>)
#define RINA_BOOT_DETAIL 1
#include <esp_system.h>
#include <esp_app_desc.h>
#include <esp_heap_caps.h>
#else
#define RINA_BOOT_DETAIL 0
#endif

static bool g_syncReady = false;
static bool g_renderTaskReady = false;

// LED、LittleFS、按钮、电源监控和 Web API，并在 Core 0 主循环中调度控制面。

// Setup

#if RINA_BOOT_DETAIL
static const char* resetReasonName(esp_reset_reason_t r) {
    switch (r) {
    case ESP_RST_POWERON: return "poweron";
    case ESP_RST_EXT: return "ext";
    case ESP_RST_SW: return "sw";
    case ESP_RST_PANIC: return "panic";
    case ESP_RST_INT_WDT: return "int_wdt";
    case ESP_RST_TASK_WDT: return "task_wdt";
    case ESP_RST_WDT: return "wdt";
    case ESP_RST_DEEPSLEEP: return "deepsleep";
    case ESP_RST_BROWNOUT: return "brownout";
    case ESP_RST_SDIO: return "sdio";
    case ESP_RST_USB: return "usb";
    default: return "unknown";
    }
}

static void logBootSummary() {
    char sha[9] = "--------";
    char built[24];
    const esp_reset_reason_t rr = esp_reset_reason();
    char build[17] = {0};
    if (esp_app_get_elf_sha256(build, sizeof(build)) > 0)
        memcpy(sha, build, 8);
    snprintf(built, sizeof(built), "%s_%s", __DATE__, __TIME__);
    for (char* c = built; *c; ++c)
        if (*c == ' ') *c = '_';
    char id[13];
    snprintf(id, sizeof(id), "%08lx%04x", static_cast<unsigned long>(runtimeState().bootMs),
             static_cast<unsigned>(esp_random() & 0xffff));
    static char sBootId[13] = {0};
    if (!sBootId[0]) memcpy(sBootId, id, sizeof(sBootId));
    rinaLogEmitForced(RINA_LOG_INFO, "SYS",
        "event=boot fw=%s build=%.8s built=%s idf=%s reset=%s rst_code=%d board=%.12s boot_id=%.12s",
        FIRMWARE_VERSION, sha, built, ESP.getSdkVersion(), resetReasonName(rr), static_cast<int>(rr),
        boardId(), sBootId);
    rinaLogEmitForced(RINA_LOG_INFO, "SYS",
        "event=boot_mem heap=%u heap_min=%u int_blk=%u psram=%u psram_free=%u flash=%u cpu_mhz=%u rev=%u",
        static_cast<unsigned>(ESP.getFreeHeap()), static_cast<unsigned>(ESP.getMinFreeHeap()),
        static_cast<unsigned>(heap_caps_get_largest_free_block(MALLOC_CAP_INTERNAL | MALLOC_CAP_8BIT)),
        static_cast<unsigned>(ESP.getPsramSize()), static_cast<unsigned>(ESP.getFreePsram()),
        static_cast<unsigned>(ESP.getFlashChipSize()), static_cast<unsigned>(ESP.getCpuFreqMHz()),
        static_cast<unsigned>(ESP.getChipRevision()));
}

#else
static void logBootSummary() {
    rinaLogEmitForced(RINA_LOG_INFO, "SYS", "event=boot fw=%s board=%.12s", FIRMWARE_VERSION, boardId());
}
#endif

void setup() {
    // 读到漂浮电平并锁存随机亮点。
    pinMode(LED_PIN, OUTPUT);
    digitalWrite(LED_PIN, LOW);
    delay(LED_BOOT_DATA_LOW_HOLD_MS);
    delayMicroseconds(LED_SIGNAL_RESET_US);

    Serial.begin(115200);
    delay(200);
    runtimeState().bootMs = millis();

    // Bring up the diagnostic logger + serial test console early (both no-ops
    // when their feature gates are 0). Non-blocking; only adds serial output.
    // Bug fix (B4): rinaLogInit() was declared but never called; it initializes the
    // optional UART0 mirror and resets the LED command history ring.
    rinaLogInit();
    initSerialConsole();
    RinaLogOriginScope bootOrigin("boot");
    rinaLogSetBootSummary(logBootSummary);
    logBootSummary();

    // 都依赖 RuntimeStore 已经拥有这块内存。
    initRuntimeScrollFrameBuffer();

    // LittleFS 和 LED 总线访问都要靠这些锁保护。
    g_syncReady = initSyncPrimitives();
    if (!g_syncReady) {
        RLOG_ERROR("SYS", "event=sync_init ok=0 render=single_core");
        showFilesystemErrorPattern();
    }

    initLedIndexMap();

    ledStripBegin();
    delay(LED_BOOT_CLEAR_HOLD_MS);

    // 避免任务渲染的空白帧和启动帧在 WS2812 总线上竞争。
    setColorStateNoRender(DEFAULT_COLOR);

    // 诊断灯效，方便无串口时定位问题。
    if (!mountFilesystem()) {
        showFilesystemErrorPattern();
    } else {
        loadRuntimeSettings();
        loadSavedFaces(true);
    }

    // 防止任务醒来后重复刷同一帧。
    renderCurrentFrameToLedStrip();
    consumeLedRenderRequest();
    delay(LED_BOOT_STARTUP_SETTLE_MS);

    // 从 RinaLink 协议调度和按钮轮询中隔离出来。
    if (g_syncReady)
        g_renderTaskReady = startScrollRenderTask();

    initHardwareButtons();

    // 路由开放前先采一次样。
    initPowerMonitor();

    // 都已就绪，客户端连上来即可读取完整状态。RinaLink v1: Wi-Fi manager (STA/AP
    // state machine) + protocol dispatcher + TCP/BLE carriers.
    wifiManagerBegin();
    webSetupBegin();
    protocolBegin();
    tcpTransportBegin();
    bleTransportBegin();

    RLOG_INFO("SYS",
              "event=boot stage=ready faces=%u mode=%s ivl=%lu bri=%u fs=%d sync=%d render_task=%d level=%s boot_ms=%lu heap=%u",
              static_cast<unsigned>(runtimeAutoFaceCount()), runtimeState().mode.c_str(),
              static_cast<unsigned long>(runtimeState().autoIntervalMs),
              static_cast<unsigned>(runtimeState().brightness), 1, g_syncReady ? 1 : 0,
              g_renderTaskReady ? 1 : 0, rinaLogLevelName(rinaLogLevel()),
              static_cast<unsigned long>(millis() - runtimeState().bootMs),
              static_cast<unsigned>(ESP.getFreeHeap()));
}

// Main loop
// RinaLink 协议调度（TCP/BLE）、按钮、电源和帧队列都在这里合作式调度；Core 1 专门留给
// LED render/scroll task，避免网络负载破坏 WS2812/RMT 时序。

void loop() {
    // 稳定后，再执行延迟恢复和自动播放。
    servicePackedFrameQueue();
    if (!g_renderTaskReady) {
        serviceScrollRender();
    }
    wifiManagerService();
    webSetupService();
    tcpTransportService();
    bleTransportService();
    serviceProtocol();
    serviceScrollSession();
    serviceRuntimeSlowStatePublish();
    serviceRuntimeSettingsSave();
    serviceHardwareButtons();
    serviceSerialConsole();
    // Drain diagnostics even in builds with the interactive console disabled.
    rinaSerialWrite(nullptr, 0);
    serviceButtonAnimations();
    servicePowerMonitor();
    serviceDeferredFaceRestore();
    serviceAutoPlayback();
    vTaskDelay(pdMS_TO_TICKS(1));
}
