#include "buttons.h"
#include "state.h"
#include "config.h"
#include "led_renderer.h"
#include "faces.h"
#include "button_animations.h"
#include "scroll_session.h"
#include "serial_log.h"
#include "wifi_manager.h"
#include "transport_ble.h"

// Map an internal runButtonAction() source token to the human/agent-facing
// label used in BUTTON log lines. The runButtonAction source values themselves
// are NEVER changed (they feed lastReason and the public API), only the log
// label is normalized: gpio->physical, serial->serial, rinalink->rinalink.
static const char* buttonSourceLabel(const char* source) {
    if (strcmp(source, "gpio") == 0)
        return "physical";
    if (strcmp(source, "rinalink") == 0)
        return "rinalink";
    return source; // "serial" and any future source pass through unchanged
}

static ButtonRuntime buttons[] = {
    {"B1", BUTTON_B1_PIN},
    {"B2", BUTTON_B2_PIN},
    {"B3", BUTTON_B3_PIN},
    {"B4", BUTTON_B4_PIN},
    {"B5", BUTTON_B5_PIN},
    {"B6", BUTTON_B6_PIN},
};
static constexpr uint8_t BUTTON_COUNT = sizeof(buttons) / sizeof(buttons[0]);

static ButtonRuntime* buttonByCode(const char* code) {
    for (uint8_t i = 0; i < BUTTON_COUNT; ++i) {
        if (strcmp(buttons[i].code, code) == 0)
            return &buttons[i];
    }
    return nullptr;
}

// Only B2 auto-repeats on hold (prev saved face); B1 fires once on release so
// that a long hold can be reserved for the BLE settings factory reset.
static bool isFaceRepeatButton(const ButtonRuntime& button) {
    return strcmp(button.code, "B2") == 0;
}

static bool isBrightnessRepeatButton(const ButtonRuntime& button) {
    return strcmp(button.code, "B4") == 0 || strcmp(button.code, "B5") == 0;
}

static bool isHardwareButtonPressed(const char* code) {
    ButtonRuntime* b = buttonByCode(code);
    return b && b->pressed;
}

static void markButtonComboConsumed(const char* code) {
    ButtonRuntime* b = buttonByCode(code);
    if (b)
        b->comboConsumed = true;
}

static void fireHardwareButtonAction(const char* code, const char* source) {
    // handled=0 is reported by the BUTTON action line in runButtonAction().
    runButtonAction(String(code), source);
}

static bool finishButtonAction(const String& code, const String& source, bool handled) {
    if (handled && source == "gpio") {
        startButtonAnimationForGpioAction(code);
    }
    return handled;
}

static bool adjustBrightnessFromButton(const String& code, const String& source,
                                       int delta, const char* reasonSuffix) {
    setBrightness(static_cast<int>(runtimeState().brightness) + delta);
    strlcpy(runtimeState().lastReason, (source + reasonSuffix).c_str(), sizeof(runtimeState().lastReason));
    touchRuntimeStateSlow();
    return finishButtonAction(code, source, true);
}

static bool adjustAutoIntervalFromButton(const String& code, const String& source,
                                         int32_t deltaMs, const char* reasonSuffix) {
    uint32_t nextInterval = runtimeState().autoIntervalMs;
    if (deltaMs < 0) {
        const uint32_t step = static_cast<uint32_t>(-deltaMs);
        nextInterval = nextInterval > step ? nextInterval - step : MIN_AUTO_INTERVAL_MS;
    } else {
        nextInterval += static_cast<uint32_t>(deltaMs);
    }

    setAutoInterval(nextInterval);
    strlcpy(runtimeState().lastReason, (source + reasonSuffix).c_str(), sizeof(runtimeState().lastReason));
    touchRuntimeState();
    return finishButtonAction(code, source, true);
}

static bool runButtonActionImpl(const String& button, const String& source, String& code) {
    code = button;
    code.trim();
    code.toUpperCase();
    if (code.isEmpty())
        return false;

    if (code == "B3") {
        const bool handled = toggleModeFromButtonAction(source);
        return finishButtonAction(code, source, handled);
    }

    if (code == "B1" || code == "B2") {
        stopFirmwareScroll(false);
        scrollSessionSetRestoreAuto(false);
    }
    if (code == "B1")
        return applyRelativeSavedFace(1, source + "_B1_next_saved_face");
    if (code == "B2")
        return applyRelativeSavedFace(-1, source + "_B2_prev_saved_face");

    if (code == "B4") {
        return adjustBrightnessFromButton(code, source,
                                          -BRIGHTNESS_BUTTON_STEP,
                                          "_B4_brightness_down");
    }
    if (code == "B5") {
        return adjustBrightnessFromButton(code, source,
                                          BRIGHTNESS_BUTTON_STEP,
                                          "_B5_brightness_up");
    }

    if (code == "B3B1") {
        return adjustAutoIntervalFromButton(code, source,
                                            -static_cast<int32_t>(AUTO_INTERVAL_BUTTON_STEP_MS),
                                            "_B3B1_auto_interval_down");
    }
    if (code == "B3B2") {
        return adjustAutoIntervalFromButton(code, source,
                                            AUTO_INTERVAL_BUTTON_STEP_MS,
                                            "_B3B2_auto_interval_up");
    }

    return false;
}

// Public entry point: identical behavior to before, plus one canonical BUTTON
// log line. Every logical button action (physical, serial-emulated, or RinaLink app)
// funnels through here, so this single hook covers them all without changing
// any action semantics.
bool isBrightnessButtonCode(const String& button) {
    String code = button;
    code.trim();
    code.toUpperCase();
    return code == "B4" || code == "B5";
}

bool runButtonAction(const String& button, const String& source) {
    String code;
#if ENABLE_SERIAL_DIAGNOSTICS
    char parent[33];
    snprintf(parent, sizeof(parent), "%s", rinaLogOrigin());
    const bool rep = rinaLogOriginIsRepeat();
    String codeForOrigin = button;
    codeForOrigin.trim();
    codeForOrigin.toUpperCase();
    char originTok[17];
    rinaLogToken(originTok, sizeof(originTok), codeForOrigin.c_str());
    RinaLogOriginScope originScope(source == "rinalink" ? "%s:%s" : (rep ? "%s:%s:rep" : "%s:%s"),
                                   source == "rinalink" ? parent : source.c_str(),
                                   originTok);
    char modeBefore[12];
    snprintf(modeBefore, sizeof(modeBefore), "%s", runtimeState().mode.c_str());
    const unsigned briBefore = runtimeState().brightness;
    const unsigned long ivlBefore = runtimeState().autoIntervalMs;
    const unsigned faceBefore = runtimeState().autoFaceIndex;
    const int scrollBefore = runtimeState().firmwareScrollActive ? 1 : 0;
    const int grpBefore = runtimeState().groupTimed ? 1 : 0;
    const bool streamBefore = rinaLogStreamActive();
    char outBefore[16];
    snprintf(outBefore, sizeof(outBefore), "%s", runtimeState().outputMode.c_str());
#endif
    const bool handled = runButtonActionImpl(button, source, code);
#if ENABLE_SERIAL_DIAGNOSTICS
    char codeTok[17];
    rinaLogToken(codeTok, sizeof(codeTok), code.c_str());
    // A button that pulls the output back to "control" ends a live SET_FRAME stream; the
    // STREAM stop line (printed later from serviceProtocol) names the button as its origin.
    const bool streamStopped = streamBefore && runtimeState().outputMode != outBefore;
    if (streamStopped)
        rinaLogNoteStreamStop("button:%s", codeTok);
    RLOG_AT(rep ? RINA_LOG_DEBUG : RINA_LOG_INFO, "BUTTON",
            "source=%s id=%.16s event=action handled=%d reason=%s mode=%s->%s bri=%u->%u ivl=%lu->%lu face=%u>%u/%u scroll=%d->%d grp=%d->%d stream=%s",
            buttonSourceLabel(source.c_str()), codeTok, handled ? 1 : 0,
            handled ? "-" : (code == "B1" || code == "B2" || code == "B3" ? "no_faces" : "unsupported"),
            modeBefore, runtimeState().mode.c_str(), briBefore, static_cast<unsigned>(runtimeState().brightness),
            ivlBefore, static_cast<unsigned long>(runtimeState().autoIntervalMs), faceBefore + 1U,
            static_cast<unsigned>(runtimeState().autoFaceIndex + 1), static_cast<unsigned>(runtimeAutoFaceCount()),
            scrollBefore,
            runtimeState().firmwareScrollActive ? 1 : 0, grpBefore, runtimeState().groupTimed ? 1 : 0,
            streamStopped ? "active>stopped" : (streamBefore ? "active" : "-"));
    if (handled && source != "rinalink" &&
        (code == "B1" || code == "B2" || code == "B3" || code == "B3B1" || code == "B3B2"))
        rinaLogNoteOwner(source == "gpio" ? "gpio" : "serial");
#endif
    return handled;
}

static void handleHardwareButtonPress(ButtonRuntime& button, uint32_t now) {
    button.pressedAtMs = now;
    button.lastRepeatMs = now;
    button.comboConsumed = false;
    button.longResetFired = false;
    button.repeatCount = 0;
    const char* src = "gpio";
    const char* srcLabel = "physical";
    RLOG_INFO("BUTTON", "source=%s id=%s event=press", srcLabel, button.code);
    handleButtonAnimationGpioPress(button.code);

    if (strcmp(button.code, "B1") == 0 && isHardwareButtonPressed("B3")) {
        button.comboConsumed = true;
        markButtonComboConsumed("B3");
        RLOG_INFO("BUTTON", "source=%s id=B3B1 event=combo", srcLabel);
        fireHardwareButtonAction("B3B1", src);
        return;
    }
    if (strcmp(button.code, "B2") == 0 && isHardwareButtonPressed("B3")) {
        button.comboConsumed = true;
        markButtonComboConsumed("B3");
        RLOG_INFO("BUTTON", "source=%s id=B3B2 event=combo", srcLabel);
        fireHardwareButtonAction("B3B2", src);
        return;
    }

    if (isFaceRepeatButton(button) || isBrightnessRepeatButton(button)) {
        fireHardwareButtonAction(button.code, src);
    }
}

static void handleHardwareButtonRelease(ButtonRuntime& button) {
    const char* src = "gpio";
    const char* srcLabel = "physical";
    RLOG_INFO("BUTTON",
              "source=%s id=%s event=release held_ms=%lu repeats=%u combo=%d long=%d bri=%u face=%u/%u ivl=%lu",
              srcLabel, button.code, static_cast<unsigned long>(millis() - button.pressedAtMs),
              static_cast<unsigned>(button.repeatCount), button.comboConsumed ? 1 : 0,
              button.longResetFired ? 1 : 0, static_cast<unsigned>(runtimeState().brightness),
              static_cast<unsigned>(runtimeState().autoFaceIndex + 1),
              static_cast<unsigned>(runtimeAutoFaceCount()),
              static_cast<unsigned long>(runtimeState().autoIntervalMs));
    if (strcmp(button.code, "B3") == 0 && !button.comboConsumed) {
        fireHardwareButtonAction("B3", src);
    }
    if (strcmp(button.code, "B1") == 0 && !button.comboConsumed && !button.longResetFired) {
        fireHardwareButtonAction("B1", src);
    }
    handleButtonAnimationGpioRelease(button.code);
    button.comboConsumed = false;
    button.longResetFired = false;
}

static void serviceHardwareButtonRepeats(uint32_t now) {
    for (uint8_t i = 0; i < BUTTON_COUNT; ++i) {
        ButtonRuntime& button = buttons[i];
        if (!button.pressed || button.comboConsumed)
            continue;

        const bool faceButton = isFaceRepeatButton(button);
        const bool brightnessButton = isBrightnessRepeatButton(button);
        if (!faceButton && !brightnessButton)
            continue;
        if (faceButton && isHardwareButtonPressed("B3"))
            continue;

        const uint32_t repeatDelay = faceButton ? FACE_REPEAT_DELAY_MS : BRIGHTNESS_REPEAT_DELAY_MS;
        const uint32_t repeatEvery = faceButton ? FACE_REPEAT_MS : BRIGHTNESS_REPEAT_MS;
        if (now - button.pressedAtMs < repeatDelay)
            continue;
        if (now - button.lastRepeatMs < repeatEvery)
            continue;

        button.lastRepeatMs = now;
        const char* src = "gpio";
        ++button.repeatCount;
        RinaLogOriginScope repOrigin("gpio:%s:rep", button.code);
        RLOG_DEBUG("BUTTON", "source=physical id=%s event=repeat", button.code);
        fireHardwareButtonAction(button.code, src);
    }
}

void initHardwareButtons() {
    for (uint8_t i = 0; i < BUTTON_COUNT; ++i) {
        pinMode(buttons[i].pin, INPUT_PULLUP);
        buttons[i].rawPressed = digitalRead(buttons[i].pin) == LOW;
        buttons[i].pressed = buttons[i].rawPressed;
        buttons[i].lastRawChangeMs = millis();
        buttons[i].pressedAtMs = buttons[i].pressed ? buttons[i].lastRawChangeMs : 0;
        buttons[i].lastRepeatMs = buttons[i].pressedAtMs;
        buttons[i].comboConsumed = false;
        // A button already held at power-on never saw a press edge: keep it out
        // of the 10 s settings reset (and B1's release action) until re-pressed.
        buttons[i].longResetFired = buttons[i].pressed;
        if (buttons[i].pressed)
            RLOG_WARN("BUTTON", "source=physical id=%s event=held_at_boot", buttons[i].code);
    }
}

// B1/B6 held for SETTINGS_RESET_HOLD_MS trigger a BLE/Wi-Fi settings factory
// reset respectively. Checked every service tick so it fires as soon as the
// hold threshold is crossed, independent of the debounce loop above.
static void serviceSettingsResetHolds(uint32_t now) {
    ButtonRuntime* b1 = buttonByCode("B1");
    if (b1 && b1->pressed && !b1->comboConsumed && !b1->longResetFired &&
        !isHardwareButtonPressed("B3") &&
        now - b1->pressedAtMs >= SETTINGS_RESET_HOLD_MS) {
        b1->longResetFired = true;
        RLOG_INFO("BUTTON", "source=physical id=B1 event=long_reset target=ble");
        bleTransportFactoryReset();
        wifiManagerRefreshServiceName();
        showSettingsResetOverlay(false);
    }

    ButtonRuntime* b6 = buttonByCode("B6");
    if (b6 && b6->pressed && !b6->longResetFired &&
        !isHardwareButtonPressed("B2") && !isHardwareButtonPressed("B3") &&
        now - b6->pressedAtMs >= SETTINGS_RESET_HOLD_MS) {
        b6->longResetFired = true;
        RLOG_INFO("BUTTON", "source=physical id=B6 event=long_reset target=wifi");
        wifiManagerFactoryReset();
        showSettingsResetOverlay(true);
    }
}

void serviceHardwareButtons() {
    const uint32_t now = millis();
    for (uint8_t i = 0; i < BUTTON_COUNT; ++i) {
        ButtonRuntime& button = buttons[i];
        const bool rawPressed = digitalRead(button.pin) == LOW;

        if (rawPressed != button.rawPressed) {
            button.rawPressed = rawPressed;
            button.lastRawChangeMs = now;
            RLOG_DEBUG("BUTTON", "id=%s event=debounce raw=%d", button.code, rawPressed ? 1 : 0);
        }
        if (now - button.lastRawChangeMs < BUTTON_DEBOUNCE_MS || rawPressed == button.pressed) {
            continue;
        }

        button.pressed = rawPressed;
        if (button.pressed) {
            handleHardwareButtonPress(button, now);
        } else {
            handleHardwareButtonRelease(button);
        }
    }
    serviceHardwareButtonRepeats(now);
    serviceSettingsResetHolds(now);
    serviceButtonAnimationButtonInputs(isHardwareButtonPressed("B6"),
                                       isHardwareButtonPressed("B2"),
                                       isHardwareButtonPressed("B3"));
}
