#pragma once
#include <Arduino.h>

// Per-board hardware values, derived once from the Bluetooth MAC address.
// The board's only identity is boardUuid(); the hardware hex only makes the
// SoftAP SSID, mDNS hostname, Bonjour instance and default name unique, and
// nothing reads identity from them. See docs/CONNECTION_API.md "Identity".

// 12 uppercase hex chars of the BT MAC, e.g. "80B54EF48E09". Computed once and
// cached; safe to call repeatedly and from multiple translation units.
const char* boardId();

// UUIDv5 of boardId() under the RinaLink board namespace (src/board_uuid.h),
// lowercase and hyphenated, e.g. "5c56f1c7-f2fa-52e4-b174-eeae7faf4069" for
// 80B54EF74801. Stable for the life of the hardware; computed once and cached.
const char* boardUuid();

// "RinaChanBoard-" + boardId(), e.g. "RinaChanBoard-80B54EF48E09" (26 chars).
String boardDefaultApSsid();

// "rinaboard-" + lowercase boardId(), e.g. "rinaboard-80b54ef48e09".
String boardHostname();

// "RinaBoard-" + boardId(): the Bonjour instance (an address, not identity).
String boardServiceInstanceName();

// 8 lowercase hex chars from esp_random(), computed once at boot (board group
// spec §1.1). Changes on every boot / deep-sleep wake; used by the app to
// detect a reboot mid-session (`group_start`'s bootId check, §1.5).
const char* boardBootId();
// Logging only: never generates the id; returns "pending" until a client path resolved it.
const char* boardBootIdPeek();
