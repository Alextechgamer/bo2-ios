// Lobby mode of the UNC transport: its life cycle (every way a join ends), the peer-only send rule, the joinParty
// rewrite and the stamped host address. Build as the transport test in docs/UNC.md, with this file in its place.
#include "win32_shim.h"
#include "UNCFlow.h"
#include "UNCJoin.h"
#include "UNCLobby.h"
#include <arpa/inet.h>
#include <sys/socket.h>
#include <unistd.h>
#include <poll.h>
#include <cassert>
#include <chrono>
#include <cstdio>
#include <string>
#include <thread>
#include <vector>
uint8_t testMemory[65536]{};
int originalSends=0,originalReceives=0;
extern "C" bool bo2_pluto_active(){return false;}
extern "C" void *pluto_original_send(State*,uint32_t,void*p){++originalSends;return p;}
extern "C" void *pluto_original_receive(State*,uint32_t,void*p){++originalReceives;return p;}
extern "C" bool bo2_unc_start(int,const char*,uint16_t);
extern "C" bool bo2_unc_join_lobby(int,const char*,uint16_t);
extern "C" bool bo2_unc_active();
extern "C" void bo2_unc_stop();
extern "C" void bo2_unc_disconnected(uint32_t,bool,uint32_t);
extern "C" bool bo2_unc_last_disconnect(uint32_t*,uint32_t*,bool*,int32_t*);
extern "C" bool bo2_unc_set_netfield_checksum(uint32_t);
extern "C" bool bo2_unc_lobby_active();
extern "C" bool bo2_unc_watch_direct(bool);
extern "C" int bo2_unc_relay_begin();
extern "C" bool bo2_unc_relay_ready(const char*,uint16_t);
extern "C" void bo2_unc_relay_set_timing(int64_t,unsigned,int64_t);
extern "C" bool bo2_unc_lobby_start_pending();
extern "C" bool bo2_unc_lobby_start_begin();
extern "C" void bo2_unc_lobby_start_done();
extern "C" int bo2_unc_lobby_poll(char*,size_t);
extern "C" void bo2_unc_lobby_set_deadlines(int64_t,int64_t,int64_t);
extern "C" bool bo2_unc_peer(uint32_t*,uint16_t*);
extern "C" void *bo2_unc_send(State*,uint32_t,void*);
extern "C" void *bo2_unc_receive(State*,uint32_t,void*);
using namespace bo2unc;
static uint16_t checksum(const uint8_t *data,size_t size) {
    uint32_t sum=0;
    while(size>=2){sum+=(uint32_t(data[0])<<8)|data[1];data+=2;size-=2;}
    if(size)sum+=*data;
    while(sum>>16)sum=(sum&65535)+(sum>>16);
    return uint16_t(~sum);
}
static void sleepMs(int ms){std::this_thread::sleep_for(std::chrono::milliseconds(ms));}
int main() {
    State state{};
    int server=socket(AF_INET,SOCK_DGRAM,0),client=socket(AF_INET,SOCK_DGRAM,0);
    sockaddr_in address{};address.sin_family=AF_INET;address.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
    assert(!bind(server,(sockaddr*)&address,sizeof(address)) && !bind(client,(sockaddr*)&address,sizeof(address)));
    socklen_t size=sizeof(address);assert(!getsockname(server,(sockaddr*)&address,&size));
    sockaddr_in clientAddress{};size=sizeof(clientAddress);assert(!getsockname(client,(sockaddr*)&clientAddress,&size));
    timeval timeout{1,0};setsockopt(server,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));
    const uint32_t hostIp=address.sin_addr.s_addr;
    const uint16_t hostPort=ntohs(address.sin_port);
    const char *loopback="127.0.0.1";
    assert(hostPort!=kPartyDirectPort);   // the real port and the prober's alias must be distinguishable

    auto send=[&](const std::vector<uint8_t> &payload,uint32_t ip,uint32_t port,uint32_t type,uint32_t source=0) {
        state.gpr.rsp.dword=100;
        win32_mem_write32(104,source);win32_mem_write32(108,uint32_t(payload.size()));win32_mem_write32(112,300);
        for(size_t i=0;i<payload.size();++i)testMemory[300+i]=payload[i];
        win32_mem_write32(116,ip);win32_mem_write32(120,port);win32_mem_write32(124,type);
        bo2_unc_send(&state,0,nullptr);return state.gpr.rax.dword;
    };
    auto fromServer=[&](const std::vector<uint8_t> &payload,uint8_t nibbles=0x41) {
        std::vector<uint8_t> frame{0x57,4,nibbles};
        frame.insert(frame.end(),payload.begin(),payload.end());
        uint16_t check=checksum(frame.data()+3,payload.size());frame.push_back(uint8_t(check));frame.push_back(uint8_t(check>>8));
        assert(sendto(server,frame.data(),frame.size(),0,(sockaddr*)&clientAddress,sizeof(clientAddress))==ssize_t(frame.size()));
        pollfd ready{client,POLLIN,0};assert(poll(&ready,1,1000)==1);
    };
    // One receive call. Returns true if a datagram was delivered to the guest (stamped host address at 400).
    auto receive=[&]() {
        memset(testMemory+400,0xee,20);
        state.gpr.rsp.dword=100;win32_mem_write32(104,400);win32_mem_write32(108,500);
        win32_mem_write32(508,600);win32_mem_write32(516,1500);
        int before=originalReceives;bo2_unc_receive(&state,0,nullptr);
        return originalReceives==before;
    };
    auto fromHost=[&](const char *text) {return std::vector<uint8_t>(text,text+strlen(text));};
    auto drain=[&]() {
        pollfd ready{client,POLLIN,0};char junk[2048];
        while(poll(&ready,1,0)==1)recvfrom(client,junk,sizeof junk,0,nullptr,nullptr);
        pollfd s{server,POLLIN,0};
        while(poll(&s,1,0)==1)recvfrom(server,junk,sizeof junk,0,nullptr,nullptr);
    };
    auto serverRecv=[&](std::vector<uint8_t> &payload) {
        uint8_t buffer[2048];ssize_t n=recvfrom(server,buffer,sizeof buffer,0,nullptr,nullptr);
        if(n<6)return false;
        assert(buffer[0]==0x57 && buffer[1]==4);
        uint16_t check=checksum(buffer+3,size_t(n)-5);assert(buffer[n-2]==uint8_t(check) && buffer[n-1]==uint8_t(check>>8));
        payload.assign(buffer+3,buffer+n-2);return true;
    };
    auto nothingSent=[&]() {pollfd s{server,POLLIN,0};return poll(&s,1,50)==0;};
    // A retail joinParty datagram: ff ff ff ff, "2joinParty", NUL, then the Longs (see UNCJoin.h).
    auto joinPartyBody=[&]() {
        std::vector<uint8_t> body={0xff,0xff,0xff,0xff};
        for(char c:std::string("2joinParty"))body.push_back(uint8_t(c));
        body.push_back(0);
        for(uint32_t word:{kPartyNetcode,kRetailNetFields,0xbbbb0002u})for(int i=0;i<4;++i)body.push_back(uint8_t(word>>(8*i)));
        for(int i=0;i<8;++i)body.push_back(0);
        body.push_back(0xff);body.push_back(0);body.push_back(0);
        for(int i=0;i<4;++i)body.push_back(0);
        body.push_back(1);body.push_back(1);
        return body;
    };
    auto startLobby=[&]() {   // a lobby route, claimed and started as the guest does
        assert(bo2_unc_join_lobby(client,loopback,hostPort));
        assert(bo2_unc_lobby_start_pending() && !bo2_unc_lobby_active());
        assert(bo2_unc_lobby_start_begin() && !bo2_unc_lobby_start_begin() && !bo2_unc_lobby_start_pending());
        bo2_unc_lobby_start_done();assert(bo2_unc_lobby_active() && bo2_unc_active());
    };
    char reason[160];

    // ---- A joined lobby: sends, the rewrite, the stamped host address, accept ----
    assert(bo2_unc_set_netfield_checksum(kHostNetFields));
    // The party request itself must trigger the fallback before there is a match.
    startLobby();
    assert(bo2_unc_watch_direct(false));
    bo2_unc_relay_set_timing(5,1,0);
    assert(send(joinPartyBody(),hostIp,kPartyDirectPort,4)==1);
    sleepMs(15);
    int resolver=bo2_unc_relay_begin();assert(resolver>=0);close(resolver);
    int direct=server;
    server=socket(AF_INET,SOCK_DGRAM,0);
    sockaddr_in relay=address;relay.sin_port=0;
    assert(!bind(server,(sockaddr*)&relay,sizeof(relay)));
    assert(!getsockname(server,(sockaddr*)&relay,&size));
    setsockopt(server,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout));
    assert(bo2_unc_relay_ready(loopback,ntohs(relay.sin_port)));
    std::vector<uint8_t> relayed;
    assert(send(joinPartyBody(),hostIp,kPartyDirectPort,4)==1 && serverRecv(relayed));
    fromServer(fromHost("\xff\xff\xff\xff" "2partyaccept 1a2b 3"));
    assert(receive() && bo2_unc_lobby_poll(reason,sizeof reason)==2);
    bo2_unc_stop();close(server);server=direct;drain();
    assert(bo2_unc_lobby_poll(reason,sizeof reason)==4);
    assert(bo2_unc_set_netfield_checksum(kHostNetFields));
    assert(!bo2_unc_lobby_start_pending() && !bo2_unc_lobby_start_begin() && !bo2_unc_lobby_active() && bo2_unc_lobby_poll(reason,sizeof reason)==0);
    startLobby();
    assert(bo2_unc_lobby_poll(reason,sizeof reason)==1);
    std::vector<uint8_t> got,body=joinPartyBody();
    // In the retail form (port 0x1370) and in the real-port form the host's address is the peer.
    assert(send(body,hostIp,kPartyDirectPort,4,5)==1 && serverRecv(got));
    assert(got.size()==body.size() && le32(&got[19])==kHostNetFields && le32(&got[38])==kPartyChangelist && le32(&got[23])==0xbbbb0002u);
    assert(send(body,hostIp,hostPort,4,0)==1 && serverRecv(got) && le32(&got[19])==kHostNetFields);
    // Not the exact command: it only starts with "joinParty". It is not rewritten, and not dropped.
    std::vector<uint8_t> lookalike={0xff,0xff,0xff,0xff,'2','j','o','i','n','P','a','r','t','y','X',1,2,3};
    assert(send(lookalike,hostIp,hostPort,4)==1 && serverRecv(got) && got==lookalike);
    std::vector<uint8_t> noTerminator(lookalike.begin(),lookalike.begin()+14);   // "...joinParty" and nothing more
    assert(send(noTerminator,hostIp,hostPort,4)==1 && serverRecv(got) && got==noTerminator);
    // The exact command in a layout this client does not write is refused, not sent.
    std::vector<uint8_t> shortBody(body.begin(),body.begin()+30);
    assert(send(shortBody,hostIp,hostPort,4)==0 && nothingSent());
    auto wrongSchema=body;putLe32(&wrongSchema[19],123);
    assert(send(wrongSchema,hostIp,hostPort,4)==0 && nothingSent());
    // Peer only: another internet address (a member the host named) is dropped, not given to the original sender.
    int sends=originalSends;
    uint32_t other=0;inet_pton(AF_INET,"192.0.2.9",&other);
    assert(send(body,other,kPartyDirectPort,4)==0 && send(body,other,hostPort,4)==0 && send(body,hostIp,4977,4)==0);
    assert(originalSends==sends && nothingSent());
    send(body,0,0,2);assert(originalSends==sends+1);   // a loopback (non-internet) type still reaches the original
    // The stamped host address is the retail form whatever form the last send used.
    assert(send(body,hostIp,hostPort,4)==1 && serverRecv(got));
    fromServer(fromHost("\xff\xff\xff\xff" "2partyaccept 1a2b 3"));
    assert(receive());
    const uint8_t stamp[8]={127,0,0,1,0x70,0x13,0,0};
    assert(!memcmp(testMemory+400,stamp,6) && win32_mem_read32(408)==4 && win32_mem_read32(412)==1 && testMemory[416]==0x57 && testMemory[417]==4);
    assert(!memcmp(testMemory+600,"\xff\xff\xff\xff" "2partyaccept 1a2b 3",23));
    assert(bo2_unc_lobby_poll(reason,sizeof reason)==2);       // accepted: established
    assert(send(body,hostIp,kPartyDirectPort,4)==1 && serverRecv(got));
    fromServer(fromHost("\xff\xff\xff\xff" "0ph"),0x45);
    assert(receive() && !memcmp(testMemory+400,stamp,6) && win32_mem_read32(412)==5);
    // Datagrams from anyone but the route's peer never reach the guest.
    int stranger=socket(AF_INET,SOCK_DGRAM,0);assert(stranger>=0);
    {
        std::vector<uint8_t> frame{0x57,4,0x41,'h','i'};uint16_t check=checksum(frame.data()+3,2);frame.push_back(uint8_t(check));frame.push_back(uint8_t(check>>8));
        assert(sendto(stranger,frame.data(),frame.size(),0,(sockaddr*)&clientAddress,sizeof(clientAddress))==ssize_t(frame.size()));
        pollfd ready{client,POLLIN,0};assert(poll(&ready,1,1000)==1);
        assert(!receive());
    }
    close(stranger);

    // ---- The user leaves: a disconnect after the join request ends it; the route is closed ----
    bo2_unc_disconnected(1,false,0x1);assert(bo2_unc_active());                 // another local client
    bo2_unc_disconnected(0,false,0x2222);
    assert(!bo2_unc_active() && !bo2_unc_lobby_active() && !bo2_unc_lobby_start_pending());
    assert(bo2_unc_lobby_poll(reason,sizeof reason)==4 && bo2_unc_lobby_poll(reason,sizeof reason)==0);
    uint32_t ip=0;uint16_t port=0;assert(!bo2_unc_peer(&ip,&port));
    int receives=originalReceives;sends=originalSends;
    receive();assert(originalReceives==receives+1);
    send(body,hostIp,hostPort,4);assert(originalSends==sends+1);                // no longer ours, no longer dropped
    drain();

    // ---- The frontend's own disconnect before the request is out is ignored, then the join runs ----
    assert(bo2_unc_join_lobby(client,loopback,hostPort));
    bo2_unc_disconnected(0,false,0x3333);assert(bo2_unc_active() && bo2_unc_lobby_start_pending());   // pending
    assert(bo2_unc_lobby_start_begin());
    bo2_unc_disconnected(0,true,0x4444);assert(bo2_unc_active() && bo2_unc_lobby_active());          // inside the start calls
    bo2_unc_lobby_start_done();
    bo2_unc_disconnected(0,false,0x5555);assert(!bo2_unc_active());                                   // now it is the user
    assert(bo2_unc_lobby_poll(reason,sizeof reason)==4);

    // Two rounds with one loopback host. Its directory row can still say "match" after the game socket closes.
    for(int round=0;round<2;++round) {
        startLobby();
        assert(send(body,hostIp,kPartyDirectPort,4)==1 && serverRecv(got));
        fromServer(fromHost("\xff\xff\xff\xff" "0partyaccept 1 1"));assert(receive());
        fromServer(fromHost("\xff\xff\xff\xff" "0go 1"));assert(receive());
        bo2_unc_disconnected(0,false,0x5526a5);
        assert(bo2_unc_active() && bo2_unc_lobby_poll(reason,sizeof reason)==2);
        assert(send({'g'},hostIp,kPartyDirectPort,4)==1 && serverRecv(got) && got.size()==1);
        bo2_unc_disconnected(0,false,0x6c703c);assert(!bo2_unc_active());
        uint32_t seq=0,caller=0;int32_t quiet=-1;bool heard=false;
        assert(bo2_unc_last_disconnect(&seq,&caller,&heard,&quiet) && caller==0x6c703c && heard);
        DropFacts drop;drop.reachedActive=true;drop.returnToLobby=true;drop.activeMs=41000;drop.hostHeard=heard;drop.hostQuietMs=quiet;
        drop.reason=classifyReasonText("[LONGJMP-PILE] tid=0 [esp+0xc]=0245aa1e \"EXE_MATCHENDED\"");
        assert(rejoinVerdict(drop)==Verdict::WaitForLobby);
        RejoinPlan plan(0,true);
        ListSight sameRoom;sameRoom.listed=true;sameRoom.state="match";sameRoom.lobbiesAllowed=true;
        assert(plan.onList(sameRoom,10000)==RejoinStep::Wait);
        sameRoom.state="lobby";
        assert(plan.onList(sameRoom,15000)==RejoinStep::Attempt && plan.over());
        drain();
    }

    // ---- The host refuses ----
    startLobby();
    assert(send(body,hostIp,kPartyDirectPort,4)==1 && serverRecv(got));
    fromServer(fromHost("\xff\xff\xff\xff" "0partyJoinFailed 2"));
    assert(receive());                                                         // the guest still sees the refusal
    assert(!bo2_unc_active() && !bo2_unc_lobby_active());
    assert(bo2_unc_lobby_poll(reason,sizeof reason)==3 && std::string(reason).find("refused")!=std::string::npos);
    assert(bo2_unc_lobby_poll(reason,sizeof reason)==0 && reason[0]==0);
    drain();

    // ---- Deadlines: never started, never accepted, host went quiet ----
    bo2_unc_lobby_set_deadlines(150,200,500);
    assert(bo2_unc_join_lobby(client,loopback,hostPort));
    sleepMs(250);
    assert(!bo2_unc_active());                                                  // ended by the deadline, lazily, on the first look
    assert(bo2_unc_lobby_poll(reason,sizeof reason)==3 && std::string(reason).find("did not start")!=std::string::npos);
    startLobby();
    sleepMs(250);
    assert(bo2_unc_lobby_poll(reason,sizeof reason)==3 && std::string(reason).find("did not accept")!=std::string::npos && !bo2_unc_lobby_active());
    startLobby();
    assert(send(body,hostIp,kPartyDirectPort,4)==1 && serverRecv(got));
    fromServer(fromHost("\xff\xff\xff\xff" "2partyaccept 1 1"));assert(receive());
    sleepMs(300);
    fromServer(fromHost("\xff\xff\xff\xff" "0ph"));assert(receive());           // a heartbeat restarts the wait
    sleepMs(300);assert(bo2_unc_lobby_active() && bo2_unc_lobby_poll(reason,sizeof reason)==2);
    sleepMs(700);
    assert(!bo2_unc_active() && bo2_unc_lobby_poll(reason,sizeof reason)==3 && std::string(reason).find("stopped responding")!=std::string::npos);
    // A send or a receive after the deadline sees the closed route, not a live one.
    startLobby();sleepMs(250);
    sends=originalSends;send(body,hostIp,hostPort,4);assert(originalSends==sends+1);
    assert(bo2_unc_lobby_poll(reason,sizeof reason)==3);
    bo2_unc_lobby_set_deadlines(30000,30000,30000);

    // ---- Cancelled (guest exit) ----
    startLobby();bo2_unc_stop();
    assert(!bo2_unc_active() && !bo2_unc_lobby_active() && bo2_unc_lobby_poll(reason,sizeof reason)==4);

    // ---- After the end UNC is not active, and a match route is an ordinary one: its sends are not dropped ----
    assert(!bo2_unc_active() && bo2_unc_start(client,loopback,hostPort) && bo2_unc_active() && !bo2_unc_lobby_active());
    sends=originalSends;send(body,other,hostPort,4);assert(originalSends==sends+1);
    assert(send({'t','e','s','t'},hostIp,hostPort,4)==1 && serverRecv(got) && got.size()==4);
    bo2_unc_stop();
    assert(!bo2_unc_active());
    close(client);close(server);
    puts("UNC transport lobby mode: PASS");
}
