#pragma once
#include "UNCJoin.h"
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

inline void advertiseCrossplayInfo(uint8_t *payload, uint32_t &size) {
    constexpr char prefix[] = "\xff\xff\xff\xff" "infoResponse\n";
    constexpr size_t length = sizeof(prefix) - 1;
    if (size <= length || std::memcmp(payload, prefix, length) != 0) return;
    std::string message(reinterpret_cast<const char *>(payload), size);
    size_t end = message.find_first_of("\n\r\0", length, 3);
    if (end == std::string::npos) end = size;
    if (!translateInfoCRC(message, length, end, kRetailNetFields, kHostNetFields)) return;
    // The wire CRC is shorter than the retail one.
    size = static_cast<uint32_t>(message.size());
    std::memcpy(payload, message.data(), size);
}
}
