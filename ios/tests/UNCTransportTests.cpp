#include "win32_shim.h"
#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>
#include <poll.h>
#include <cassert>
#include <cstdio>
#include <initializer_list>
uint8_t testMemory[65536]{};
int originalSends=0,originalReceives=0;
extern "C" bool bo2_pluto_active(){return false;}
extern "C" void *pluto_original_send(State*,uint32_t,void*p){++originalSends;return p;}
extern "C" void *pluto_original_receive(State*,uint32_t,void*p){++originalReceives;return p;}
extern "C" bool bo2_unc_start(int,const char*,uint16_t);
extern "C" bool bo2_unc_active();
extern "C" void bo2_unc_stop();
extern "C" void bo2_unc_disconnected(uint32_t,bool,uint32_t);
extern "C" bool bo2_unc_set_netfield_checksum(uint32_t);
extern "C" bool bo2_unc_set_zombies_map(const char*,const char*);
extern "C" bool bo2_unc_set_map(const char*,const char*);
extern "C" bool bo2_unc_is_peer_text(const char*);
extern "C" bool bo2_unc_is_peer_address(uint32_t,uint16_t);
extern "C" bool bo2_unc_last_disconnect(uint32_t*,uint32_t*,bool*,int32_t*);
extern "C" void *bo2_unc_send(State*,uint32_t,void*);
extern "C" void *bo2_unc_receive(State*,uint32_t,void*);
int main(){
    State state{};state.gpr.rsp.dword=100;
    assert(!bo2_unc_is_peer_address(0,0));
    bo2_unc_send(&state,0,nullptr);bo2_unc_receive(&state,0,nullptr);
    assert(originalSends==1 && originalReceives==1);
    int server=socket(AF_INET,SOCK_DGRAM,0),client=socket(AF_INET,SOCK_DGRAM,0);
    sockaddr_in address{};address.sin_family=AF_INET;address.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
    assert(!bind(server,(sockaddr*)&address,sizeof(address)));
    socklen_t size=sizeof(address);assert(!getsockname(server,(sockaddr*)&address,&size));
    timeval timeout{1,0};setsockopt(server,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));
    assert(!bo2_unc_start(-1,"127.0.0.1",ntohs(address.sin_port)));
    assert(!bo2_unc_set_netfield_checksum(123));
    assert(!bo2_unc_set_map("../mp_hijacked","tdm"));
    assert(!bo2_unc_set_map("mp_hijacked","tdm\nquit"));
    assert(!bo2_unc_set_map(nullptr,"tdm"));
    assert(bo2_unc_set_zombies_map("zm_transit","zstandard"));
    assert(!bo2_unc_set_zombies_map("mp_hijacked","tdm"));
    assert(!bo2_unc_set_zombies_map("zm_","zstandard"));
    assert(!bo2_unc_set_map("zm_transit","zstandard"));
    assert(bo2_unc_set_map("mp_hijacked","tdm"));
    assert(bo2_unc_set_netfield_checksum(71093125));
    assert(bo2_unc_start(client,"127.0.0.1",ntohs(address.sin_port)));
    // Console connect first resets the old guest connection before sending.
    bo2_unc_disconnected(0,true,0);
    assert(bo2_unc_active());
    assert(bo2_unc_is_peer_address(address.sin_addr.s_addr,ntohs(address.sin_port)));
    assert(!bo2_unc_is_peer_address(address.sin_addr.s_addr,0));
    assert(!bo2_unc_is_peer_address(0,ntohs(address.sin_port)));
    // The adapter retains its own descriptor; closing the caller's fd is safe.
    int observer=dup(client);close(client);
    win32_mem_write32(108,4);win32_mem_write32(112,300);
    memcpy(testMemory+300,"test",4);
    win32_mem_write32(116,address.sin_addr.s_addr);win32_mem_write32(120,ntohs(address.sin_port));win32_mem_write32(124,4);
    bo2_unc_send(&state,0,nullptr);assert(state.gpr.rax.dword==1);
    char packet[16]{};sockaddr_in sender{};size=sizeof(sender);
    const unsigned char expected[]={0x57,4,0x40,'t','e','s','t',0x26,0x18};
    assert(recvfrom(server,packet,sizeof(packet),0,(sockaddr*)&sender,&size)==9 && !memcmp(packet,expected,9));
    // Independently captured from the Android Sys_SendPacket routine with its
    // PC platform initializer; checks framing and CRC byte order together.
    const char challenge[]="\xff\xff\xff\xff" "getchallenge";
    memcpy(testMemory+300,challenge,sizeof(challenge)-1);state.gpr.rsp.dword=100;
    win32_mem_write32(108,sizeof(challenge)-1);bo2_unc_send(&state,0,nullptr);
    const unsigned char challengeWire[]={0x57,4,0x40,255,255,255,255,'g','e','t','c','h','a','l','l','e','n','g','e',0x95,0x82};
    unsigned char captured[32]{};
    assert(recvfrom(server,captured,sizeof(captured),0,(sockaddr*)&sender,&size)==sizeof(challengeWire));
    assert(!memcmp(captured,challengeWire,sizeof(challengeWire)));
    const unsigned char reply[]={0x57,4,1,'r','e','p','l','y',0xb5,0x1c};
    unsigned char corrupt[sizeof(reply)];memcpy(corrupt,reply,sizeof(reply));corrupt[8]^=1;
    assert(sendto(server,corrupt,sizeof(corrupt),0,(sockaddr*)&sender,sizeof(sender))==sizeof(corrupt));
    assert(sendto(server,reply,sizeof(reply),0,(sockaddr*)&sender,sizeof(sender))==sizeof(reply));
    pollfd pending{observer,POLLIN,0};assert(poll(&pending,1,1000)==1);
    state.gpr.rsp.dword=100;win32_mem_write32(104,400);win32_mem_write32(108,500);
    win32_mem_write32(508,600);win32_mem_write32(516,5);
    bo2_unc_receive(&state,0,nullptr);
    assert(state.gpr.rax.dword==1 && win32_mem_read32(520)==5 && !memcmp(testMemory+600,"reply",5));
    assert(win32_mem_read32(400)==address.sin_addr.s_addr);
    assert(win32_mem_read32(412)==1 && win32_mem_read32(544)==0);
    state.gpr.rsp.dword=100;win32_mem_write32(104,0);
    const char connect[]="\xff\xff\xff\xff" "connect \"\\protocol\\2091\\netfieldchk\\1437611153\\name\\test\"";
    memcpy(testMemory+300,connect,sizeof(connect)-1);
    win32_mem_write32(108,sizeof(connect)-1);win32_mem_write32(112,300);
    bo2_unc_send(&state,0,nullptr);assert(state.gpr.rax.dword==1);
    char joined[256]{};
    ssize_t joinedLength=recvfrom(server,joined,sizeof(joined)-1,0,(sockaddr*)&sender,&size);
    // Receiving the first game reply may also have scheduled the transport's latency probe.
    if(joinedLength==12 && !memcmp(joined,"T6PUNCH\2",8))
        joinedLength=recvfrom(server,joined,sizeof(joined)-1,0,(sockaddr*)&sender,&size);
    assert(joinedLength==ssize_t(sizeof(connect)-1-2+5));
    assert(strstr(joined+7,"\\netfieldchk\\71093125\\name\\test"));
    auto sendConnect=[&](const char *info) {
        char data[256];int length=snprintf(data,sizeof(data),"\xff\xff\xff\xff" "connect %s",info);
        assert(length>0 && size_t(length)<sizeof(data));memcpy(testMemory+300,data,length);
        state.gpr.rsp.dword=100;win32_mem_write32(104,0);win32_mem_write32(108,length);win32_mem_write32(112,300);
        bo2_unc_send(&state,0,nullptr);return state.gpr.rax.dword;
    };
    assert(sendConnect("\"\\name\\netfieldchk\\netfieldchk\\1437611153\"")==1);
    memset(joined,0,sizeof(joined));assert(recvfrom(server,joined,sizeof(joined)-1,0,(sockaddr*)&sender,&size)>0);
    assert(strstr(joined+7,"\\name\\netfieldchk\\netfieldchk\\71093125\""));
    for(const char *invalid:{"\"\\name\\netfieldchk\\1437611153\\x\"",
                            "\"\\netfieldchk\\1437611153\\netfieldchk\\1437611153\"",
                            "\"\\netfieldchk\\123\"","\"\\name\\test\"",
                            "\"\\netfieldchk\\1437611153"})assert(sendConnect(invalid)==0);
    pollfd noPacket{server,POLLIN,0};assert(poll(&noPacket,1,0)==0);
    char peerText[32];snprintf(peerText,sizeof(peerText),"127.0.0.1:%u",unsigned(ntohs(address.sin_port)));
    assert(bo2_unc_is_peer_text(peerText) && !bo2_unc_is_peer_text("127.0.0.1:1"));
    assert(!bo2_unc_set_map("mp_la","tdm")); // immutable after activation
    const unsigned char stats[]={0x57,4,4,255,255,255,255,'s','t','a','t','r','e','s','p','o','n','s','e','\n','1',0x3c,0x58};
    assert(sendto(server,stats,sizeof(stats),0,(sockaddr*)&sender,sizeof(sender))==sizeof(stats));
    assert(poll(&pending,1,1000)==1);
    state.gpr.rsp.dword=100;win32_mem_write32(104,400);win32_mem_write32(108,500);
    win32_mem_write32(516,256);
    bo2_unc_receive(&state,0,nullptr);assert(win32_mem_read32(520)==18);
    state.gpr.rsp.dword=100;win32_mem_write32(516,5);
    bo2_unc_receive(&state,0,nullptr);assert(state.gpr.rax.dword==0);
    win32_mem_write32(516,256); // A short buffer must not consume the preload.
    state.gpr.rsp.dword=100;
    bo2_unc_receive(&state,0,nullptr);
    const char map[]="\xff\xff\xff\xff" "loadingnewmap\nmp_hijacked\ntdm";
    assert(state.gpr.rax.dword==1 && win32_mem_read32(520)==sizeof(map)-1 && !memcmp(testMemory+600,map,sizeof(map)-1));
    assert(win32_mem_read32(412)==4 && win32_mem_read32(544)==0);
    state.gpr.rsp.dword=100;win32_mem_write32(116,0);
    bo2_unc_send(&state,0,nullptr);assert(originalSends==2);
    bo2_unc_receive(&state,0,nullptr);assert(originalReceives==2);
    // Queue an old host reply, then disconnect. It must never reach the guest.
    assert(sendto(server,reply,sizeof(reply),0,(sockaddr*)&sender,sizeof(sender))==sizeof(reply));
    bo2_unc_disconnected(1,false,0);assert(bo2_unc_active()); // other local slot
    {
        uint32_t seq=99,caller=0;bool heard=false;int32_t quiet=0;
        assert(bo2_unc_last_disconnect(&seq,&caller,&heard,&quiet) && seq==0);   // the connect reset and the other slot are not session ends
    }
    bo2_unc_disconnected(0,false,0x4455);
    {
        uint32_t seq=0,caller=0;bool heard=false;int32_t quiet=-5;
        assert(bo2_unc_last_disconnect(&seq,&caller,&heard,&quiet) && seq==1 && caller==0x4455 && heard && quiet>=0 && quiet<10000);
    }
    assert(!bo2_unc_active() && !bo2_unc_is_peer_text(peerText));
    assert(!bo2_unc_is_peer_address(address.sin_addr.s_addr,ntohs(address.sin_port)));
    state.gpr.rsp.dword=100;win32_mem_write32(520,123);
    bo2_unc_receive(&state,0,nullptr);
    assert(originalReceives==3 && win32_mem_read32(520)==123);
    state.gpr.rsp.dword=100;win32_mem_write32(116,address.sin_addr.s_addr);
    bo2_unc_send(&state,0,nullptr);assert(originalSends==3);
    close(observer);
    // A new route may use a different map/checksum. No old map or peer remains.
    client=socket(AF_INET,SOCK_DGRAM,0);
    assert(bo2_unc_set_map("mp_la","dm"));
    assert(bo2_unc_start(client,"127.0.0.1",ntohs(address.sin_port)));close(client);
    assert(sendConnect("\"\\netfieldchk\\1437611153\"")==1);
    memset(joined,0,sizeof(joined));assert(recvfrom(server,joined,sizeof(joined)-1,0,(sockaddr*)&sender,&size)>0);
    assert(strstr(joined+7,"\\netfieldchk\\1437611153\"")); // reset to retail
    // A second connect's reset closes an already-used route, even to this host.
    bo2_unc_disconnected(0,true,0x77);assert(!bo2_unc_active());
    {
        // The new route never heard its host: the record says so (and the counter went up by one).
        uint32_t seq=0,caller=0;bool heard=true;int32_t quiet=0;
        assert(bo2_unc_last_disconnect(&seq,&caller,&heard,&quiet) && seq==2 && caller==0x77 && !heard && quiet==-1);
        assert(!bo2_unc_last_disconnect(nullptr,&caller,&heard,&quiet));
    }
    client=socket(AF_INET,SOCK_DGRAM,0);
    assert(bo2_unc_start(client,"127.0.0.1",ntohs(address.sin_port)));
    observer=dup(client);close(client);
    assert(sendConnect("\"\\netfieldchk\\1437611153\"")==1);
    assert(recvfrom(server,joined,sizeof(joined)-1,0,(sockaddr*)&sender,&size)>0);
    assert(sendto(server,stats,sizeof(stats),0,(sockaddr*)&sender,sizeof(sender))==sizeof(stats));
    pending={observer,POLLIN,0};assert(poll(&pending,1,1000)==1);
    state.gpr.rsp.dword=100;win32_mem_write32(104,400);win32_mem_write32(108,500);
    bo2_unc_receive(&state,0,nullptr);assert(win32_mem_read32(520)==18);
    state.gpr.rsp.dword=100;bo2_unc_receive(&state,0,nullptr);
    assert(originalReceives==4); // no stale map notification from previous route
    bo2_unc_stop();bo2_unc_stop();assert(!bo2_unc_active());
    close(observer);close(server);puts("UNC transport socket handoff, disconnect/reconnect and fallback: PASS");
}
