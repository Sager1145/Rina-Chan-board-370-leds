// Regression cases for the firmware defects found by the 2026-11-12 real-board
// run. Built by audit_repairs_test.py like fix44_protocol_cases.cpp; run with
//   python3 test/host/board_findings_test.py
#include "protocol.cpp"
#include "scroll.cpp"
#include "main.cpp"
#include "stress_common.h"
#include <WiFi.h>

static void require(bool condition, const char* message) {
    if (!condition) { std::cerr << "FAIL: " << message << '\n'; std::exit(1); }
}

extern bool g_fakeButtonHandled; // fake runButtonAction's result

static const uint8_t kCmdReply = msg::CMD | 0x80;

// A rejected command must say why: the app maps the text to a message.
static void errorText() {
    FakeTransport carrier; TestClient client; require(client.connect(carrier), "client connected");
    const String before = runtimeState().mode;
    const auto reply = client.cmd(1, "{\"cmd\":\"set_mode\",\"mode\":\"bogus\"}");
    require(reply.first == msg::ERR, "invalid mode is rejected");
    const auto doc = parse(reply.second);
    require(doc["code"] == 400 && doc["error"] == "invalid mode", "set_mode ERR carries 'invalid mode'");
    require(runtimeState().mode == before, "rejected mode changes nothing");

    g_fakeButtonHandled = false;
    const auto buttonReply = client.cmd(2, "{\"cmd\":\"button\",\"button\":\"B9\"}");
    g_fakeButtonHandled = true;
    require(buttonReply.first == msg::ERR, "unhandled button is rejected");
    const auto button = parse(buttonReply.second);
    require(button["code"] == 400 && button["error"] == "button action failed", "unhandled button says why");

    // A stored face the renderer refuses: unused bits set in its last byte.
    runtimeFsMounted() = true;
    DynamicJsonDocument library(4096); library["category"] = "unified_saved_faces";
    auto face = library.createNestedArray("faces").createNestedObject();
    face["id"] = "default1"; face["type"] = "default"; face["name"] = "Face"; face["order"] = 1;
    auto frame = face.createNestedArray("frameBytes"); for (unsigned b = 0; b < FRAME_BYTES; ++b) frame.add(0);
    String error;
    require(writeSavedFaces(library.as<JsonVariant>(), error) != 0 && ensureSavedFacesLoaded(), "library loaded");
    runtimeAutoFaces()[0].frameBits[FRAME_BYTES - 1] = 0xFF;
    uint8_t seq = 3;
    for (const char* payload : {"{\"id\":\"default1\"}", "{\"index\":0}"}) {
        const auto applyReply = client.cmd(seq++,
            std::string("{\"cmd\":\"apply_saved_face\",\"payload\":") + payload + "}");
        require(applyReply.first == msg::ERR, "unrenderable face is rejected");
        const auto apply = parse(applyReply.second);
        require(apply["code"] == 400 && apply["error"] == "saved face apply failed", "failed apply says why");
    }
}

static unsigned scanEvents(TestClient& client) {
    unsigned count = 0;
    for (const auto& frame : client.take()) count += frame.type == msg::EV_WIFI_SCAN;
    return count;
}

static bool requestScan(TestClient& client, uint8_t seq) {
    return client.cmd(seq, "{\"cmd\":\"wifi_scan\"}").first == kCmdReply;
}

static void finishScan(int result = 0) { WiFi.scanResult = result; wifiManagerService(); }

static bool anyRequester() {
    for (bool requested : g_wifiScanRequester)
        if (requested) return true;
    return false;
}

// A second client joining a running scan must not take the result from the first.
static void scanShared() {
    wifiManagerSetMode("off");
    FakeTransport carrier; TestClient a, b, c;
    require(a.connect(carrier) && b.connect(carrier) && c.connect(carrier), "three clients connected");
    require(requestScan(a, 1), "first client starts the scan");
    require(wifiManagerScanInProgress() && requestScan(b, 1), "second client joins the running scan");
    finishScan(); serviceProtocol();
    require(scanEvents(a) == 1, "first requester receives the result");
    require(scanEvents(b) == 1, "second requester receives the result");
    require(scanEvents(c) == 0, "a client that did not ask is not sent the result");
    serviceProtocol();
    require(scanEvents(a) == 0 && scanEvents(b) == 0 && !anyRequester(), "each requester is sent it once");

    // A failed scan still completes for every requester (empty list) and leaves
    // nobody registered for the next scan.
    require(requestScan(a, 2) && requestScan(b, 2), "both request again");
    finishScan(WIFI_SCAN_FAILED); serviceProtocol();
    require(scanEvents(a) == 1 && scanEvents(b) == 1 && !anyRequester(), "failed scan releases every requester");
    require(requestScan(c, 3), "next scan requested by the third client");
    finishScan(); serviceProtocol();
    require(scanEvents(c) == 1 && scanEvents(a) == 0 && scanEvents(b) == 0, "earlier requesters are not stale");

    // A scan that cannot start registers nobody.
    WiFi.scanStartResult = WIFI_SCAN_FAILED;
    const auto reply = a.cmd(4, "{\"cmd\":\"wifi_scan\"}");
    require(reply.first == msg::ERR && parse(reply.second)["code"] == 500 && !anyRequester(),
            "start failure is an error and registers no requester");
}

// Requesters leaving: the others keep their claim and nothing is re-sent.
static void scanLeave() {
    wifiManagerSetMode("off");
    FakeTransport carrier; TestClient a, b, c;
    require(a.connect(carrier) && b.connect(carrier) && c.connect(carrier), "three clients connected");
    int dropSlot = -1;
    carrier.dropHook = [&](uint8_t slot, const uint8_t* d, size_t, bool isEvent) {
        return isEvent && slot == dropSlot && d[1] == msg::EV_WIFI_SCAN;
    };

    // One of two requesters leaves mid-scan: still delivered to the other only.
    require(requestScan(a, 1) && requestScan(b, 1), "two clients request one scan");
    rinalink::transportUnregisterClient(a.id); serviceProtocol();
    require(g_wifiScanRequester[b.id.slot], "remaining requester keeps its claim");
    finishScan(); serviceProtocol();
    require(scanEvents(b) == 1 && scanEvents(c) == 0, "remaining requester gets it; no broadcast");

    // A back-pressured requester leaves after the other one was served: the
    // result is neither broadcast nor sent to the served requester again.
    TestClient d; require(d.connect(carrier), "fourth client connected");
    require(requestScan(d, 2) && requestScan(b, 2), "two clients request the next scan");
    dropSlot = d.id.slot; finishScan(); serviceProtocol();
    require(scanEvents(b) == 1 && g_wifiScanRequester[d.id.slot], "served one gets it; dropped one stays owed");
    rinalink::transportUnregisterClient(d.id);
    unsigned toB = 0, toC = 0;
    for (int pass = 0; pass < 3; ++pass) { serviceProtocol(); toB += scanEvents(b); toC += scanEvents(c); }
    require(toB == 0 && toC == 0 && !anyRequester(), "delivered result is not handed out again");
}

int main(int argc, char** argv) {
    require(argc == 3, "case and isolated filesystem required"); resetFakeFs(argv[2]);
    initRuntimeScrollFrameBuffer(); protocolBegin(); const std::string name = argv[1];
    if (name == "findings_error_text") errorText();
    else if (name == "findings_scan_shared") scanShared();
    else if (name == "findings_scan_leave") scanLeave();
    else require(false, "unknown board findings case");
    require(g_lockRecursion == 0 && g_lockOrderViolations == 0, "production lock discipline");
    std::cout << "PASS: " << name << '\n';
}
