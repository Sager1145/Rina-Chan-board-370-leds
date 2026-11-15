#pragma once
#include <Arduino.h>

// Stable per-board identity, derived once from the Bluetooth MAC address, and
// reused across every wireless surface (BLE manufacturer data, INFO JSON,
// SoftAP SSID, mDNS hostname, Bonjour instance name) so two boards can never
// be confused by the app. The BLE default name carries only the last 4 hex. See docs/RINALINK_PROTOCOL_V1.md "Board identity".

// 12 uppercase hex chars of the BT MAC, e.g. "80B54EF48E09". Computed once and
// cached; safe to call repeatedly and from multiple translation units.
const char* boardId();

// "RinaChanBoard-" + boardId(), e.g. "RinaChanBoard-80B54EF48E09" (26 chars).
String boardDefaultApSsid();

// "rinaboard-" + lowercase boardId(), e.g. "rinaboard-80b54ef48e09".
String boardHostname();

// "RinaBoard-" + boardId(). Not the BLE default name ("Rina-" + last 4 hex).
String boardServiceInstanceName();

// 8 lowercase hex chars from esp_random(), computed once at boot (board group
// spec §1.1). Changes on every boot / deep-sleep wake; used by the app to
// detect a reboot mid-session (`group_start`'s bootId check, §1.5).
const char* boardBootId();
// Logging only: never generates the id; returns "pending" until a client path resolved it.
const char* boardBootIdPeek();
