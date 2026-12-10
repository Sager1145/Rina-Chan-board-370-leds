#include "transport_tcp.h"
#include "transport.h"
#include "config.h"
#include "utils.h"
#include "serial_log.h"
#include <WiFi.h>
#include <lwip/sockets.h>
#include <errno.h>
#include <esp_heap_caps.h>
#include "tcp_send_queue.h"
#include "led_renderer.h"

using rinalink::Carrier;
using rinalink::ClientId;
using rinalink::ITransport;
using rinalink::TcpSendQueue;
using rinalink::tcpSendOrQueue;

namespace {

constexpr uint8_t MAX_TCP_SLOTS = 2;

struct TcpSlot {
    WiFiClient client;
    ClientId id{0xFF};
    bool registered = false;
    uint32_t lastActivityMs = 0;
    // Sent bytes don't count: this tracks only inbound data, so a peer that
    // has gone quiet (dropped Wi-Fi, backgrounded app, etc.) loses any hint
    // LED it owns even while we're still pushing frames/status to it.
    uint32_t lastInboundMs = 0;
    // Bounded per-connection send queue (docs/RINALINK_PROTOCOL_V1.md §10):
    // allocated once in tcpTransportBegin(); a slot without a buffer refuses
    // connections. Only ever touched from the loop task.
    uint8_t* sendQueueBuf = nullptr;
    TcpSendQueue sendQueue;
};

TcpSlot g_slots[MAX_TCP_SLOTS];
WiFiServer g_server(RINALINK_TCP_PORT);
bool g_serverStarted = false;
static uint32_t g_droppedEvents = 0;

TcpSlot* findSlot(ClientId id) {
    for (auto& s : g_slots) {
        if (s.registered && s.id.slot == id.slot)
            return &s;
    }
    return nullptr;
}

class TcpTransport final : public ITransport {
  public:
    Carrier carrier() const override { return Carrier::Tcp; }

    bool send(ClientId id, const uint8_t* data, size_t len, bool isEvent = false) override {
        TcpSlot* s = findSlot(id);
        if (!s || !s->client.connected())
            return false;

        // NetworkClient inherits Print::availableForWrite(), which returns 0
        // in the pinned Arduino 3.3.9 core. NetworkClient::write() also retries
        // select() internally for seconds, outside any deadline around it.
        // Use the socket's nonblocking send directly, once, so this layer
        // never blocks serviceProtocol() for another client.
        const int socket = s->client.fd();
        // Reserve room for one full frame so a burst of dropped-if-needed
        // events can never fill the queue so tight that a reply/data frame
        // (which must never be silently dropped) has nowhere left to queue.
        const auto outcome = tcpSendOrQueue(
            s->sendQueue, data, len, isEvent,
            [&](const uint8_t* bytes, size_t count) -> ptrdiff_t {
                const int n = ::send(socket, bytes, count, MSG_DONTWAIT);
                if (n >= 0)
                    return n;
                return (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) ? -1 : -2;
            },
            rinalink::FRAME_HEADER_BYTES + rinalink::MAX_PAYLOAD_BYTES);
        if (outcome.mustDisconnect) {
            rinalink::transportUnregisterClient(id);
            return false;
        }
        if (!outcome.accepted) {
            // Wholly unsent event, dropped cleanly; the byte stream is intact.
            ++g_droppedEvents;
            return false;
        }
        if (outcome.bytesWritten > 0)
            s->lastActivityMs = millis();
        return true;
    }

    uint16_t preferredChunkBytes(ClientId /*id*/) const override { return 4032; }

    void disconnect(ClientId id) override {
        TcpSlot* s = findSlot(id);
        if (!s)
            return;
        s->client.stop();
        s->registered = false;
        // Nothing queued for this connection may reach whatever claims the
        // slot next.
        s->sendQueue.clear();
    }
};

TcpTransport g_transport;

void closeSlot(TcpSlot& s) {
    if (s.registered) {
        transportUnregisterClient(s.id);
        s.registered = false;
    }
    s.client.stop();
    // Nothing queued for the connection that just closed may ever reach a
    // future connection claiming this same slot array index. Send-queue
    // fields are only touched on the loop task, same as this function.
    s.sendQueue.clear();
}

} // namespace

void tcpTransportBegin() {
    // Server (re)start happens lazily in service() once Wi-Fi is up.
    // Allocate each slot's send-queue backing buffer once, eagerly, here
    // (loop task) -- same pattern as protocolBegin()'s inbound buffers -- so a
    // slot that never got a usable buffer can refuse connections up front
    // instead of trying to allocate off-task later.
    for (auto& s : g_slots) {
        if (s.sendQueueBuf)
            continue;
        s.sendQueueBuf = static_cast<uint8_t*>(
            heap_caps_malloc(TCP_SEND_QUEUE_BYTES, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT));
        if (!s.sendQueueBuf)
            s.sendQueueBuf = static_cast<uint8_t*>(malloc(TCP_SEND_QUEUE_BYTES));
        if (s.sendQueueBuf)
            s.sendQueue.init(s.sendQueueBuf, TCP_SEND_QUEUE_BYTES);
    }
}

void tcpTransportService() {
    // (Re)start the listener once any interface is up (STA or AP); WiFi.getMode()
    // is WIFI_OFF only when neither is active. Stop it when Wi-Fi goes down.
    bool ifaceUp = (WiFi.getMode() != WIFI_OFF);
    if (ifaceUp && !g_serverStarted) {
        g_server.begin();
        g_server.setNoDelay(true);
        g_serverStarted = true;
        RLOG_INFO("TCP", "event=listen port=%u", (unsigned)RINALINK_TCP_PORT);
    } else if (!ifaceUp && g_serverStarted) {
        for (auto& s : g_slots)
            closeSlot(s);
        g_server.end();
        g_serverStarted = false;
    }
    if (!g_serverStarted)
        return;

    // Accept a new client into a free slot.
    if (g_server.hasClient()) {
        WiFiClient incoming = g_server.accept();
        int freeIdx = -1;
        for (int i = 0; i < MAX_TCP_SLOTS; i++) {
            if (!g_slots[i].registered) {
                freeIdx = i;
                break;
            }
        }
        if (freeIdx < 0) {
            RLOG_WARN("TCP", "event=connect_rejected reason=tcp_slots_full");
            incoming.stop(); // no room; refuse
        } else {
            TcpSlot& s = g_slots[freeIdx];
            if (!s.sendQueueBuf) {
                RLOG_WARN("TCP", "event=connect_rejected reason=no_queue_buffer slot=%d", freeIdx);
                incoming.stop();
            } else {
                s.client = incoming;
                s.client.setNoDelay(true);
                s.lastActivityMs = millis();
                s.lastInboundMs = millis();
                // Nothing from a previous connection on this slot may survive
                // into this one.
                s.sendQueue.clear();
                if (transportRegisterClient(&g_transport, Carrier::Tcp, &s.id)) {
                    s.registered = true;
                    RLOG_INFO("TCP", "event=connect slot=%d", freeIdx);
                } else {
                    RLOG_WARN("TCP", "event=connect_rejected reason=registry_full slot=%d", freeIdx);
                    s.client.stop();
                }
            }
        }
    }

    uint8_t buf[512];
    for (auto& s : g_slots) {
        if (!s.registered)
            continue;
        if (!s.client.connected()) {
            RLOG_INFO("TCP", "event=disconnect");
            closeSlot(s);
            continue;
        }
        // Drain any queued outbound bytes before reading inbound, bounded so
        // one congested client can't starve the pass for every slot.
        {
            const int socket = s.client.fd();
            const auto drained = s.sendQueue.drain(
                [&](const uint8_t* bytes, size_t count) -> ptrdiff_t {
                    const int n = ::send(socket, bytes, count, MSG_DONTWAIT);
                    if (n >= 0)
                        return n;
                    return (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) ? -1 : -2;
                },
                TCP_SEND_DRAIN_BYTES_PER_PASS);
            if (drained.fatal) {
                RLOG_INFO("TCP", "event=disconnect reason=send_queue_fatal");
                closeSlot(s);
                continue;
            }
            if (drained.bytesWritten > 0)
                s.lastActivityMs = millis();
        }
        int avail = s.client.available();
        if (avail > 0) {
            // Back-pressure: never read more than the inbound buffer has room
            // for; leftover bytes stay queued in the socket for the next pass.
            size_t free = rinalink::transportInboundFree(s.id);
            size_t toRead = (size_t)avail;
            if (toRead > free)
                toRead = free;
            if (toRead > 0) {
                s.lastActivityMs = millis();
                s.lastInboundMs = millis();
                size_t remaining = toRead;
                while (remaining > 0) {
                    size_t want = remaining > sizeof(buf) ? sizeof(buf) : remaining;
                    int n = s.client.read(buf, (int)want);
                    if (n <= 0)
                        break;
                    transportPushInbound(s.id, buf, (size_t)n);
                    remaining -= (size_t)n;
                }
            }
        } else if (millisElapsed(millis(), s.lastActivityMs, TCP_IDLE_TIMEOUT_MS)) {
            RLOG_INFO("TCP", "event=idle_timeout");
            closeSlot(s);
            continue;
        }
        // Doesn't disconnect and doesn't touch lastActivityMs/idle-disconnect
        // semantics above; just drops a hint LED this peer may still own once
        // it's gone quiet inbound. s.id.slot is the protocol client-table
        // index (the hint owner slot), not this TCP array index.
        if (millisElapsed(millis(), s.lastInboundMs, TCP_HINT_SILENCE_MS))
            clearHintLedOwnedBy(s.id.slot);
    }
}
