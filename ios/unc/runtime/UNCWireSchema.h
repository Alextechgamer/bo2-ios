#pragma once
#include "../common/UNCJoin.h"
#include <string>

namespace bo2unc {
// The retail CRC and the first-call CRC used by UNC cover the same field table.
// Only translate a single, complete netfieldchk value at a key boundary.
inline bool translateInfoCRC(std::string &text, size_t pos, size_t end,
                             uint32_t from, uint32_t to, bool acceptTarget = false) {
    size_t value = std::string::npos, limit = 0;
    while (pos < end) {
        if (text[pos] != '\\') return false;
        size_t split = text.find('\\', pos + 1);
        if (split == std::string::npos || split >= end || split == pos + 1) return false;
        size_t next = text.find('\\', split + 1);
        if (next == std::string::npos || next > end) next = end;
        if (text.compare(pos + 1, split - pos - 1, "netfieldchk") == 0) {
            if (value != std::string::npos) return false;
            value = split + 1;
            limit = next;
        }
        pos = next;
    }
    if (value == std::string::npos) return false;
    const std::string target = std::to_string(to);
    if (acceptTarget && text.compare(value, limit - value, target) == 0) return true;
    if (text.compare(value, limit - value, std::to_string(from)) != 0) return false;
    text.replace(value, limit - value, target);
    return true;
}

inline bool translateConnectCRC(std::string &message, uint32_t from, uint32_t to, bool acceptTarget = false) {
    size_t quote = message.find('"');
    if (quote == std::string::npos) return false;
    size_t end = message.find('"', quote + 1);
    return end != std::string::npos && translateInfoCRC(message, quote + 1, end, from, to, acceptTarget);
}

inline bool receiveCrossplayHandshake(uint8_t *payload, size_t &size, size_t capacity) {
    if (size < 5 || std::memcmp(payload, "\xff\xff\xff\xff", 4) != 0) return true;
    if (size >= 12 && std::memcmp(payload + 4, "connect ", 8) == 0) {
        std::string message(reinterpret_cast<const char *>(payload), size);
        if (!translateConnectCRC(message, kHostNetFields, kRetailNetFields, true) || message.size() > capacity)
            return false;
        size = message.size();
        std::memcpy(payload, message.data(), size);
    } else if (size >= 15 && payload[4] >= '0' && payload[4] <= '2' &&
               std::memcmp(payload + 5, "joinParty", sizeof("joinParty")) == 0) {
        constexpr size_t fields = 5 + sizeof("joinParty");
        if (size < fields + 27 || le32(payload + fields) != kPartyNetcode) return false;
        uint32_t crc = le32(payload + fields + 4);
        if (crc != kHostNetFields && crc != kRetailNetFields) return false;
        putLe32(payload + fields + 4, kRetailNetFields);
    }
    return true;
}

inline bool isInfoResponse(const uint8_t *payload, size_t size) {
    constexpr char prefix[] = "\xff\xff\xff\xff" "infoResponse\n";
    return size > sizeof(prefix) - 1 && std::memcmp(payload, prefix, sizeof(prefix) - 1) == 0;
}

// The retail answer also carries the host's addresses and a session key for the system-link browser. A UNC guest
// connects over the route it already has and reads none of them.
inline void removeInfoKey(std::string &text, size_t pos, const char *key) {
    const std::string field = std::string("\\") + key + "\\";
    const size_t start = text.find(field, pos);
    if (start == std::string::npos) return;
    size_t end = text.find_first_of(std::string("\\\n\r\0", 4), start + field.size());
    if (end == std::string::npos) end = text.size();
    text.erase(start, end - start);
}

// A start location the retail answer can carry: a short token of letters, digits, _ and -.
inline bool infoLocationValid(const char *value) {
    if (!value || !value[0]) return false;
    size_t n = 0;
    for (; value[n]; ++n) {
        const unsigned char c = static_cast<unsigned char>(value[n]);
        const bool token = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c == '-';
        if (!token || n >= 31) return false;
    }
    return true;
}

// GRIEF-100: t6zm's own infoResponse has no \zmlocation\ key. The Android guest's join of a running match
// (NetDirect_Query_f, t6zm_guest.elf 0x10ed3dc) reads the start location from that key only, and sets
// ui_zm_mapstartlocation from it when it is not empty (NetDirect_SetLobbyDvars 0x10ec880); that dvar feeds the load
// screen (CL_Map_UI_SetLoadingScreenMaterial) and cgame (CL_InitCGame). An Android host answers the key from the
// dvar (SVC_Info 0xf7ed20). `capacity` is the room in the payload (0 = do not add anything).
inline void advertiseCrossplayInfo(uint8_t *payload, uint32_t &size, uint32_t capacity = 0, const char *zmLocation = nullptr) {
    constexpr char prefix[] = "\xff\xff\xff\xff" "infoResponse\n";
    constexpr size_t length = sizeof(prefix) - 1;
    if (size <= length || std::memcmp(payload, prefix, length) != 0) return;
    std::string message(reinterpret_cast<const char *>(payload), size);
    size_t end = message.find_first_of("\n\r\0", length, 3);
    if (end == std::string::npos) end = size;
    if (!translateInfoCRC(message, length, end, kRetailNetFields, kHostNetFields)) return;
    for (const char *key : {"hostaddr", "seckey", "secid"}) removeInfoKey(message, length, key);
    if (capacity && infoLocationValid(zmLocation) && message.find("\\zmlocation\\", length) == std::string::npos) {
        size_t at = message.find_first_of("\n\r\0", length, 3);
        if (at == std::string::npos) at = message.size();
        const std::string field = std::string("\\zmlocation\\") + zmLocation;
        if (message.size() + field.size() <= capacity) message.insert(at, field);
    }
    // The removals shorten the message; the one key added above is added only when it fits `capacity`.
    size = static_cast<uint32_t>(message.size());
    std::memcpy(payload, message.data(), size);
}
}
