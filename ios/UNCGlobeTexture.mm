// The renderer requests this texture only for a draw bearing the UNC menu's
// shader-vector marker. The stock shader provides geography and rotation.
#import <Metal/Metal.h>
#include "UNCHeatmap.h"
#include <chrono>
#include <cstdio>
#include <ctime>
#include <memory>
#include <netdb.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>
#include <string>

namespace {
bool fetchGlobeSnapshot(bo2heat::Snapshot &snapshot) {
    addrinfo hints{}, *addresses = nullptr;
    hints.ai_family = AF_INET;
    hints.ai_socktype = SOCK_DGRAM;
    if (getaddrinfo("connect.unc-bo2.fun", "20800", &hints, &addresses)) return false;
    int fd = socket(addresses->ai_family, addresses->ai_socktype, addresses->ai_protocol);
    bool connected = fd >= 0 && connect(fd, addresses->ai_addr, addresses->ai_addrlen) == 0;
    freeaddrinfo(addresses);
    if (fd < 0) return false;
    struct CloseSocket { int fd; ~CloseSocket() { close(fd); } } closeSocket{fd};
    if (!connected) return false;
    // A connected datagram socket accepts replies only from this index endpoint.
    std::string cookie = "-";
    for (int attempt = 0; attempt < 4; ++attempt) {
        std::string request = "T6IX1 heatmap " + cookie;
        if (send(fd, request.data(), request.size(), 0) != ssize_t(request.size())) return false;
        pollfd pfd{fd, POLLIN, 0};
        if (poll(&pfd, 1, 1250) <= 0) continue;
        char bytes[1401];
        ssize_t length = recv(fd, bytes, sizeof(bytes), 0);
        if (length <= 0 || length >= ssize_t(sizeof(bytes))) return false;
        std::string_view packet(bytes, size_t(length));
        constexpr std::string_view prefix = "T6IX1 cookie ";
        if (packet.substr(0, prefix.size()) != prefix) return bo2heat::parse(packet, snapshot);
        packet.remove_prefix(prefix.size());
        if (!packet.empty() && packet.back() == '\n') packet.remove_suffix(1);
        if (packet.empty() || packet.size() > 23 ||
            packet.find_first_not_of("0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ_-") != packet.npos) return false;
        cookie.assign(packet);
    }
    return false;
}
}

extern "C" id<MTLTexture> ios_unc_globe_texture(id<MTLDevice> device) {
    using Clock = std::chrono::steady_clock;
    // The Metal pump and these completion blocks both run on the main queue.
    static bool loading;
    static Clock::time_point next;
    static bo2heat::Snapshot cached;
    static std::vector<uint32_t> rgba;
    static id<MTLTexture> texture;
    if (!loading && Clock::now() >= next) {
        loading = true;
        auto previous = cached;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            auto received = previous;
            bool valid = fetchGlobeSnapshot(received);
            auto pixels = std::make_shared<std::vector<uint32_t>>();
            if (valid && (!previous.generation || previous.grid != received.grid)) {
                auto alpha = bo2heat::raster(received.grid);
                pixels->reserve(alpha.size());
                for (uint32_t a : alpha) pixels->push_back(a * 0x01010101u);
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                if (valid) {
                    cached = received;
                    if (!pixels->empty()) { rgba.swap(*pixels); texture = nil; }
                }
                int seconds = valid ? int(std::clamp(900.0 - std::difftime(std::time(nullptr), received.generation), 30.0, 900.0)) : 60;
                next = Clock::now() + std::chrono::seconds(seconds);
                loading = false;
            });
        });
    }
    if (!rgba.empty() && texture.device != device) {
        MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm
            width:bo2heat::size height:bo2heat::size mipmapped:NO];
        desc.storageMode = MTLStorageModeShared;
        texture = [device newTextureWithDescriptor:desc];
        [texture replaceRegion:MTLRegionMake2D(0, 0, bo2heat::size, bo2heat::size) mipmapLevel:0
            withBytes:rgba.data() bytesPerRow:4 * bo2heat::size];
        if (texture) std::fprintf(stderr, "[unc-globe] uploaded shared population texture generation=%u\n", cached.generation);
    }
    return texture;
}
