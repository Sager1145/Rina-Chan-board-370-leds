#!/usr/bin/env python3
"""Multi-client audit regression (docs/RINALINK_PROTOCOL_V1.md §10): two
TestClients dispatched through the REAL protocol.cpp handlers, proving that a
request whose base content/target/generation went stale between two clients
is rejected with no side effects, instead of silently executing against
content it never saw.
"""
from pathlib import Path
import os
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[3]
FW = ROOT / 'esp32s3_firmware'
HARNESS = ROOT / 'docs/stress-20260912-211559/tools/firmware'


def check(condition: bool, message: str) -> None:
    if not condition:
        raise AssertionError(message)


def test_send_queue_cleared_on_every_reuse_path() -> None:
    """Nothing queued for a closed/replaced connection may reach whatever
    claims that TCP slot next (docs/RINALINK_PROTOCOL_V1.md §10)."""
    src = (FW / 'src' / 'transport_tcp.cpp').read_text()

    close_start = src.index('void closeSlot(TcpSlot& s) {')
    close_body = src[close_start:src.index('\n}', close_start)]
    check('sendQueue.clear()' in close_body, 'closeSlot() must clear the send queue')

    accept_start = src.index('// Accept a new client into a free slot.')
    accept_body = src[accept_start:src.index('uint8_t buf[512];', accept_start)]
    check('sendQueue.clear()' in accept_body, 'the TCP accept path must clear the send queue before reuse')

    disconnect_start = src.index('void disconnect(ClientId id) override {')
    disconnect_body = src[disconnect_start:src.index('\n    }', disconnect_start)]
    check('sendQueue.clear()' in disconnect_body, 'TcpTransport::disconnect() must clear the send queue')

    send_start = src.index('const auto outcome = tcpSendOrQueue(')
    send_call = src[send_start:src.index('if (outcome.mustDisconnect)', send_start)]
    check('FRAME_HEADER_BYTES' in send_call and 'MAX_PAYLOAD_BYTES' in send_call,
          'TcpTransport::send() must pass an eventReserve to tcpSendOrQueue')

    print('test_send_queue_cleared_on_every_reuse_path: OK')


test_send_queue_cleared_on_every_reuse_path()

with tempfile.TemporaryDirectory(prefix='rina-multiclient-protocol-') as directory:
    sandbox = Path(directory)
    harness = sandbox / 'tools/firmware'
    harness.mkdir(parents=True)
    shutil.copytree(HARNESS / 'stress_fakes', harness / 'stress_fakes')
    for name in ('stress_build.sh', 'stress_common.h'):
        shutil.copy2(HARNESS / name, harness / name)
    os.symlink(FW / 'src', sandbox / 'src')
    os.symlink(FW / '.pio', sandbox / '.pio')
    source = harness / 'multiclient.cpp'
    source.write_text(r'''
#include "../../src/protocol.cpp"
#include "stress_common.h"
#include <cassert>

const char* boardBootId() { return "test-boot"; }
bool isBrightnessButtonCode(const String&) { return false; }

static std::string gRoot;
static uint8_t gSeq = 1;
static uint8_t nextSeq() { if (++gSeq == 0) gSeq = 1; return gSeq; }

struct Rep {
    uint8_t type; std::string body;
    Rep(uint8_t t, std::string b) : type(t), body(std::move(b)) {}
    Rep(const std::pair<uint8_t, std::string>& p) : type(p.first), body(p.second) {}
    int code() const { return type == 0xFF ? (parse(body)["code"] | 0) : 0; }
    std::string error() const { return type == 0xFF ? std::string(parse(body)["error"] | "") : ""; }
    bool ok() const { return type != 0xFF && type != 0; }
};
static Rep req(TestClient& c, uint8_t type, const Bytes& p) { auto r = c.request(type, nextSeq(), p); return {r.first, r.second}; }
static Rep begin(TestClient& c, const std::string& j) { return req(c, 0x20, bytesOf(j)); }
static Rep chunkb(TestClient& c, uint32_t off, const uint8_t* d, size_t n) {
    Bytes p{static_cast<uint8_t>(off), static_cast<uint8_t>(off >> 8), static_cast<uint8_t>(off >> 16), static_cast<uint8_t>(off >> 24)};
    p.insert(p.end(), d, d + n);
    return req(c, 0x21, p);
}
static Rep endb(TestClient& c, const std::string& j = "{}") { return req(c, 0x22, bytesOf(j)); }
static Rep cmd(TestClient& c, const std::string& j) { return req(c, 0x01, bytesOf(j)); }
static Rep status(TestClient& c, bool lite = false) { return req(c, 0x02, bytesOf(lite ? std::string("{\"lite\":true}") : std::string())); }

// ---- saved faces documents (mirrors stress_f5_f7_blob.cpp) -----------------------
static std::string faceJson(unsigned i, const std::string& type, size_t nameLen, int order = -1) {
    std::string s = "{\"id\":\"" + std::string(type == "default" ? "face_" : "custom_") + std::to_string(i) + "\",\"name\":\"" + std::string(nameLen, 'n') + "\",\"type\":\"" + type +
                    "\",\"order\":" + std::to_string(order < 0 ? static_cast<int>(i) : order) + ",\"frameBytes\":[";
    for (int k = 0; k < 47; ++k) s += std::to_string(k == 46 ? (i & 3) : ((i * 7 + k) & 0xFF)) + (k < 46 ? "," : "");
    return s + "]}";
}
static std::string facesDoc(unsigned n, size_t nameLen = 8) {
    std::string s = "{\"category\":\"unified_saved_faces\",\"faces\":[";
    for (unsigned i = 1; i <= n; ++i) s += faceJson(i, i == 1 ? "default" : "custom", nameLen) + (i < n ? "," : "");
    return s + "]}";
}
static const std::string facesPath() { return gRoot + "/resources/saved_faces.json"; }
static std::string faceName(const std::string& id) {
    DynamicJsonDocument d(65536);
    deserializeJson(d, readFile(facesPath()));
    for (JsonObject f : d["faces"].as<JsonArray>())
        if (id == (const char*)(f["id"] | ""))
            return std::string(f["name"] | "");
    return "<missing>";
}
static Rep uploadFacesBegin(TestClient& c, const std::string& doc, const std::string& extra = "") {
    return begin(c, "{\"kind\":\"faces\",\"totalBytes\":" + std::to_string(doc.size()) + extra + "}");
}
static Rep uploadFacesChunkEnd(TestClient& c, const std::string& doc, size_t chunkBytes = 4000) {
    for (size_t off = 0; off < doc.size(); off += chunkBytes) {
        Rep r = chunkb(c, static_cast<uint32_t>(off), reinterpret_cast<const uint8_t*>(doc.data()) + off, std::min(chunkBytes, doc.size() - off));
        if (!r.ok()) return r;
    }
    return endb(c);
}
static void seedFaces(unsigned n, size_t nameLen = 8) {
    writeFile(facesPath(), facesDoc(n, nameLen));
    loadSavedFaces(false);
}
static int indexOfFaceId(const std::string& id) {
    for (uint16_t i = 0; i < runtimeAutoFaceCount(); ++i)
        if (id == std::string(runtimeAutoFaces()[i].id.c_str()))
            return static_cast<int>(i);
    return -1;
}

// The packed-frames `scroll` blob kind no longer exists; uploads use one
// `scroll_bitmap` (width 80 -> stride 10, 18 rows = 180 bytes), whose frame
// count is derived from the width. `n` is kept only for call-site readability.
static Rep uploadScroll(TestClient& c, size_t n, const std::string& timelineId) {
    (void)n;
    Bytes bm(180, 0);
    Rep b = begin(c, "{\"kind\":\"scroll_bitmap\",\"width\":80,\"rows\":18,\"totalBytes\":180,\"intervalMs\":50,\"timelineId\":\"" + timelineId + "\"}");
    if (!b.ok()) return b;
    Rep r = chunkb(c, 0, bm.data(), bm.size());
    if (!r.ok()) return r;
    return endb(c);
}

int main(int argc, char** argv) {
    gRoot = argc > 1 ? argv[1] : "/tmp/rina-multiclient-fs";
    resetFakeFs(gRoot);
    protocolBegin();
    initRuntimeScrollFrameBuffer();
    runtimeFsMounted() = true;
    seedFaces(3);

    FakeTransport T(rinalink::Carrier::Tcp);
    TestClient A, B;
    assert(A.connect(T));
    assert(B.connect(T));

    // ---- (a) B mutates while A's full-replace faces upload is staged, mid-chunks ----
    {
        const std::string doc = facesDoc(3, 12); // renames encoded via name length only
        Rep b = uploadFacesBegin(A, doc);
        assert(b.ok() && g_clients[A.id.slot].blob.kind == BlobKind::Faces);
        const uint32_t genAtBegin = savedFacesGeneration();
        // Small chunkBytes so the upload spans several BLOB_CHUNKs, and B's
        // face_rename lands partway through -- not just before the first byte.
        constexpr size_t kChunkBytes = 200;
        assert(doc.size() > kChunkBytes * 2); // sanity: this really spans multiple chunks
        size_t off = 0;
        bool renamedMidway = false;
        while (off < doc.size()) {
            const size_t n = std::min(kChunkBytes, doc.size() - off);
            Rep r = chunkb(A, static_cast<uint32_t>(off), reinterpret_cast<const uint8_t*>(doc.data()) + off, n);
            assert(r.ok());
            off += n;
            if (!renamedMidway && off < doc.size()) {
                Rep rn = cmd(B, "{\"cmd\":\"face_rename\",\"payload\":{\"id\":\"custom_2\",\"name\":\"renamed-by-b\"}}");
                assert(rn.ok());
                assert(savedFacesGeneration() == genAtBegin + 1);
                renamedMidway = true;
            }
        }
        assert(renamedMidway); // the interleave actually happened between chunks, not before/after
        Rep e = endb(A);
        assert(e.type == 0xFF && e.code() == 409 && e.error() == "faces_conflict");
        assert(savedFacesGeneration() == genAtBegin + 1); // B's write is the only one that landed
        assert(faceName("custom_2") == "renamed-by-b"); // survives A's rejected overwrite
        assert(g_clients[A.id.slot].blob.kind == BlobKind::None); // resetBlob on conflict
        puts("MC-A-FACES-CONFLICT-AT-END: OK");
    }

    // ---- (b) stale/mismatched expectedGen + expectedBootId at BLOB_BEGIN ------------
    {
        const uint32_t gen = savedFacesGeneration();
        const std::string doc = facesDoc(3, 12);
        Rep stale = uploadFacesBegin(A, doc, ",\"expectedGen\":" + std::to_string(gen - 1) + ",\"expectedBootId\":\"test-boot\"");
        assert(stale.type == 0xFF && stale.code() == 409 && stale.error() == "faces_conflict");
        assert(g_clients[A.id.slot].blob.kind == BlobKind::None && g_clients[A.id.slot].blob.facesBuf == nullptr);

        Rep wrongBoot = uploadFacesBegin(A, doc, ",\"expectedGen\":" + std::to_string(gen) + ",\"expectedBootId\":\"other-boot\"");
        assert(wrongBoot.type == 0xFF && wrongBoot.code() == 409 && wrongBoot.error() == "boot_mismatch");
        assert(g_clients[A.id.slot].blob.kind == BlobKind::None && g_clients[A.id.slot].blob.facesBuf == nullptr);
        puts("MC-B-FACES-BEGIN-PRECONDITION: OK");
    }

    // ---- (c) matching expectedGen succeeds and reply carries the new gen ------------
    {
        const uint32_t gen = savedFacesGeneration();
        const std::string doc = facesDoc(3, 20);
        Rep b = uploadFacesBegin(A, doc, ",\"expectedGen\":" + std::to_string(gen) + ",\"expectedBootId\":\"test-boot\"");
        assert(b.ok());
        Rep e = uploadFacesChunkEnd(A, doc);
        assert(e.type == 0xA2); // BLOB_END reply
        auto d = parse(e.body);
        assert((d["gen"] | 0u) == gen + 1);
        assert(savedFacesGeneration() == gen + 1);
        puts("MC-C-FACES-BEGIN-MATCH-GEN: OK");
    }

    // ---- (d) apply_saved_face by id, validation before side effects -----------------
    {
        // B reorders (ids unchanged, positions/order change).
        Rep ro = cmd(B, "{\"cmd\":\"face_reorder\",\"payload\":{\"ids\":[\"custom_3\",\"face_1\",\"custom_2\"]}}");
        assert(ro.ok());
        int want = indexOfFaceId("custom_3");
        assert(want >= 0);
        Rep applied = cmd(A, "{\"cmd\":\"apply_saved_face\",\"payload\":{\"id\":\"custom_3\"}}");
        assert(applied.ok());
        assert(runtimeState().autoFaceIndex == static_cast<uint16_t>(want));
        puts("MC-D-APPLY-BY-ID-RESOLVES-CURRENT-INDEX: OK");

        // Unknown id -> 404, and scroll/mode state is untouched.
        assert(uploadScroll(A, 5, "tl-d").ok());
        assert(startFirmwareScroll(50, 20));
        setMode("auto", false);
        const bool activeBefore = scrollSessionSnapshot().firmwareScrollActive;
        const String modeBefore = runtimeState().mode;
        Rep unknown = cmd(A, "{\"cmd\":\"apply_saved_face\",\"payload\":{\"id\":\"does-not-exist\"}}");
        assert(unknown.type == 0xFF && unknown.code() == 404 && unknown.error() == "face_not_found");
        assert(scrollSessionSnapshot().firmwareScrollActive == activeBefore);
        assert(runtimeState().mode == modeBefore);
        puts("MC-D-APPLY-BY-ID-UNKNOWN-404-NO-SIDE-EFFECTS: OK");

        // Stale expectedGen -> 409 faces_conflict, same no-side-effect guarantee.
        const uint32_t gen = savedFacesGeneration();
        Rep stale = cmd(A, "{\"cmd\":\"apply_saved_face\",\"payload\":{\"id\":\"custom_2\",\"expectedGen\":" +
                            std::to_string(gen - 1) + ",\"expectedBootId\":\"test-boot\"}}");
        assert(stale.type == 0xFF && stale.code() == 409 && stale.error() == "faces_conflict");
        assert(scrollSessionSnapshot().firmwareScrollActive == activeBefore);
        assert(runtimeState().mode == modeBefore);
        stopFirmwareScroll(false, true, false);

        // Legacy index-only request still works.
        Rep legacy = cmd(A, "{\"cmd\":\"apply_saved_face\",\"payload\":{\"index\":0}}");
        assert(legacy.ok());
        assert(runtimeState().autoFaceIndex == 0);
        puts("MC-D-APPLY-BY-INDEX-LEGACY: OK");
    }

    // ---- (e) group_start optional timelineId --------------------------------------
    {
        assert(uploadScroll(A, 4, "tl-e").ok());
        Rep mismatch = cmd(A, "{\"cmd\":\"group_start\",\"payload\":{\"bootId\":\"test-boot\",\"atUs\":1000,\"intervalMs\":50,\"startFrame\":0,\"timelineId\":\"not-tl-e\"}}");
        assert(mismatch.type == 0xFF && mismatch.code() == 409 && mismatch.error() == "timeline_mismatch");
        assert(!scrollSessionSnapshot().groupTimed);

        Rep match = cmd(A, "{\"cmd\":\"group_start\",\"payload\":{\"bootId\":\"test-boot\",\"atUs\":1000,\"intervalMs\":50,\"startFrame\":0,\"timelineId\":\"tl-e\"}}");
        assert(match.ok());
        assert(scrollSessionSnapshot().groupTimed);
        scrollSessionExitGroupTimed();

        Rep legacy = cmd(A, "{\"cmd\":\"group_start\",\"payload\":{\"bootId\":\"test-boot\",\"atUs\":2000,\"intervalMs\":50,\"startFrame\":0}}");
        assert(legacy.ok());
        assert(scrollSessionSnapshot().groupTimed);
        scrollSessionExitGroupTimed();
        puts("MC-E-GROUP-START-TIMELINE-ID: OK");
    }

    // ---- (f) GET_STATUS renderer.facesGen ------------------------------------------
    {
        Rep s1 = status(A);
        assert(s1.ok());
        auto d1 = parse(s1.body);
        assert((d1["renderer"]["facesGen"] | 0xFFFFFFFFu) == savedFacesGeneration());
        const uint32_t before = d1["renderer"]["facesGen"] | 0u;
        Rep rn = cmd(B, "{\"cmd\":\"face_rename\",\"payload\":{\"id\":\"custom_2\",\"name\":\"bump-gen\"}}");
        assert(rn.ok());
        Rep s2 = status(A);
        auto d2 = parse(s2.body);
        const uint32_t after = d2["renderer"]["facesGen"] | 0u;
        assert(after == before + 1 && after == savedFacesGeneration());
        puts("MC-F-STATUS-FACESGEN: OK");
    }

    // ---- (g) get_info caps ----------------------------------------------------------
    {
        Rep info = cmd(A, "{\"cmd\":\"get_info\"}");
        assert(info.ok());
        auto d = parse(info.body);
        bool hasFacesGen = false, hasGroupTimeline = false;
        for (JsonVariant v : d["caps"].as<JsonArray>()) {
            std::string s = v.as<std::string>();
            if (s == "faces_gen") hasFacesGen = true;
            if (s == "group_timeline") hasGroupTimeline = true;
        }
        assert(hasFacesGen && hasGroupTimeline);
        puts("MC-G-GET-INFO-CAPS: OK");
    }

    puts("Multi-client audit: faces gen preconditions, apply_saved_face by id, group_start timelineId and status/caps passed");
}
''')
    binary = sandbox / 'multiclient'
    subprocess.run(['bash', str(harness / 'stress_build.sh'), str(source), str(binary), 'asan'], check=True)
    subprocess.run([str(binary)], check=True)
