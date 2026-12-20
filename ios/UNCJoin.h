// Pure helpers for joining a UNC lobby (the party join path). Header only, standard C++ only: it is
// included by the guest-side transport and by the host-side tests. Byte layouts follow the UNC
// integration notes (NDIR address record, direct address) and the retail party join messages.
#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>
namespace bo2unc {
// Game wire constants of the party join request.
constexpr uint32_t kPartyNetcode=0x82b;            // first Long of "joinParty"
constexpr uint32_t kRetailNetFields=1437611153;    // msg_NetFieldChecksum of this client
constexpr uint32_t kHostNetFields=71093125;        // value PC and Android hosts advertise and compare
constexpr uint32_t kPartyChangelist=0x1cf6f4;      // client changelist the PC client writes in joinParty
constexpr uint16_t kPartyDirectPort=0x1370;        // port the retail prober forces on a host address
constexpr size_t kNdirSize=0x25;                   // an XNADDR
constexpr size_t kSessionInfoSize=0x3d;            // XSESSION_INFO: id(8) + XNADDR(0x25) + key(0x10)
constexpr size_t kNetadrSize=0x14;

// NDIR XNADDR: 'N','D','I','R', version 1, IPv4 (network order), port (little endian), rest zero.
inline void buildNdir(uint8_t out[kNdirSize],const uint8_t ip[4],uint16_t port) {
    std::memset(out,0,kNdirSize);
    std::memcpy(out,"NDIR",4);out[4]=1;
    std::memcpy(out+5,ip,4);out[9]=uint8_t(port);out[10]=uint8_t(port>>8);
}
// True for a well-formed NDIR record with a non-zero address and port.
inline bool parseNdir(const uint8_t record[kNdirSize],uint8_t ip[4],uint16_t &port) {
    if(std::memcmp(record,"NDIR",4) || record[4]!=1)return false;
    uint16_t value=uint16_t(record[9]|(record[10]<<8));
    if(!value || !(record[5]|record[6]|record[7]|record[8]))return false;
    std::memcpy(ip,record+5,4);port=value;return true;
}
// The XSESSION_INFO that starts a direct party join: ip(4) port(2, LE) 'T' '6', then the NDIR record at
// +8 as the host address. The key stays zero.
inline void buildSessionInfo(uint8_t out[kSessionInfoSize],const uint8_t ip[4],uint16_t port) {
    std::memset(out,0,kSessionInfoSize);
    std::memcpy(out,ip,4);out[4]=uint8_t(port);out[5]=uint8_t(port>>8);out[6]='T';out[7]='6';
    buildNdir(out+8,ip,port);
}
// A 0x14-byte netadr as the guest holds it: ip +0 (network order), port +4 (u16), type +8 (4 = IP),
// localNetID +0xc (4), and the direct-wire marker +0x10 (0x457). Little endian.
inline void buildNetadr(uint8_t out[kNetadrSize],const uint8_t ip[4],uint16_t port) {
    std::memset(out,0,kNetadrSize);
    std::memcpy(out,ip,4);out[4]=uint8_t(port);out[5]=uint8_t(port>>8);
    out[8]=4;out[12]=4;out[16]=0x57;out[17]=4;
}
inline uint32_t le32(const uint8_t *p){return uint32_t(p[0])|(uint32_t(p[1])<<8)|(uint32_t(p[2])<<16)|(uint32_t(p[3])<<24);}
inline void putLe32(uint8_t *p,uint32_t v){p[0]=uint8_t(v);p[1]=uint8_t(v>>8);p[2]=uint8_t(v>>16);p[3]=uint8_t(v>>24);}
// Adapts a retail "<digit>joinParty" datagram body (ff ff ff ff, "<d>joinParty", NUL, then the Longs)
// for UNC hosts: the client changelist becomes the PC client's constant, and the netfield checksum is
// the value the host advertises. Returns false (leave the datagram unsent) if the body is not a
// joinParty of this client's schema.
//   o+0 Long 0x82b | o+4 netfield | o+8 playlist version | o+12 Int64 | o+20 Byte | o+21 Short | o+23 changelist
inline bool rewriteJoinParty(uint8_t *body,size_t size,uint32_t hostNetFields) {
    static const char tag[]="joinParty";
    if(size<4+1+sizeof(tag) || std::memcmp(body,"\xff\xff\xff\xff",4) || body[4]<'0' || body[4]>'2' ||
       std::memcmp(body+5,tag,sizeof(tag)))return false;
    size_t o=4+1+sizeof(tag);
    if(size<o+27 || le32(body+o)!=kPartyNetcode || le32(body+o+4)!=kRetailNetFields)return false;
    if(hostNetFields!=kRetailNetFields && hostNetFields!=kHostNetFields)return false;
    putLe32(body+o+4,hostNetFields);putLe32(body+o+23,kPartyChangelist);
    return true;
}
}
