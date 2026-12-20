// The relay fallback in the UNC transport: the direct-failed detector (counts, time bound, reset by any datagram, match
// or lobby joins), the single claim, the held socket, and the redirect to the relay endpoint with the game none the wiser.
// Build as the transport test in docs/UNC.md, with this file in its place.
#include "win32_shim.h"
#include "UNCJoin.h"
#include "UNCRelay.h"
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
extern "C" bool bo2_unc_watch_direct(bool);
extern "C" int bo2_unc_relay_begin();
extern "C" bool bo2_unc_relay_ready(const char*,uint16_t);
extern "C" void bo2_unc_relay_failed();
extern "C" void bo2_unc_relay_set_timing(int64_t,unsigned,int64_t);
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
static int udp(sockaddr_in &address) {
    int fd=socket(AF_INET,SOCK_DGRAM,0);
    address={};address.sin_family=AF_INET;address.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
    assert(!bind(fd,(sockaddr*)&address,sizeof(address)));
    socklen_t size=sizeof(address);assert(!getsockname(fd,(sockaddr*)&address,&size));
    return fd;
}
int main() {
    State state{};
    sockaddr_in hostAddress{},relayAddress{},clientAddress{};
    int host=udp(hostAddress),relay=udp(relayAddress),client=udp(clientAddress);
    const uint32_t hostIp=hostAddress.sin_addr.s_addr;
    const uint16_t hostPort=ntohs(hostAddress.sin_port),relayPort=ntohs(relayAddress.sin_port);
    const char *loopback="127.0.0.1";
    auto send=[&](const std::vector<uint8_t> &payload) {   // the game sends to the logical (direct) host address
        state.gpr.rsp.dword=100;
        win32_mem_write32(104,0);win32_mem_write32(108,uint32_t(payload.size()));win32_mem_write32(112,300);
        for(size_t i=0;i<payload.size();++i)testMemory[300+i]=payload[i];
        win32_mem_write32(116,hostIp);win32_mem_write32(120,hostPort);win32_mem_write32(124,4);
        bo2_unc_send(&state,0,nullptr);return state.gpr.rax.dword;
    };
    auto text=[](const char *t){return std::vector<uint8_t>(t,t+strlen(t));};
    auto challenge=[&]{return send(text("\xff\xff\xff\xff" "getchallenge 7"));};
    auto frame=[&](const char *payload) {
        std::vector<uint8_t> f{0x57,4,0x40};
        for(const char *c=payload;*c;++c)f.push_back(uint8_t(*c));
        uint16_t check=checksum(f.data()+3,f.size()-3);f.push_back(uint8_t(check));f.push_back(uint8_t(check>>8));return f;
    };
    auto fromSocket=[&](int from,const char *payload) {
        auto f=frame(payload);
        assert(sendto(from,f.data(),f.size(),0,(sockaddr*)&clientAddress,sizeof(clientAddress))==ssize_t(f.size()));
        sleepMs(30);
    };
    // One receive call; true when a datagram was delivered to the guest. The stamped address is at 400.
    auto receive=[&]() {
        memset(testMemory+400,0xee,20);
        state.gpr.rsp.dword=100;win32_mem_write32(104,400);win32_mem_write32(108,500);
        win32_mem_write32(508,600);win32_mem_write32(516,1500);
        int before=originalReceives;bo2_unc_receive(&state,0,nullptr);
        return originalReceives==before;
    };
    auto arrived=[&](int fd) {pollfd p{fd,POLLIN,0};if(poll(&p,1,60)!=1)return false;char b[2048];recvfrom(fd,b,sizeof b,0,nullptr,nullptr);return true;};
    auto drain=[&](int fd) {pollfd p{fd,POLLIN,0};char b[2048];while(poll(&p,1,0)==1)recvfrom(fd,b,sizeof b,0,nullptr,nullptr);};
    auto start=[&]() {assert(bo2_unc_start(client,loopback,hostPort));drain(host);drain(relay);};
    // Quick bounds so the test need not wait seconds: 300 ms and 3 probes.
    bo2_unc_relay_set_timing(300,3,400);

    // A silent lobby route can be watched. An absent route or an acknowledged punch cannot.
    assert(!bo2_unc_watch_direct(false) && bo2_unc_relay_begin()==-2 && !bo2_unc_relay_ready(loopback,relayPort));
    assert(bo2_unc_join_lobby(client,loopback,hostPort) && bo2_unc_watch_direct(false) && bo2_unc_relay_begin()==-1);
    bo2_unc_stop();
    start();assert(!bo2_unc_watch_direct(true) && bo2_unc_relay_begin()==-2);
    for(int i=0;i<4;++i)challenge();
    sleepMs(400);assert(bo2_unc_relay_begin()==-2);                    // a punch that was acknowledged: never a fallback
    bo2_unc_stop();

    // ---- Counts and time bound: both are needed, probes only count while armed ----
    start();challenge();challenge();
    sleepMs(450);assert(bo2_unc_relay_begin()==-2);                    // not armed: probes are not counted, no fallback
    assert(bo2_unc_watch_direct(false) && !bo2_unc_watch_direct(false));   // armed late: probes sent before do not count
    challenge();challenge();assert(bo2_unc_relay_begin()==-1);         // two counted probes, time not yet
    challenge();assert(bo2_unc_relay_begin()==-1);                     // three probes, 300 ms not yet
    sleepMs(350);{int fd=bo2_unc_relay_begin();assert(fd>=0);close(fd);}   // now both bounds are met
    // Non-"getchallenge" traffic never counts.
    bo2_unc_stop();start();assert(bo2_unc_watch_direct(false));
    assert(send(text("\xff\xff\xff\xff" "getinfo 7"))==1 && send(text("\xff\xff\xff\xff" "connect \"\\x\""))!=2);
    for(int i=0;i<5;++i)send(text("\xff\xff\xff\xff" "getstatus"));
    sleepMs(450);assert(bo2_unc_relay_begin()==-1);
    bo2_unc_stop();

    // ---- Any datagram from the peer resets the watch for good (also the host's own punch) ----
    start();assert(bo2_unc_watch_direct(false));
    challenge();challenge();challenge();
    fromSocket(relay,"statresponse");assert(!receive());               // not from the peer: dropped, proves nothing
    fromSocket(host,"hello");assert(receive());                        // from the peer: delivered
    sleepMs(400);assert(bo2_unc_relay_begin()==-2);                    // the direct way works
    bo2_unc_stop();
    start();assert(bo2_unc_watch_direct(false));
    challenge();challenge();challenge();
    {
        uint8_t punch[12]={'T','6','P','U','N','C','H',2,1,2,3,4};
        assert(sendto(host,reinterpret_cast<char*>(punch),12,0,(sockaddr*)&clientAddress,sizeof(clientAddress))==12);sleepMs(30);
        receive();assert(arrived(host));                               // answered with T6PACK
    }
    sleepMs(400);assert(bo2_unc_relay_begin()==-2);
    bo2_unc_stop();

    // ---- The fallback: one claim, a held socket, the redirect, the game none the wiser ----
    start();assert(bo2_unc_watch_direct(false));
    challenge();sleepMs(120);challenge();sleepMs(120);challenge();
    assert(arrived(host));drain(host);
    assert(bo2_unc_relay_begin()==-1);
    sleepMs(100);
    int resolver=bo2_unc_relay_begin();assert(resolver>=0);            // the direct way failed: the claim hands out the socket
    assert(bo2_unc_relay_begin()==-1);                                 // the claim is made once; nobody else gets the socket
    // Held: sends are swallowed, receives leave the socket to the resolver.
    assert(challenge()==1 && !arrived(host) && !arrived(relay));
    {   // The resolver's socket is the route's socket: its replies arrive from the indexer and stay unread by the game.
        sockaddr_in indexerAddress{};int indexer=udp(indexerAddress);
        const char *request="T6IX1 join cookie ABC123 relay own-id 1234";
        assert(sendto(resolver,request,int(strlen(request)),0,(sockaddr*)&indexerAddress,sizeof(indexerAddress))>0);
        char buffer[256];sockaddr_in from{};socklen_t size=sizeof(from);
        pollfd p{indexer,POLLIN,0};assert(poll(&p,1,500)==1);
        assert(recvfrom(indexer,buffer,sizeof buffer,0,(sockaddr*)&from,&size)>0 && from.sin_port==clientAddress.sin_port);
        const char *reply="T6IX1 joinok ABC123 0 21500 match relay";
        assert(sendto(indexer,reply,int(strlen(reply)),0,(sockaddr*)&clientAddress,sizeof(clientAddress))>0);sleepMs(30);
        assert(!receive());                                            // the transport did not eat it
        pollfd q{resolver,POLLIN,0};assert(poll(&q,1,500)==1);         // the resolver can read it
        assert(recvfrom(resolver,buffer,sizeof buffer,0,nullptr,nullptr)==ssize_t(strlen(reply)));
        close(indexer);
    }
    close(resolver);
    assert(!bo2_unc_relay_ready("not an address",relayPort) );         // refused: the fallback is given up
    assert(!bo2_unc_relay_ready(loopback,relayPort) && bo2_unc_relay_begin()==-2);
    bo2_unc_stop();

    start();assert(bo2_unc_watch_direct(false));
    challenge();sleepMs(120);challenge();sleepMs(120);challenge();sleepMs(100);
    resolver=bo2_unc_relay_begin();assert(resolver>=0);close(resolver);
    assert(!bo2_unc_relay_ready(loopback,0));                          // no port
    assert(bo2_unc_relay_begin()==-2);
    bo2_unc_stop();

    start();assert(bo2_unc_watch_direct(false));
    challenge();sleepMs(120);challenge();sleepMs(120);challenge();sleepMs(100);
    drain(host);
    resolver=bo2_unc_relay_begin();assert(resolver>=0);close(resolver);
    assert(bo2_unc_relay_ready(loopback,relayPort) && !bo2_unc_relay_ready(loopback,relayPort));
    assert(bo2_unc_relay_begin()==-2);                                 // never a second fallback
    uint32_t ip;uint16_t port;assert(bo2_unc_peer(&ip,&port) && ip==hostIp && port==hostPort);   // the game's peer is unchanged
    // Sends to the logical address go to the relay endpoint, framed as before.
    assert(challenge()==1 && arrived(relay) && !arrived(host));
    // Replies: only the relay is accepted, and the guest is shown the direct host address it knows.
    fromSocket(host,"late direct packet");assert(!receive());
    fromSocket(relay,"challengeResponse 1");assert(receive());
    assert(le32(reinterpret_cast<uint8_t*>(testMemory+400))==hostIp && (testMemory[404]|(testMemory[405]<<8))==hostPort);
    assert(testMemory[408]==4);
    bo2_unc_stop();                                                    // the join ends: everything is cleared
    assert(!bo2_unc_active() && !bo2_unc_relay_ready(loopback,relayPort) && bo2_unc_relay_begin()==-2);

    // ---- A silent relay, and a fallback that failed (the direct route resumes, no second try) ----
    start();assert(bo2_unc_watch_direct(false));
    challenge();sleepMs(120);challenge();sleepMs(120);challenge();sleepMs(100);
    resolver=bo2_unc_relay_begin();assert(resolver>=0);close(resolver);
    bo2_unc_relay_failed();assert(bo2_unc_relay_begin()==-2);
    drain(host);assert(challenge()==1 && arrived(host) && !arrived(relay));   // direct traffic again
    fromSocket(host,"late reply");assert(receive());
    bo2_unc_stop();

    // ---- Stopping while the fallback is being resolved: a late answer installs nothing ----
    start();assert(bo2_unc_watch_direct(false));
    challenge();sleepMs(120);challenge();sleepMs(120);challenge();sleepMs(100);
    resolver=bo2_unc_relay_begin();assert(resolver>=0);close(resolver);
    bo2_unc_stop();assert(!bo2_unc_relay_ready(loopback,relayPort));
    start();assert(bo2_unc_watch_direct(false) && bo2_unc_relay_begin()==-1);   // the next join starts clean
    bo2_unc_stop();
    std::puts("UNC transport relay fallback: PASS");
}
