#include "board_identity.h"

#include <esp_mac.h>
#include <esp_random.h>
#include <stdio.h>
#include <string.h>

#include "board_uuid.h"
#include "config.h"
#include "serial_log.h"

const char* boardId() {
    static char id[13] = {0};
    static bool resolved = false;
    if (!resolved) {
        uint8_t mac[6] = {0};
        const esp_err_t result = esp_read_mac(mac, ESP_MAC_BT);
        if (result != ESP_OK)
            RLOG_ERROR("BOARD", "event=mac_read_failed code=%d", static_cast<int>(result));
        snprintf(id, sizeof(id), "%02X%02X%02X%02X%02X%02X",
                 mac[0], mac[1], mac[2], mac[3], mac[4], mac[5]);
        resolved = true;
    }
    return id;
}

const char* boardUuid() {
    static char uuid[board_uuid::kTextBytes] = {0};
    static bool resolved = false;
    if (!resolved) {
        const char* id = boardId();
        board_uuid::formatUuidV5(board_uuid::kNamespace, id, strlen(id), uuid);
        resolved = true;
    }
    return uuid;
}

String boardDefaultApSsid() {
    return String(AP_SSID_PREFIX) + boardId();
}

String boardHostname() {
    String lower = String(boardId());
    lower.toLowerCase();
    return String("rinaboard-") + lower;
}

String boardServiceInstanceName() {
    return String(BONJOUR_NAME_PREFIX) + boardId();
}

static char s_bootId[9] = {0};
static bool s_bootIdResolved = false;

const char* boardBootIdPeek() {
    return s_bootIdResolved ? s_bootId : "pending";
}

const char* boardBootId() {
    if (!s_bootIdResolved) {
        snprintf(s_bootId, sizeof(s_bootId), "%08x", static_cast<unsigned int>(esp_random()));
        s_bootIdResolved = true;
    }
    return s_bootId;
}
