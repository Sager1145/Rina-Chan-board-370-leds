// c++ -std=c++17 -Wall -Wextra -Werror -Iesp32s3_firmware/src esp32s3_firmware/test/host/stream_transport_test.cpp -o /tmp/rina-stream-test
#include "inbound_frame.h"
#include "tcp_send_queue.h"
#include <algorithm>
#include <cassert>
#include <cstdio>
#include <cstring>
#include <vector>
using namespace rinalink;
using Bytes = std::vector<uint8_t>;
Bytes packet(uint8_t type, uint8_t seq, size_t n) {
    Bytes b{FRAME_MAGIC, type, seq, 0, static_cast<uint8_t>(n), static_cast<uint8_t>(n >> 8)};
    for (size_t i = 0; i < n; ++i) b.push_back(static_cast<uint8_t>(i));
    return b;
}
int main() {
    // Exercise every request family, fragmented/coalesced exactly as either
    // BLE ATT writes or TCP reads can arrive. Concurrent appends cannot steal
    // the buffer space still occupied by undispatched frames.
    const uint8_t types[] = {1,2,3,4,5,6,0x10,0x11,0x20,0x21,0x22,0x23,0x24};
    Bytes stream;
    std::vector<Bytes> expected;
    for (size_t i = 0; i < 1000; ++i) {
        auto b = packet(types[i % 13], static_cast<uint8_t>(i), i % 257);
        stream.insert(stream.end(), b.begin(), b.end());
        expected.push_back(b);
    }
    uint8_t inbound[INBOUND_BUFFER_BYTES] = {}, frame[FRAME_HEADER_BYTES + MAX_PAYLOAD_BYTES];
    size_t length = 0, input = 0, output = 0;
    size_t oversizedRemaining = 0;
    for (size_t pass = 0; output < expected.size(); ++pass) {
        assert(pass < 10000);
        auto append = [&] {
            const size_t n = std::min({stream.size() - input, INBOUND_BUFFER_BYTES - length, 1 + pass % 511});
            std::copy_n(stream.data() + input, n, inbound + length);
            length += n; input += n;
        };
        append();
        for (int budget = 0; budget < 8; ++budget) {
            const auto popped = popInboundFrame(inbound, length, frame, oversizedRemaining);
            assert(!popped.oversized);
            if (!popped.frameBytes) break;
            assert(Bytes(frame, frame + popped.frameBytes) == expected.at(output++));
            append(); // mimics RX while the main task dispatches the prior frame
        }
    }
    assert(length == 0);
    auto maxFrame = packet(0x21, 7, MAX_PAYLOAD_BYTES);
    std::copy(maxFrame.begin(), maxFrame.end() - 1, inbound);
    length = maxFrame.size() - 1;
    assert(popInboundFrame(inbound, length, frame, oversizedRemaining).frameBytes == 0 &&
           length == maxFrame.size() - 1);
    inbound[length++] = maxFrame.back();
    assert(popInboundFrame(inbound, length, frame, oversizedRemaining).frameBytes == maxFrame.size() &&
           length == 0);

    // Rejected payload is discarded as an opaque byte count, including a
    // frame-shaped run inside it. A following frame remains parseable.
    auto good = packet(6, 1, 0);
    auto hidden = packet(0x10, 99, 47);
    Bytes oversized{FRAME_MAGIC, 0x21, 44, 0, 0x68, 0x10}; // 4200 bytes
    Bytes body(4200, 0);
    std::copy(hidden.begin(), hidden.end(), body.begin() + 100);
    oversized.insert(oversized.end(), body.begin(), body.end());
    oversized.insert(oversized.end(), good.begin(), good.end());
    size_t oversizedInput = 0;
    bool rejected = false;
    while (oversizedInput < oversized.size() || length > 0) {
        const size_t n = std::min(oversized.size() - oversizedInput,
                                  INBOUND_BUFFER_BYTES - length);
        std::copy_n(oversized.data() + oversizedInput, n, inbound + length);
        oversizedInput += n;
        length += n;
        const auto popped = popInboundFrame(inbound, length, frame, oversizedRemaining);
        rejected = rejected || (popped.oversized && popped.rejectedSeq == 44);
        if (popped.frameBytes) {
            assert(Bytes(frame, frame + popped.frameBytes) == good);
            break;
        }
    }
    assert(rejected && oversizedRemaining == 0);

    const Bytes garbage{0, 1, 2, 3};
    std::copy(garbage.begin(), garbage.end(), inbound);
    std::copy(good.begin(), good.end(), inbound + garbage.size());
    length = garbage.size() + good.size();
    assert(popInboundFrame(inbound, length, frame, oversizedRemaining).frameBytes == good.size() &&
           length == 0);
    auto data = packet(0x90, 1, 100);

    // --- TcpSendQueue: all-or-nothing push ------------------------------------------
    {
        uint8_t buf[16];
        TcpSendQueue q;
        q.init(buf, sizeof(buf));
        uint8_t ten[10] = {0};
        assert(q.push(ten, 10));
        assert(q.size() == 10 && q.free() == 6);
        uint8_t seven[7] = {0};
        assert(!q.push(seven, 7)); // doesn't fit; must not partially enqueue
        assert(q.size() == 10);    // untouched
        uint8_t six[6] = {1, 2, 3, 4, 5, 6};
        assert(q.push(six, 6));
        assert(q.size() == 16 && q.free() == 0);
    }

    // --- FIFO order across wrap-around -----------------------------------------------
    {
        uint8_t buf[8];
        TcpSendQueue q;
        q.init(buf, sizeof(buf));
        uint8_t a[5] = {1, 2, 3, 4, 5};
        assert(q.push(a, 5));
        Bytes drained;
        auto drainAll = [&](TcpSendQueue& queue) {
            auto r = queue.drain([&](const uint8_t* p, size_t n) -> ptrdiff_t {
                drained.insert(drained.end(), p, p + n);
                return static_cast<ptrdiff_t>(n);
            }, 1024);
            assert(!r.fatal);
        };
        // Drain 3 of the 5, then push more so the ring wraps around the end.
        {
            auto r = q.drain([&](const uint8_t* p, size_t n) -> ptrdiff_t {
                size_t take = std::min<size_t>(n, 3);
                drained.insert(drained.end(), p, p + take);
                return static_cast<ptrdiff_t>(take);
            }, 3);
            assert(!r.fatal && r.bytesWritten == 3);
        }
        uint8_t b[6] = {6, 7, 8, 9, 10, 11};
        assert(q.push(b, 6)); // wraps: 2 remaining of a[] + all of b[]
        drainAll(q);
        Bytes expect{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11};
        assert(drained == expect);
        assert(q.empty());
    }

    // --- drain stops at EAGAIN and resumes --------------------------------------------
    {
        uint8_t buf[32];
        TcpSendQueue q;
        q.init(buf, sizeof(buf));
        uint8_t payload[10] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 9};
        assert(q.push(payload, 10));
        bool eagainNow = true;
        auto write = [&](const uint8_t* p, size_t n) -> ptrdiff_t {
            if (eagainNow) return -1;
            (void)p;
            return static_cast<ptrdiff_t>(n);
        };
        auto r1 = q.drain(write, 1024);
        assert(!r1.fatal && r1.bytesWritten == 0 && q.size() == 10);
        eagainNow = false;
        auto r2 = q.drain(write, 1024);
        assert(!r2.fatal && r2.bytesWritten == 10 && q.empty());
    }

    // --- drain honours the byte budget --------------------------------------------
    {
        uint8_t buf[32];
        TcpSendQueue q;
        q.init(buf, sizeof(buf));
        uint8_t payload[20];
        for (int i = 0; i < 20; ++i) payload[i] = static_cast<uint8_t>(i);
        assert(q.push(payload, 20));
        auto r = q.drain([](const uint8_t*, size_t n) -> ptrdiff_t { return static_cast<ptrdiff_t>(n); }, 7);
        assert(!r.fatal && r.bytesWritten == 7 && q.size() == 13);
    }

    // --- fatal propagates --------------------------------------------------------
    {
        uint8_t buf[16];
        TcpSendQueue q;
        q.init(buf, sizeof(buf));
        uint8_t payload[4] = {1, 2, 3, 4};
        assert(q.push(payload, 4));
        auto r = q.drain([](const uint8_t*, size_t) -> ptrdiff_t { return -2; }, 1024);
        assert(r.fatal && r.bytesWritten == 0);
    }

    // --- tcpSendOrQueue: full direct write -> accepted, queue stays empty ------------
    {
        uint8_t buf[64];
        TcpSendQueue q;
        q.init(buf, sizeof(buf));
        Bytes sent;
        auto outcome = tcpSendOrQueue(q, data.data(), data.size(), false,
            [&](const uint8_t* p, size_t n) -> ptrdiff_t { sent.insert(sent.end(), p, p + n); return static_cast<ptrdiff_t>(n); });
        assert(outcome.accepted && !outcome.mustDisconnect && outcome.bytesWritten == data.size());
        assert(q.empty());
        assert(sent == data);
    }

    // --- tcpSendOrQueue: partial direct write -> remainder queued, later drain completes it ---
    {
        uint8_t buf[512];
        TcpSendQueue q;
        q.init(buf, sizeof(buf));
        Bytes sent;
        auto outcome = tcpSendOrQueue(q, data.data(), data.size(), false,
            [&](const uint8_t* p, size_t n) -> ptrdiff_t {
                size_t take = std::min<size_t>(n, 30);
                sent.insert(sent.end(), p, p + take);
                return static_cast<ptrdiff_t>(take);
            });
        assert(outcome.accepted && !outcome.mustDisconnect && outcome.bytesWritten == 30);
        assert(q.size() == data.size() - 30);
        auto r = q.drain([&](const uint8_t* p, size_t n) -> ptrdiff_t { sent.insert(sent.end(), p, p + n); return static_cast<ptrdiff_t>(n); }, 1024);
        assert(!r.fatal && q.empty());
        assert(sent == data);
    }

    // --- event that cannot fit at all -> dropped, nothing written, queue untouched ---
    {
        uint8_t buf[16];
        TcpSendQueue q;
        q.init(buf, sizeof(buf));
        uint8_t already[10] = {0};
        assert(q.push(already, 10)); // queue non-empty: direct write must not happen
        bool writeCalled = false;
        auto outcome = tcpSendOrQueue(q, data.data(), data.size(), true,
            [&](const uint8_t*, size_t) -> ptrdiff_t { writeCalled = true; return 0; });
        assert(!outcome.accepted && !outcome.mustDisconnect && outcome.bytesWritten == 0);
        assert(!writeCalled); // ordering: queue non-empty means never write ahead of it
        assert(q.size() == 10); // untouched by the dropped event
    }

    // --- event partially written and remainder does not fit -> mustDisconnect -------
    {
        uint8_t buf[16];
        TcpSendQueue q;
        q.init(buf, sizeof(buf));
        auto outcome = tcpSendOrQueue(q, data.data(), data.size(), true,
            [&](const uint8_t*, size_t) -> ptrdiff_t { return 5; }); // partial write, queue too small for remainder
        assert(!outcome.accepted && outcome.mustDisconnect && outcome.bytesWritten == 5);
    }

    // --- reply (non-event) that does not fit -> mustDisconnect -----------------------
    {
        uint8_t buf[16];
        TcpSendQueue q;
        q.init(buf, sizeof(buf));
        auto outcome = tcpSendOrQueue(q, data.data(), data.size(), false,
            [&](const uint8_t*, size_t) -> ptrdiff_t { return 0; });
        assert(!outcome.accepted && outcome.mustDisconnect);
    }

    // --- ordering: non-empty queue never lets a new frame jump ahead ------------------
    {
        uint8_t buf[256];
        TcpSendQueue q;
        q.init(buf, sizeof(buf));
        uint8_t first[10] = {9, 9, 9, 9, 9, 9, 9, 9, 9, 9};
        assert(q.push(first, 10));
        bool writeCalled = false;
        auto outcome = tcpSendOrQueue(q, data.data(), data.size(), false,
            [&](const uint8_t*, size_t n) -> ptrdiff_t { writeCalled = true; return static_cast<ptrdiff_t>(n); });
        assert(outcome.accepted && !writeCalled); // enqueued behind `first`, never written directly
        Bytes drained;
        auto r = q.drain([&](const uint8_t* p, size_t n) -> ptrdiff_t { drained.insert(drained.end(), p, p + n); return static_cast<ptrdiff_t>(n); }, 4096);
        assert(!r.fatal);
        Bytes expect(first, first + 10);
        expect.insert(expect.end(), data.begin(), data.end());
        assert(drained == expect);
    }

    // --- tcpSendOrQueue: eventReserve leaves headroom for replies -------------------
    {
        // Capacity fits the payload exactly; a nonzero eventReserve means an
        // event's remainder (after a fully-EAGAIN direct write) no longer fits,
        // even though the queue is otherwise empty and technically has room for
        // the bytes themselves.
        uint8_t payload[50];
        for (int i = 0; i < 50; ++i) payload[i] = static_cast<uint8_t>(i);
        auto alwaysEagain = [](const uint8_t*, size_t) -> ptrdiff_t { return -1; };

        {
            uint8_t buf[50];
            TcpSendQueue q;
            q.init(buf, sizeof(buf));
            auto outcome = tcpSendOrQueue(q, payload, sizeof(payload), /*isEvent=*/true, alwaysEagain, /*eventReserve=*/10);
            assert(!outcome.accepted && !outcome.mustDisconnect && outcome.bytesWritten == 0);
            assert(q.empty()); // dropped whole; queue untouched
        }
        // A same-size, same-capacity reply (isEvent=false) ignores the reserve
        // and is queued in full.
        {
            uint8_t buf[50];
            TcpSendQueue q;
            q.init(buf, sizeof(buf));
            auto outcome = tcpSendOrQueue(q, payload, sizeof(payload), /*isEvent=*/false, alwaysEagain, /*eventReserve=*/10);
            assert(outcome.accepted && !outcome.mustDisconnect);
            assert(q.size() == sizeof(payload));
        }
        // Same setup but with a queue already non-empty: an event that would
        // fit the free space but not free-space-minus-reserve is still dropped
        // without ever attempting to push it.
        {
            uint8_t buf[80];
            TcpSendQueue q;
            q.init(buf, sizeof(buf));
            uint8_t already[20] = {0};
            assert(q.push(already, sizeof(already))); // free() == 60 now
            auto outcome = tcpSendOrQueue(q, payload, sizeof(payload), /*isEvent=*/true,
                [](const uint8_t*, size_t) -> ptrdiff_t { return 0; }, /*eventReserve=*/15);
            // remaining(50) + reserve(15) = 65 > free(60): dropped.
            assert(!outcome.accepted && !outcome.mustDisconnect && outcome.bytesWritten == 0);
            assert(q.size() == sizeof(already)); // untouched
        }
    }

    std::puts("Stream transport: 1000 mixed frames, fragmented maximum frame, resync, and TcpSendQueue/tcpSendOrQueue scenarios passed");
}
