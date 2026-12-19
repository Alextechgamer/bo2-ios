// Pure helpers that describe the phone's own way out for the run log (UNCSession.mm). Header only, standard C++ only,
// so the host tests can include it. Nothing here keeps an address: callers log the class and the interface kind.
#pragma once
#include <cstdint>
#include <cstring>
namespace bo2unc {
enum class AddressClass {Unspecified,Loopback,LinkLocal,Private,Shared,Public};
// ip in host byte order. Shared is 100.64.0.0/10, the range carriers use behind carrier-grade NAT.
inline AddressClass addressClass(uint32_t ip) {
    const uint32_t a=ip>>24;
    if(!ip)return AddressClass::Unspecified;
    if(a==127)return AddressClass::Loopback;
    if((ip>>16)==0xa9fe)return AddressClass::LinkLocal;
    if(a==10 || (ip>>20)==0xac1 || (ip>>16)==0xc0a8)return AddressClass::Private;
    if((ip>>22)==0x191)return AddressClass::Shared;
    return AddressClass::Public;
}
inline const char *addressClassName(AddressClass c) {
    switch(c) {
    case AddressClass::Unspecified:return "none";
    case AddressClass::Loopback:return "loopback";
    case AddressClass::LinkLocal:return "link-local";
    case AddressClass::Private:return "private";
    case AddressClass::Shared:return "carrier-shared";
    default:return "public";
    }
}
// The system's interface names: en* is Wi-Fi or wired, pdp_ip* is cellular, utun/ipsec/ppp/tun* are tunnels (a VPN).
inline const char *interfaceKind(const char *name) {
    if(!name || !*name)return "unknown";
    if(!strncmp(name,"pdp_ip",6))return "cellular";
    if(!strncmp(name,"en",2))return "wifi-or-wired";
    if(!strncmp(name,"utun",4) || !strncmp(name,"ipsec",5) || !strncmp(name,"ppp",3) || !strncmp(name,"tun",3))return "vpn";
    return "other";
}
}
