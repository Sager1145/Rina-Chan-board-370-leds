#pragma once
#include <stddef.h>

// RinaLink v1 dispatcher. Implements the transport.h client registry and
// frames/parses/dispatches every message from the Core-0 loop(). Carriers
// (transport_tcp.cpp, transport_ble.cpp) only push raw bytes; all
// RuntimeState/faces/scroll_session/led_renderer calls happen here, on Core 0.
// See docs/RINALINK_PROTOCOL_V1.md for the wire format and command set.

void protocolBegin();
void serviceProtocol();

// Logging-only: describes live clients ("ble#0,tcp#2" or "-"), the active
// SET_FRAME stream owner, its last-window frame count and the connection serial.
void protocolDescribeLinks(char* buf, size_t n, char* stream, size_t sn, unsigned& fps,
                           unsigned long& conns);
