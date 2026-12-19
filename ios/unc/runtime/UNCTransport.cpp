// UNC datagram transport. No Plutonium framing or Steam ticket rewriting.
// Configuration is performed after guest startup; the UDP socket is duplicated
// so the indexer route and game packets retain the same NAT mapping.
#include "win32_shim.h"
#include "../common/UNCJoin.h"
#include "UNCWireSchema.h"
#include "UNCLobby.h"
#include "UNCRelay.h"
#include "UNCPing.h"
#include <sys/time.h>
#include <sys/uio.h>
#include "../common/UNCHostLAN.h"
#include <arpa/inet.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <unistd.h>
#include <array>
#include <algorithm>
#include <atomic>
#include <chrono>
#include <charconv>
#include <mutex>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <string>

extern "C" void *pluto_original_send(State*,uint32_t,void*);
extern "C" void *pluto_original_receive(State*,uint32_t,void*);
extern "C" bool bo2_pluto_active();
namespace {
std::atomic<int> channel{-1};
std::atomic<int> hostChannel{-1};
std::atomic<bool> crossplayHost{false};
std::array<BO2UNCHostPeer,18> hostPeers{};
size_t hostPeerCount=0;
bool hostPeer(uint32_t ip,uint16_t port){
    for(size_t i=0;i<hostPeerCount;++i)
        if(hostPeers[i].ip==ip && hostPeers[i].port==port)return true;
    return false;
}
bool lanAddress(uint32_t ip){
    const uint32_t n=ntohl(ip);
    return n>>24==127 || n>>24==10 || n>>20==0xac1 || n>>16==0xc0a8;
}
// endpoint is the host as the game addresses it (the logical peer: send matching, peer queries, the address the game
// is shown). wire is where datagrams really go and where replies must come from: the same, until the one relay
// fallback redirects it (UNCRelay.h). The game is never told about the relay, so its connection carries on unchanged.
sockaddr_in endpoint{};
sockaddr_in wire{};
// Watches the direct route and hands out the single relay fallback.
bo2unc::DirectWatch watch;
int64_t directTrialMs=watch.quietMs;
// What the direct trial heard from anywhere but the host's own address and port (counts only, no addresses): a
// datagram from the host's address on another port is how a symmetric NAT on its side looks.
unsigned trialOtherPort=0,trialOtherAddress=0;
int trialPortDelta=0;
std::array<uint8_t,20> guestPeer{};
bool haveGuestPeer=false;
std::mutex mutex;
// A lobby join runs the retail party prober instead of a connect command. The prober addresses the host
// with the port the retail code forces (0x1370). The join has a defined life (UNCLobby.h): it is requested
// with the route, the guest starts it once, and it ends on every outcome, which closes the route. Only while
// it is in progress do the lobby-only behaviours below and the guest hooks apply. lobbyLive mirrors
// lobby.active() so bo2_unc_active can skip the lock when no lobby join exists.
bo2unc::LobbyJoin lobby;
std::atomic<bool> lobbyLive{false};
uint32_t expectedNetFields=1437611153;
// The last datagram accepted from the host (steady clock ms, -1 none yet on this route) and what the app can ask about
// the last session the game ended. The record outlives the route: a disconnect closes it, and the launcher reads this
// afterwards to tell a match that ended from a leave, a kick or a lost host (see UNCFlow.h).
int64_t lastHostMs=-1;
// Splits the scoreboard ping into network path, socket wait and answer time (UNCPing.h). Wall clock microseconds,
// the clock of the kernel's receive timestamp.
bo2unc::PingStats ping;
int64_t wallUs(){timeval tv;gettimeofday(&tv,nullptr);return int64_t(tv.tv_sec)*1000000+tv.tv_usec;}
struct DropRecord {uint32_t sequence=0,caller=0;bool hostHeard=false;int64_t quietMs=-1;} lastDrop;
std::string mapNotification;
bool pendingMap=false;
uint8_t mapRoute=4;
int64_t nowMs(){
    return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
void stopLocked() {
    int fd=channel.exchange(-1);
    if(fd>=0)close(fd);
    endpoint={};wire={};watch.reset();guestPeer.fill(0);haveGuestPeer=false;
    trialOtherPort=trialOtherAddress=0;trialPortDelta=0;
    if(lobby.cancel())fprintf(stderr,"[unc-game] lobby join cancelled\n");
    lobbyLive=false;
    mapNotification.clear();pendingMap=false;mapRoute=4;
    expectedNetFields=1437611153;
    if(fd>=0)fprintf(stderr,"[unc-game] disconnected: closed UDP route and cleared peer/map state\n");
}
// The lobby join ended (the machine already recorded how): close the route so UNC is no longer active.
void lobbyEndedLocked(const char *why) {
    fprintf(stderr,"[unc-game] lobby join ended: %s\n",why);
    stopLocked();
}
void noteRelayEvent(bo2unc::RelayEvent event) {
    if(event==bo2unc::RelayEvent::RelayAnswered)fprintf(stderr,"[unc-game] relay route answered: the host replied through the relay\n");
    else if(event==bo2unc::RelayEvent::RelayQuiet)fprintf(stderr,"[unc-game] relay route got no reply either\n");
}
void tickLocked() {
    if(lobby.tick(nowMs()))lobbyEndedLocked("deadline passed");
    noteRelayEvent(watch.tick(nowMs()));
}
void result(State &s,uint32_t value){s.gpr.rax.dword=value;win32_cdecl_ret(s);}
// Retail Sys_Checksum: big-endian pairs, but an odd final byte is unshifted.
uint16_t checksum(const uint8_t *data,size_t size) {
    uint32_t sum=0;
    while(size>=2){sum+=(uint32_t(data[0])<<8)|data[1];data+=2;size-=2;}
    if(size)sum+=*data;
    while(sum>>16)sum=(sum&65535)+(sum>>16);
    return uint16_t(~sum);
}
void logPacket(const char *direction,const uint8_t *data,size_t size) {
    if(size<5 || memcmp(data,"\xff\xff\xff\xff",4))return;
    char command[33]={};size_t n=0;
    while(n<32 && n+4<size && data[n+4]>32 && data[n+4]<127){command[n]=data[n+4];++n;}
    fprintf(stderr,"[unc-game] %s %s bytes=%zu\n",direction,command,size);
}
}
extern "C" bool bo2_unc_active() {
    if(lobbyLive.load()) {
        std::lock_guard<std::mutex> guard(mutex);
        tickLocked();
    }
    return channel.load()>=0;
}
extern "C" bool bo2_unc_host_lan_active(){return hostChannel.load()>=0;}
extern "C" bool bo2_unc_host_crossplay_active(){return hostChannel.load()>=0 && crossplayHost.load();}
extern "C" bool bo2_unc_host_lan_peer(uint32_t ip,uint16_t port){
    if(hostChannel<0)return false;
    std::lock_guard<std::mutex> guard(mutex);
    return hostChannel>=0 && hostPeer(ip,port);
}
namespace {
bool parseLanEndpoint(const std::string &value,BO2UNCHostPeer &peer){
    size_t colon=value.find(':');
    if(colon==value.npos || colon>15 || !colon || value.size()>21)return false;
    unsigned port=0;
    auto parsed=std::from_chars(value.data()+colon+1,value.data()+value.size(),port);
    in_addr ip{};
    if(parsed.ec!=std::errc{} || parsed.ptr!=value.data()+value.size() || !port || port>65535 ||
       inet_pton(AF_INET,value.substr(0,colon).c_str(),&ip)!=1 || !lanAddress(ip.s_addr))return false;
    peer={ip.s_addr,uint16_t(port)};return true;
}
}
extern "C" bool bo2_unc_host_lan_open(const char *bindEndpoint,const char *peerEndpoints){
    BO2UNCHostPeer local{};
    if(!bindEndpoint || !peerEndpoints || strnlen(bindEndpoint,22)>21 ||
       strnlen(peerEndpoints,400)>=400 || !parseLanEndpoint(bindEndpoint,local))return false;
    std::array<BO2UNCHostPeer,18> peers{};
    const std::string list(peerEndpoints);
    size_t at=0,count=0;
    while(true){
        size_t comma=list.find(',',at);
        if(count==peers.size() || !parseLanEndpoint(list.substr(at,comma-at),peers[count]))return false;
        ++count;
        if(comma==std::string::npos)break;
        at=comma+1;
    }
    int fd=socket(AF_INET,SOCK_DGRAM,0);
    if(fd<0)return false;
    sockaddr_in addr{};addr.sin_family=AF_INET;addr.sin_addr.s_addr=local.ip;addr.sin_port=htons(local.port);
    bool started=!bind(fd,reinterpret_cast<sockaddr*>(&addr),sizeof(addr)) && bo2_unc_host_lan_start(fd,peers.data(),count);
    close(fd);
    return started;
}
static bool startHost(int fd,const BO2UNCHostPeer *peers,size_t count,bool crossplay){
    std::lock_guard<std::mutex> guard(mutex);
    if(channel>=0 || hostChannel>=0 || bo2_pluto_active() || !peers || !count || count>hostPeers.size())return false;
    sockaddr_in local{},connected{};
    socklen_t length=sizeof(local);
    int type=0;
    socklen_t typeSize=sizeof(type);
    if(getsockopt(fd,SOL_SOCKET,SO_TYPE,&type,&typeSize) || type!=SOCK_DGRAM ||
       getsockname(fd,reinterpret_cast<sockaddr*>(&local),&length) || local.sin_family!=AF_INET ||
       !local.sin_port || !lanAddress(local.sin_addr.s_addr) ||
       !getpeername(fd,reinterpret_cast<sockaddr*>(&connected),&length))return false;
    for(size_t i=0;i<count;++i)if(!peers[i].port || !lanAddress(peers[i].ip))return false;
    int copy=dup(fd);
    if(copy<0)return false;
    std::copy_n(peers,count,hostPeers.begin());
    hostPeerCount=count;
    crossplayHost=crossplay;
    hostChannel=copy;
    return true;
}
extern "C" bool bo2_unc_host_lan_start(int fd,const BO2UNCHostPeer *peers,size_t count){
    return startHost(fd,peers,count,false);
}
extern "C" bool bo2_unc_host_crossplay_start(int fd,const BO2UNCHostPeer *peers,size_t count){
    return startHost(fd,peers,count,true);
}
extern "C" void bo2_unc_host_lan_stop(){
    std::lock_guard<std::mutex> guard(mutex);
    const int fd=hostChannel.exchange(-1);
    if(fd>=0)close(fd);
    hostPeerCount=0;
    crossplayHost=false;
}
extern "C" void bo2_unc_stop() {
    std::lock_guard<std::mutex> guard(mutex);
    stopLocked();
}
// CL_Disconnect for a local client. caller is the guest return address (logged when a lobby join ends).
extern "C" void bo2_unc_disconnected(uint32_t localClient,bool connectReset,uint32_t caller) {
    if(localClient!=0)return;
    std::lock_guard<std::mutex> guard(mutex);
    tickLocked();
    if(channel.load()<0)return;
    if(lobby.enterMatch(caller,nowMs())){
        fprintf(stderr,"[unc-game] host started match: keeping party route for game connection\n");
        return;
    }
    if(lobby.active() && lobby.phase()!=bo2unc::LobbyPhase::Playing) {
        // The one disconnect a lobby join must ignore: the frontend's own, issued before the join request is
        // out (while the route waits for the guest, and inside the guest's start calls). Any later disconnect
        // is the user leaving the lobby (or the game giving up on it) and ends the join.
        if(lobby.disconnect()){
            fprintf(stderr,"[unc-game] frontend disconnect from 0x%x\n",unsigned(caller));
            lobbyEndedLocked("the frontend disconnected");
        } else fprintf(stderr,"[unc-game] lobby join: ignored the frontend's start-up disconnect (0x%x)\n",unsigned(caller));
        return;
    }
    // CL_Connect_f calls CL_Disconnect before its first packet. Preserve only
    // that initial reset; a later connect must obtain a fresh directory route.
    if(connectReset && !haveGuestPeer)return;
    // A real end of the session (not the connect command's own reset): record who called and whether the host was live.
    lastDrop.sequence++;lastDrop.caller=caller;lastDrop.hostHeard=lastHostMs>=0;
    lastDrop.quietMs=lastHostMs>=0?nowMs()-lastHostMs:-1;
    fprintf(stderr,"[unc-game] session ended by a disconnect from 0x%x (host %s)\n",unsigned(caller),
            lastDrop.hostHeard?(lastDrop.quietMs>4000?"quiet":"live"):"never heard");
    stopLocked();
}
// The most recent session end: a counter that grows by one for every real disconnect of an active route, the caller
// address, whether the host was ever heard on that route, and the milliseconds since its last datagram (-1 unknown).
extern "C" bool bo2_unc_last_disconnect(uint32_t *sequence,uint32_t *caller,bool *hostHeard,int32_t *quietMs) {
    std::lock_guard<std::mutex> guard(mutex);
    if(!sequence)return false;
    *sequence=lastDrop.sequence;
    if(caller)*caller=lastDrop.caller;
    if(hostHeard)*hostHeard=lastDrop.hostHeard;
    if(quietMs)*quietMs=lastDrop.quietMs>INT32_MAX?INT32_MAX:int32_t(lastDrop.quietMs);
    return true;
}
static bool setMap(const char *map,const char *type,const char *prefix) {
    std::lock_guard<std::mutex> guard(mutex);
    auto valid=[](const char *text,size_t maximum) {
        if(!text || !*text)return false;
        size_t n=0;
        for(;text[n];++n)if(n>=maximum || !((text[n]>='a'&&text[n]<='z') ||
            (text[n]>='0'&&text[n]<='9') || text[n]=='_'))return false;
        return true;
    };
    if(channel.load()>=0 || !valid(map,63) || strncmp(map,prefix,3) || !map[3] || !valid(type,31))return false;
    mapNotification=std::string("\xff\xff\xff\xff" "loadingnewmap\n")+map+"\n"+type;
    return true;
}
extern "C" bool bo2_unc_set_map(const char *map,const char *type) { return setMap(map,type,"mp_"); }
extern "C" bool bo2_unc_set_zombies_map(const char *map,const char *type) { return setMap(map,type,"zm_"); }
extern "C" bool bo2_unc_is_peer_address(uint32_t ip,uint16_t port) {
    std::lock_guard<std::mutex> guard(mutex);
    return channel.load()>=0 && ip==endpoint.sin_addr.s_addr && port==ntohs(endpoint.sin_port);
}
extern "C" bool bo2_unc_is_peer_text(const char *text) {
    std::lock_guard<std::mutex> guard(mutex);
    if(channel.load()<0 || !text)return false;
    char ip[INET_ADDRSTRLEN],address[INET_ADDRSTRLEN+6];
    if(!inet_ntop(AF_INET,&endpoint.sin_addr,ip,sizeof ip))return false;
    snprintf(address,sizeof address,"%s:%u",ip,unsigned(ntohs(endpoint.sin_port)));
    return !strcmp(address,text);
}
extern "C" bool bo2_unc_set_netfield_checksum(uint32_t value) {
    std::lock_guard<std::mutex> guard(mutex);
    if(channel.load()>=0 || (value!=1437611153 && value!=71093125))return false;
    expectedNetFields=value;return true;
}
namespace {
bool startLocked(int socketFD,const char *ip,uint16_t port) {
    if(channel.load()>=0 || hostChannel>=0 || bo2_pluto_active() || socketFD<0 || !ip || !port)return false;
    sockaddr_in address{};address.sin_family=AF_INET;address.sin_len=sizeof(address);address.sin_port=htons(port);
    if(inet_pton(AF_INET,ip,&address.sin_addr)!=1)return false;
    int type=0;socklen_t size=sizeof(type);
    if(getsockopt(socketFD,SOL_SOCKET,SO_TYPE,&type,&size) || type!=SOCK_DGRAM)return false;
    int fd=dup(socketFD);if(fd<0)return false;
    if(fcntl(fd,F_SETFL,fcntl(fd,F_GETFL,0)|O_NONBLOCK)<0){close(fd);return false;}
    endpoint=address;wire=address;watch.reset();haveGuestPeer=false;pendingMap=false;lastHostMs=-1;channel.store(fd);
    ping.reset();{int on=1;setsockopt(fd,SOL_SOCKET,SO_TIMESTAMP,&on,sizeof on);}
    fprintf(stderr,"[unc-game] UDP route installed\n");return true;
}
}
extern "C" bool bo2_unc_start(int socketFD,const char *ip,uint16_t port) {
    std::lock_guard<std::mutex> guard(mutex);
    return startLocked(socketFD,ip,port);
}
// Same route as bo2_unc_start, for a host that is in its lobby: the guest joins its party.
extern "C" bool bo2_unc_join_lobby(int socketFD,const char *ip,uint16_t port) {
    std::lock_guard<std::mutex> guard(mutex);
    if(!startLocked(socketFD,ip,port))return false;
    lobby.request(nowMs());lobbyLive=true;
    fprintf(stderr,"[unc-game] lobby join requested\n");return true;
}
// The party hooks apply: the guest is starting the join, joining, or in the party. False once it has ended.
extern "C" bool bo2_unc_lobby_active() {
    std::lock_guard<std::mutex> guard(mutex);
    tickLocked();
    return channel.load()>=0 && lobby.joining();
}
// The party join has not been started in the guest yet (guest UI thread).
extern "C" bool bo2_unc_lobby_start_pending() {
    std::lock_guard<std::mutex> guard(mutex);
    tickLocked();
    return channel.load()>=0 && lobby.phase()==bo2unc::LobbyPhase::Pending;
}
// Claims the start, once, before the guest makes its start calls; false if there is nothing to start.
extern "C" bool bo2_unc_lobby_start_begin() {
    std::lock_guard<std::mutex> guard(mutex);
    tickLocked();
    return channel.load()>=0 && lobby.begin();
}
// The guest's start calls are done: the join request is out and its wait begins.
extern "C" void bo2_unc_lobby_start_done() {
    std::lock_guard<std::mutex> guard(mutex);
    lobby.started(nowMs());
}
// The app's view of the join: 0 none, 1 starting or joining, 2 established, 3 ended with a reason (copied to
// reason, consumed), 4 ended without a failure (left or cancelled; consumed).
extern "C" int bo2_unc_lobby_poll(char *reason,size_t size) {
    std::lock_guard<std::mutex> guard(mutex);
    tickLocked();
    if(reason && size)reason[0]=0;
    if(lobby.phase()==bo2unc::LobbyPhase::Playing)return 2;
    if(lobby.active())return lobby.phase()==bo2unc::LobbyPhase::Established?2:1;
    std::string why;
    switch(lobby.take(why)) {
    case bo2unc::LobbyOutcome::Failed:
        if(reason && size)snprintf(reason,size,"%s",why.c_str());
        return 3;
    case bo2unc::LobbyOutcome::None:return 0;
    default:return 4;
    }
}
// Test hook: shorter deadlines (milliseconds, 0 keeps a value) so tests need not wait seconds.
extern "C" void bo2_unc_lobby_set_deadlines(int64_t pending,int64_t join,int64_t silence) {
    std::lock_guard<std::mutex> guard(mutex);
    if(pending)lobby.pendingMs=pending;
    if(join)lobby.joinMs=join;
    if(silence)lobby.silenceMs=silence;
}
// Match joins only: watch the direct route just installed by bo2_unc_start. punchAcknowledged is the host's answer to
// our NAT punch; an acknowledged punch is not watched. False when there is nothing to watch.
extern "C" bool bo2_unc_watch_direct(bool punchAcknowledged) {
    std::lock_guard<std::mutex> guard(mutex);
    if(channel.load()<0)return false;
    const bool armed=watch.arm(punchAcknowledged);
    trialOtherPort=trialOtherAddress=0;trialPortDelta=0;
    // The party prober runs out of retries around nine seconds. Give its
    // unanswered probes a shorter direct trial so it can finish over relay.
    watch.quietMs=lobby.active() && directTrialMs>1500 ? 1500 : directTrialMs;
    fprintf(stderr,"[unc-game] direct route %s\n",armed?"watched for a relay fallback":"not watched (punch acknowledged)");
    return armed;
}
// Polled by the app while a direct match route is watched. >=0: the direct way failed; this is a duplicate of the
// route's socket (the caller owns it and closes it) for the one relay request, and the transport holds all traffic
// until bo2_unc_relay_ready / bo2_unc_relay_failed. -1: keep waiting. -2: the watch is over (the host answered, the
// fallback was already taken, the join ended): stop polling. The claim is made once per join.
extern "C" int bo2_unc_relay_begin() {
    std::lock_guard<std::mutex> guard(mutex);
    tickLocked();
    if(channel.load()<0)return -2;
    switch(watch.phase()) {
    case bo2unc::RelayPhase::Watching:
        if(!watch.failed(nowMs()))return -1;
        {
            watch.claim(nowMs());
            int fd=dup(channel.load());
            if(fd<0){watch.relayFailed();return -2;}
            fprintf(stderr,"[unc-game] direct trial: %u probes sent, nothing from the host; from its address on another port %u%s, from other addresses %u\n",
                    watch.sends(),trialOtherPort,trialOtherPort?(" (first one "+std::to_string(trialPortDelta)+" from the listed port)").c_str():"",trialOtherAddress);
            fprintf(stderr,"[unc-game] direct route got no reply, trying relay\n");
            return fd;
        }
    case bo2unc::RelayPhase::Claimed:return -1;
    default:return -2;
    }
}
// The relay request was answered: from now on datagrams go to (and replies are accepted only from) this endpoint,
// on the same socket. Only valid for a claimed fallback; an invalid endpoint or a closed route gives the fallback up.
extern "C" bool bo2_unc_relay_ready(const char *ip,uint16_t port) {
    std::lock_guard<std::mutex> guard(mutex);
    if(channel.load()<0 || !watch.held())return false;
    sockaddr_in address{};address.sin_family=AF_INET;address.sin_len=sizeof(address);address.sin_port=htons(port);
    if(!ip || !port || inet_pton(AF_INET,ip,&address.sin_addr)!=1 || !address.sin_addr.s_addr){
        watch.relayFailed();fprintf(stderr,"[unc-game] relay route refused: bad endpoint\n");return false;
    }
    wire=address;watch.relayReady(nowMs());
    fprintf(stderr,"[unc-game] relay route installed on the same socket; waiting for the host\n");return true;
}
// The relay request failed: release the socket; the direct route carries on alone and there is no second try.
extern "C" void bo2_unc_relay_failed() {
    std::lock_guard<std::mutex> guard(mutex);
    if(watch.relayFailed())fprintf(stderr,"[unc-game] relay fallback failed; staying on the direct route\n");
}
// Test hook: shorter time bounds (milliseconds, 0 keeps a value) and probe count (0 keeps the value) for the watch.
extern "C" void bo2_unc_relay_set_timing(int64_t quiet,unsigned minSends,int64_t relayQuiet) {
    std::lock_guard<std::mutex> guard(mutex);
    if(quiet)directTrialMs=watch.quietMs=quiet;
    if(minSends)watch.minSends=minSends;
    if(relayQuiet)watch.relayQuietMs=relayQuiet;
}
// The route's endpoint: ip as the guest holds it (network order bytes), port in host order.
extern "C" bool bo2_unc_peer(uint32_t *ip,uint16_t *port) {
    std::lock_guard<std::mutex> guard(mutex);
    if(channel.load()<0 || !ip || !port)return false;
    *ip=endpoint.sin_addr.s_addr;*port=ntohs(endpoint.sin_port);return true;
}
#if defined(BO2_TARGET_ZMS)
// ui_zm_mapstartlocation of the hosting game, for the info answer (t6zm 0x28a6498 holds the dvar_t pointer; type at +0x10,
// 7 = enum; the string pointer at +0x18, as Dvar_GetString 0x7560f0 reads it). "" when unset or not a plain token.
static std::string hostZombiesLocation() {
    const uint32_t dvar=win32_mem_read32(0x28a6498);
    if(dvar<0x10000 || win32_mem_read32(dvar+0x10)==7)return {};
    const uint32_t text=win32_mem_read32(dvar+0x18);
    if(text<0x10000)return {};
    std::string out;
    for(uint32_t i=0;i<32;++i){
        const char c=char(win32_mem_read8(text+i));
        if(!c)return out;
        out.push_back(c);
    }
    return {};
}
#endif
extern "C" void *bo2_unc_send(State *s,uint32_t pc,void *mem) {
    std::unique_lock<std::mutex> guard(mutex);
    tickLocked();
    uint32_t address=s->gpr.rsp.dword+16;
    const uint32_t kind=win32_mem_read32(address+8);
    // SV_SendInfoResponse marks its answer as a broadcast (type 3) but keeps the asking guest's address.
    bool hosted=kind==4;
    if(hostChannel>=0 && crossplayHost && kind==3 && hostPeer(win32_mem_read32(address),uint16_t(win32_mem_read32(address+4)))){
        uint8_t head[18];
        const uint32_t size=win32_arg(*s,1),from=win32_arg(*s,2);
        if(size>=sizeof head && uint64_t(from)+size<=UINT32_MAX){
            for(uint32_t i=0;i<sizeof head;++i)head[i]=win32_mem_read8(from+i);
            hosted=bo2unc::isInfoResponse(head,sizeof head);
        }
    }
    if(hostChannel>=0 && hosted){
        uint32_t ip=win32_mem_read32(address);
        uint16_t port=uint16_t(win32_mem_read32(address+4));
        uint32_t count=win32_arg(*s,1),ptr=win32_arg(*s,2),source=win32_arg(*s,0),target=win32_mem_read32(address+12);
        if(!hostPeer(ip,port) || !count || count>1264 || source>5 || target>5 || uint64_t(ptr)+count>UINT32_MAX){
            result(*s,0);return mem;
        }
        std::array<uint8_t,1269> frame{0x57,4,uint8_t((target<<4)|source)};
        for(uint32_t i=0;i<count;++i)frame[3+i]=win32_mem_read8(ptr+i);
        if (crossplayHost) {
#if defined(BO2_TARGET_ZMS)
            const bool info = count >= 17 && !memcmp(frame.data()+3,"\xff\xff\xff\xff" "infoResponse\n",17);
            const auto location = info ? hostZombiesLocation() : std::string();
            bo2unc::advertiseCrossplayInfo(frame.data()+3,count,1264,location.c_str());
#else
            bo2unc::advertiseCrossplayInfo(frame.data()+3,count);
#endif
        }
        uint16_t check=checksum(frame.data()+3,count);
        frame[count+3]=uint8_t(check);frame[count+4]=uint8_t(check>>8);
        sockaddr_in to{};to.sin_family=AF_INET;to.sin_addr.s_addr=ip;to.sin_port=htons(port);
        auto sent=sendto(hostChannel,frame.data(),count+5,MSG_DONTWAIT,reinterpret_cast<sockaddr*>(&to),sizeof(to));
        result(*s,sent==count+5);return mem;
    }
    // The retail prober forces port 0x1370 on a party host's address; in a lobby join that is the same host.
    const uint32_t hostPort=win32_mem_read32(address+4)&65535;
    const bool inLobby=lobby.joining();
    const bool internet=win32_mem_read32(address+8)==4;
    const bool peer=channel.load()>=0 && win32_mem_read32(address)==endpoint.sin_addr.s_addr &&
        (hostPort==ntohs(endpoint.sin_port) || (inLobby && hostPort==bo2unc::kPartyDirectPort));
    if(channel.load()<0 || !internet || !peer) {
        // The host of a lobby tells its members about other addresses. Game traffic goes to the route's peer
        // only: any other internet destination is dropped here and not handed to the original sender. The
        // guest is told the send failed (not "sent"), so it does not believe the member heard it.
        if(inLobby && internet) {
            static unsigned dropped=0;
            if(dropped++<8 || !(dropped&63))
                fprintf(stderr,"[unc-game] lobby join: dropped a send to a non-peer address (%u so far)\n",dropped);
            result(*s,0);return mem;
        }
        guard.unlock();
        return pluto_original_send(s,pc,mem);
    }
    // The relay fallback is being resolved on this socket: nothing goes out meanwhile. The game cannot tell this
    // from a lost datagram, and its own retries carry on over the relay afterwards.
    if(watch.held()){result(*s,1);return mem;}
    uint32_t count=win32_arg(*s,1),pointer=win32_arg(*s,2);
    // A resolved match route is a server endpoint (NS_SERVER=4). The retail
    // direct-connect command leaves localNetID=0 until the first response.
    uint32_t source=win32_arg(*s,0),target=4;
    // A party message from a controller without a local client carries net id 5 (NS_PACKET).
    if(!count || count>1264 || source>(inLobby?5u:4u) || uint64_t(pointer)+count>UINT32_MAX){result(*s,0);return mem;}
    std::array<uint8_t,65536> bytes;
    for(size_t i=0;i<guestPeer.size();++i)guestPeer[i]=win32_mem_read8(address+i);
    haveGuestPeer=true;
    // PC-derived UNC ports use g_clientPlatform=0: BigShort is ShortNoSwap.
    bytes[0]=0x57;bytes[1]=4;bytes[2]=uint8_t((target<<4)|source);
    for(uint32_t i=0;i<count;++i)bytes[i+3]=win32_mem_read8(pointer+i);
    if(count>=12 && !memcmp(bytes.data()+3,"\xff\xff\xff\xff" "connect ",12)) {
        std::string payload(reinterpret_cast<char*>(bytes.data()+3),count);
        if(!bo2unc::translateConnectCRC(payload,bo2unc::kRetailNetFields,expectedNetFields)) {
            fprintf(stderr,"[unc-game] unsupported local netfield schema\n");result(*s,0);return mem;
        }
        // Android's first CRC call loses the seed when it initializes the CRC
        // table. Its second call returns the retail digest over identical field
        // and party tables. Adapt only this verified schema's handshake digest.
        if(expectedNetFields==71093125) {
            count=uint32_t(payload.size());
            memcpy(bytes.data()+3,payload.data(),count);
            fprintf(stderr,"[unc-game] using verified first-call CRC compatibility\n");
        }
    }
    // Party join request: bytes ff ff ff ff, then "<digit>joinParty" and its terminating NUL (digit 0 to 2).
    // Anything else that merely starts with "joinParty" is not this command and goes out unchanged.
    if(inLobby && count>=15 && !memcmp(bytes.data()+3,"\xff\xff\xff\xff",4) && bytes[7]>='0' && bytes[7]<='2' &&
       !memcmp(bytes.data()+8,"joinParty",10)) {
        // Hosts compare the netfield checksum and the client changelist of a join request.
        if(!bo2unc::rewriteJoinParty(bytes.data()+3,count,expectedNetFields)) {
            fprintf(stderr,"[unc-game] unsupported joinParty layout\n");result(*s,0);return mem;
        }
        watch.probeSent(nowMs());
    }
    uint16_t check=checksum(bytes.data()+3,count);
    bytes[count+3]=uint8_t(check);bytes[count+4]=uint8_t(check>>8);
    if(count>=16 && !memcmp(bytes.data()+3,"\xff\xff\xff\xff" "getchallenge",16))watch.probeSent(nowMs());
    ping.sent(wallUs());
    ssize_t sent=sendto(channel.load(),bytes.data(),count+5,0,(sockaddr*)&wire,sizeof(wire));
    logPacket("send",bytes.data()+3,count);result(*s,sent==count+5);return mem;
}
extern "C" void *bo2_unc_receive(State *s,uint32_t pc,void *mem) {
    std::unique_lock<std::mutex> guard(mutex);
    tickLocked();
    if(hostChannel>=0){
        std::array<uint8_t,1270> frame;
        for(int i=0;i<8;++i){
            sockaddr_in from{};socklen_t len=sizeof(from);
            ssize_t n=recvfrom(hostChannel,frame.data(),frame.size(),MSG_DONTWAIT,reinterpret_cast<sockaddr*>(&from),&len);
            if(n<0)break;
            if(from.sin_family!=AF_INET || !hostPeer(from.sin_addr.s_addr,ntohs(from.sin_port)) ||
               n<6 || n>1269 || frame[0]!=0x57 || frame[1]!=4 || (frame[2]&15)>5 || (frame[2]>>4)>5)continue;
            size_t size=size_t(n)-5;
            uint16_t check=checksum(frame.data()+3,size);
            if(frame[n-2]!=uint8_t(check) || frame[n-1]!=uint8_t(check>>8))continue;
            if(crossplayHost && !bo2unc::receiveCrossplayHandshake(frame.data()+3,size,1264))continue;
            uint32_t sender=win32_arg(*s,0),msg=win32_arg(*s,1),dest=win32_mem_read32(msg+8);
            if(size>win32_mem_read32(msg+16) || uint64_t(dest)+size>UINT32_MAX){result(*s,0);return mem;}
            uint8_t netadr[bo2unc::kNetadrSize];
            bo2unc::buildNetadr(netadr,reinterpret_cast<uint8_t*>(&from.sin_addr.s_addr),ntohs(from.sin_port));
            for(size_t j=0;j<sizeof(netadr);++j)win32_mem_write8(sender+j,netadr[j]);
            win32_mem_write32(sender+12,frame[2]&15);
            for(size_t j=0;j<size;++j)win32_mem_write8(dest+j,frame[3+j]);
            win32_mem_write32(msg+20,uint32_t(size));win32_mem_write32(msg+28,0);win32_mem_write32(msg+44,frame[2]>>4);
            result(*s,1);return mem;
        }
    }
    // Held for the relay fallback: this socket belongs to the resolver until the relay is installed or given up.
    if(channel.load()<0 || watch.held()){guard.unlock();return pluto_original_receive(s,pc,mem);}
    std::array<uint8_t,65536> bytes;sockaddr_in sender{};
    const bool measuring=haveGuestPeer && !lobby.joining();
    if(measuring) {
        const int64_t now=wallUs();
        char line[256];
        ping.poll(now);
        if(ping.report(now,line,sizeof line))fprintf(stderr,"%s\n",line);
        if(ping.probeDue(now)) {
            // The host answers T6PUNCH with T6PACK and the same four bytes, as it did when the route was opened.
            uint8_t probe[12]={'T','6','P','U','N','C','H',2};
            const uint32_t nonce=ping.nonce();memcpy(probe+8,&nonce,4);
            sendto(channel.load(),probe,sizeof probe,0,(sockaddr*)&wire,sizeof(wire));
        }
    }
    for(int attempt=0;haveGuestPeer && attempt<8;++attempt) {
        socklen_t size=sizeof(sender);
        ssize_t count;
        int64_t arrival=0;
        bool synthetic=pendingMap;
        if(synthetic) {
            // Direct UNC joins preload the directory's map. Deliver the retail
            // loading notification after stats are acknowledged, before reading
            // any queued gamestate. No map/config checksum checks are disabled.
            bytes[0]=0x57;bytes[1]=4;bytes[2]=mapRoute;
            memcpy(bytes.data()+3,mapNotification.data(),mapNotification.size());
            uint16_t check=checksum(bytes.data()+3,mapNotification.size());
            count=ssize_t(mapNotification.size()+5);
            bytes[count-2]=uint8_t(check);bytes[count-1]=uint8_t(check>>8);
            sender=wire;
        } else {
            // Same read as recvfrom, with the kernel's arrival time of the datagram.
            iovec span{bytes.data(),bytes.size()};char control[64];msghdr header{};
            header.msg_name=&sender;header.msg_namelen=sizeof(sender);header.msg_iov=&span;header.msg_iovlen=1;
            header.msg_control=control;header.msg_controllen=sizeof control;
            count=recvmsg(channel.load(),&header,0);
            arrival=wallUs();
            if(count>0)for(cmsghdr *c=CMSG_FIRSTHDR(&header);c;c=CMSG_NXTHDR(&header,c))
                if(c->cmsg_level==SOL_SOCKET && c->cmsg_type==SCM_TIMESTAMP) {
                    timeval tv;memcpy(&tv,CMSG_DATA(c),sizeof tv);arrival=int64_t(tv.tv_sec)*1000000+tv.tv_usec;
                }
        }
        if(count<=0)break;
        if(sender.sin_family!=AF_INET || sender.sin_addr.s_addr!=wire.sin_addr.s_addr || sender.sin_port!=wire.sin_port) {
            if(!synthetic && sender.sin_family==AF_INET && watch.phase()==bo2unc::RelayPhase::Watching) {
                if(sender.sin_addr.s_addr==wire.sin_addr.s_addr){
                    if(!trialOtherPort++)trialPortDelta=int(ntohs(sender.sin_port))-int(ntohs(wire.sin_port));
                } else ++trialOtherAddress;
            }
            continue;
        }
        // Anything from the peer proves that route (while the direct one is watched, it ends the watch for good).
        if(!synthetic){
            const bool wasWatching=watch.phase()==bo2unc::RelayPhase::Watching;
            noteRelayEvent(watch.datagram(nowMs()));lastHostMs=nowMs();
            if(wasWatching)fprintf(stderr,"[unc-game] direct route answered by the host (%u probes sent)\n",watch.sends());
        }
        if(count==12 && !memcmp(bytes.data(),"T6PUNCH\2",8)) {
            memcpy(bytes.data(),"T6PACK!\2",8);
            sendto(channel.load(),bytes.data(),12,0,(sockaddr*)&wire,sizeof(wire));continue;
        }
        if(count==12 && !memcmp(bytes.data(),"T6PACK!\2",8)) {
            uint32_t nonce;memcpy(&nonce,bytes.data()+8,4);ping.probeReply(nonce,arrival);continue;
        }
        const bool inLobby=lobby.joining();
        const unsigned netIds=inLobby?5u:4u;
        if(count<6 || bytes[0]!=0x57 || bytes[1]!=4 || unsigned(bytes[2]&15)>netIds || unsigned(bytes[2]>>4)>netIds)continue;
        size_t payload=size_t(count)-5;
        uint16_t check=checksum(bytes.data()+3,payload);
        if(bytes[count-2]!=uint8_t(check) || bytes[count-1]!=uint8_t(check>>8))continue;
        uint32_t from=win32_arg(*s,0),message=win32_arg(*s,1),dest=win32_mem_read32(message+8);
        if(payload>win32_mem_read32(message+16) || uint64_t(dest)+payload>UINT32_MAX){result(*s,0);return mem;}
        for(size_t i=0;i<payload;++i)win32_mem_write8(dest+i,bytes[i+3]);
        if(inLobby) {
            // The prober's host slot and the party's host address both hold the retail form (the route's ip, port
            // 0x1370), whatever form the last send used: stamp that, so the host compares equal on every reply.
            uint8_t host[bo2unc::kNetadrSize],raw[4];
            memcpy(raw,&endpoint.sin_addr.s_addr,4);bo2unc::buildNetadr(host,raw,bo2unc::kPartyDirectPort);
            for(size_t i=0;i<sizeof host;++i)win32_mem_write8(from+i,host[i]);
        } else for(size_t i=0;i<guestPeer.size();++i)win32_mem_write8(from+i,guestPeer[i]);
        win32_mem_write32(from+12,bytes[2]&15);
        win32_mem_write8(from+16,0x57);win32_mem_write8(from+17,4);
        win32_mem_write32(message+20,uint32_t(payload));win32_mem_write32(message+28,0);win32_mem_write32(message+44,bytes[2]>>4);
        if(synthetic){pendingMap=false;mapNotification.clear();}
        else if(!mapNotification.empty() && payload>=16 &&
           !memcmp(bytes.data()+3,"\xff\xff\xff\xff" "statresponse",16) &&
           (payload==16 || bytes[19]<=32)) {pendingMap=true;mapRoute=bytes[2];}
        if(!synthetic && measuring)ping.received(arrival,wallUs());
        logPacket("receive",bytes.data()+3,payload);
        // The host is talking: accepts, refusals and silence decide how the lobby join ends.
        if(inLobby && lobby.hostMessage(bo2unc::classifyHostMessage(bytes.data()+3,payload),nowMs()))lobbyEndedLocked("the host refused the join");
        result(*s,1);return mem;
    }
    guard.unlock();return pluto_original_receive(s,pc,mem);
}
