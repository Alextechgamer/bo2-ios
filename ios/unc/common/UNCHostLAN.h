#pragma once
#include <cstddef>
#include <cstdint>

// Unlisted transport for a native listen party. The owner supplies a bound,
// unconnected IPv4 UDP socket and the participating LAN endpoints. IPs are in
// network byte order; ports are in host byte order. The caller retains its fd.
struct BO2UNCHostPeer {uint32_t ip;uint16_t port;};
extern "C" bool bo2_unc_host_lan_start(int fd,const BO2UNCHostPeer *peers,size_t count);
extern "C" bool bo2_unc_host_crossplay_start(int fd,const BO2UNCHostPeer *peers,size_t count);
extern "C" bool bo2_unc_host_lan_open(const char *bindEndpoint,const char *peerEndpoints);
extern "C" bool bo2_unc_host_lan_active();
extern "C" bool bo2_unc_host_crossplay_active();
extern "C" bool bo2_unc_host_lan_peer(uint32_t ip,uint16_t port);
extern "C" void bo2_unc_host_lan_stop();
