#pragma once
#include <algorithm>
#include <array>
#include <charconv>
#include <cmath>
#include <cstdint>
#include <string_view>
#include <vector>

namespace bo2heat {
constexpr int columns = 36, rows = 18, size = 1024;
using Grid = std::array<uint8_t, rows * columns>;
struct Snapshot { uint32_t generation = 0; Grid grid{}; };

inline bool number(std::string_view field, uint32_t &value) {
    if (field.empty()) return false;
    auto result = std::from_chars(field.data(), field.data() + field.size(), value);
    return result.ec == std::errc{} && result.ptr == field.data() + field.size();
}
inline int nibble(char c) {
    if (c >= '0' && c <= '9') return c - '0';
    if (c >= 'a' && c <= 'f') return c - 'a' + 10;
    if (c >= 'A' && c <= 'F') return c - 'A' + 10;
    return -1;
}
inline bool parse(std::string_view packet, Snapshot &last) {
    constexpr std::string_view prefix = "T6IX1 heatmap ";
    if (packet.substr(0, prefix.size()) != prefix) return false;
    packet.remove_prefix(prefix.size());
    std::array<uint32_t, 4> fields{};
    for (size_t i = 0; i < fields.size(); ++i) {
        auto end = packet.find(i == 3 ? '\n' : ' ');
        if (end == packet.npos || !number(packet.substr(0, end), fields[i])) return false;
        packet.remove_prefix(end + 1);
    }
    if (!fields[0] || fields[0] < last.generation || fields[1] != 900 ||
        fields[2] != 1 || fields[3] > 1000000 || packet.size() != 2 * last.grid.size()) return false;
    Snapshot next;
    next.generation = fields[0];
    for (size_t i = 0; i < next.grid.size(); ++i) {
        int hi = nibble(packet[2*i]), lo = nibble(packet[2*i+1]);
        if (hi < 0 || lo < 0) return false;
        next.grid[i] = static_cast<uint8_t>(16 * hi + lo);
    }
    last = next;
    return true;
}

// Equirectangular texture sampled by the retail globe shader. Preserve a
// circular angular footprint at high latitudes and wrap dots at the date line.
inline std::vector<uint8_t> raster(const Grid &grid) {
    std::vector<uint8_t> pixels(size * size);
    constexpr double radius = 2.0, radians = 0.017453292519943295;
    for (int i = 0; i < rows * columns; ++i) {
        if (!grid[i]) continue;
        int row = i / columns, col = i % columns;
        double cx = (col + 0.5) * size / columns, cy = (rows - row - 0.5) * size / rows;
        double ry = radius * size / 180.0;
        double rx = radius * size / (360.0 * std::cos((row * 10.0 - 85.0) * radians));
        for (int y = std::max(0, int(cy - ry)); y <= std::min(size-1, int(cy + ry)); ++y) {
            for (int x = int(std::floor(cx - rx)); x <= int(cx + rx); ++x) {
                double dx = (x + 0.5 - cx) / rx, dy = (y + 0.5 - cy) / ry;
                double fade = std::max(0.0, 1.0 - dx*dx - dy*dy);
                auto &pixel = pixels[y*size + (x+size)%size];
                pixel = std::max(pixel, static_cast<uint8_t>(std::lround(grid[i] * fade * fade)));
            }
        }
    }
    return pixels;
}
}
