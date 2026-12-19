#pragma once
#include "../common/UNCJoin.h"
#include "../common/UNCHostLAN.h"

// MP 0x59fec0 takes a netadr by value, output pointer, size and optional
// eight-byte session ID output. Packet receipt passes null, roster insertion
// requests both. Both map the same admitted endpoint to the same NDIR.
// Pair the incoming packet lookup with bo2_pluto_convert's NDIR decoder.
// Keep the port: every internet peer shares the same loopback IP.
static inline bool uncIncomingAddress(State *s){
    if(!bo2_unc_host_lan_active() || win32_arg(*s,2)!=4 ||
       win32_arg(*s,6)!=bo2unc::kNdirSize)return false;
    const uint32_t ip=win32_arg(*s,0),out=win32_arg(*s,5);
    const uint16_t port=uint16_t(win32_arg(*s,1));
    if(!out || out>UINT32_MAX-(bo2unc::kNdirSize-1) || !bo2_unc_host_lan_peer(ip,port))return false;
    const uint32_t id=win32_arg(*s,7);
    if(id>UINT32_MAX-7)return false;
    uint8_t session[bo2unc::kSessionInfoSize];
    bo2unc::buildSessionInfo(session,reinterpret_cast<const uint8_t*>(&ip),port);
    for(size_t i=0;i<bo2unc::kNdirSize;++i)win32_mem_write8(out+i,session[8+i]);
    if(id)for(size_t i=0;i<8;++i)win32_mem_write8(id+i,session[i]);
    return true;
}
