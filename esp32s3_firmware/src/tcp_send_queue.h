#pragma once
#include <stddef.h>
#include <stdint.h>
#include <string.h>

// Multi-client audit (docs/RINALINK_PROTOCOL_V1.md §10): replaces the old
// synchronous sendTcpFrame() retry loop (which blocked serviceProtocol() for
// up to 250 ms per unwritable client) with a bounded per-connection byte FIFO
// plus a non-blocking write-or-queue decision. Header-only, no Arduino deps,
// so it is directly testable on host.
namespace rinalink {

// Result of draining the queue toward a socket.
struct DrainResult {
    size_t bytesWritten = 0;
    bool fatal = false;
};

// Bounded byte FIFO ring over a caller-provided buffer. One instance per TCP
// slot; the caller owns the backing storage lifetime.
class TcpSendQueue {
  public:
    void init(uint8_t* buf, size_t cap) {
        buf_ = buf;
        cap_ = cap;
        head_ = 0;
        size_ = 0;
    }

    size_t size() const { return size_; }
    size_t free() const { return cap_ - size_; }
    bool empty() const { return size_ == 0; }

    // Only touched from the loop task: nothing queued for a previous
    // connection on this slot can ever reach a new one.
    void clear() {
        head_ = 0;
        size_ = 0;
    }

    // All-or-nothing: either the whole frame is enqueued, or nothing is, so a
    // partial frame is never left straddling two pushes.
    bool push(const uint8_t* data, size_t len) {
        if (len == 0)
            return true;
        if (!buf_ || len > free())
            return false;
        const size_t tail = (head_ + size_) % cap_;
        const size_t firstRun = cap_ - tail;
        if (firstRun >= len) {
            memcpy(buf_ + tail, data, len);
        } else {
            memcpy(buf_ + tail, data, firstRun);
            memcpy(buf_, data + firstRun, len - firstRun);
        }
        size_ += len;
        return true;
    }

    // Writes contiguous runs from the head until: the write callback signals
    // back-pressure (-1) or a broken socket (-2), the byte budget is spent, or
    // the queue empties. `write` returns bytes accepted, -1 for EAGAIN, -2 for
    // a fatal/broken socket.
    template <typename Write>
    DrainResult drain(Write write, size_t byteBudget) {
        size_t written = 0;
        while (size_ > 0 && written < byteBudget) {
            size_t run = cap_ - head_;
            if (run > size_)
                run = size_;
            const size_t want = byteBudget - written;
            if (run > want)
                run = want;
            const ptrdiff_t n = write(buf_ + head_, run);
            if (n == -2)
                return {written, true};
            if (n <= 0)
                break; // EAGAIN (-1) or spurious 0: resume on the next pass
            head_ = (head_ + static_cast<size_t>(n)) % cap_;
            size_ -= static_cast<size_t>(n);
            written += static_cast<size_t>(n);
            if (static_cast<size_t>(n) < run)
                break; // short write: back off rather than spin
        }
        return {written, false};
    }

  private:
    uint8_t* buf_ = nullptr;
    size_t cap_ = 0;
    size_t head_ = 0;
    size_t size_ = 0;
};

struct TcpSendOutcome {
    bool accepted = false;
    bool mustDisconnect = false;
    size_t bytesWritten = 0;
};

// Pure decision helper used by TcpTransport::send(). `write` has the same
// contract as TcpSendQueue::drain()'s callback (bytes accepted / -1 EAGAIN /
// -2 fatal).
//
// Ordering: once anything is queued, a new frame must never be written ahead
// of it, so a non-empty queue always tries to enqueue the whole frame instead
// of writing directly.
//
// `eventReserve`: an event (isEvent=true) is only actually enqueued when doing
// so would still leave at least `eventReserve` bytes free afterward -- i.e.
// `q.free() >= remaining + eventReserve` -- so a burst of preview/status
// events can never fill the queue so full that a reply/data frame (which must
// never be silently dropped) has no room left. Non-events always use the
// queue's full capacity. A caller not sharing the queue with replies (or not
// caring) can pass 0.
//
// Only wholly unsent events may be dropped from a byte stream: an event that
// writes zero bytes and whose remainder does not fit (either literally, or
// only by eating into the reserve) is dropped cleanly (accepted=false,
// mustDisconnect=false, stream untouched). Anything that put at least one
// byte on the wire but cannot queue its remainder must disconnect --
// leaving half a frame in the stream would corrupt every frame after it. A
// non-event (reply/data) that cannot be fully written+queued must also
// disconnect: it's a bounded resource and failure has to be explicit, never a
// silent partial write. A fatal write always disconnects.
template <typename Write>
TcpSendOutcome tcpSendOrQueue(TcpSendQueue& q, const uint8_t* data, size_t len, bool isEvent, Write write,
                              size_t eventReserve = 0) {
    auto fitsWithReserve = [&](size_t remaining) {
        return !isEvent || q.free() >= remaining + eventReserve;
    };
    if (!q.empty()) {
        if (fitsWithReserve(len) && q.push(data, len))
            return {true, false, 0};
        if (isEvent)
            return {false, false, 0};
        return {false, true, 0};
    }
    const ptrdiff_t n = write(data, len);
    if (n == -2)
        return {false, true, 0};
    const size_t sent = (n > 0) ? static_cast<size_t>(n) : 0;
    if (sent >= len)
        return {true, false, sent};
    const uint8_t* rem = data + sent;
    const size_t remLen = len - sent;
    if (fitsWithReserve(remLen) && q.push(rem, remLen))
        return {true, false, sent};
    if (sent == 0 && isEvent)
        return {false, false, 0};
    return {false, true, sent};
}

} // namespace rinalink
