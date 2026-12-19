#include <string_view>
// Private T6 r5369 LAN transport for the translated Multiplayer and Zombies clients.
#include "win32_shim.h"
#include "../common/UNCJoin.h"
#include "UNCLobby.h"
#include "../common/UNCHostLAN.h"
#include "UNCAddress.h"
#include <netinet/tcp.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <sys/socket.h>
#include <unistd.h>
#include <array>
#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <cstdio>
#include <cstring>
#include <strings.h>
#include <cstdlib>
#include <mutex>
#include <string>
#include <vector>

extern "C" bool bo2_unc_active();
extern "C" bool bo2_unc_is_peer_text(const char*);
extern "C" bool bo2_unc_is_peer_address(uint32_t,uint16_t);
extern "C" void *bo2_unc_send(State*,uint32_t,void*);
extern "C" void *bo2_unc_receive(State*,uint32_t,void*);
// A UNC lobby join (see UNCTransport.cpp): the route is the host's endpoint, the guest runs the party prober.
extern "C" bool bo2_unc_lobby_active();
extern "C" bool bo2_unc_lobby_start_pending();
extern "C" bool bo2_unc_lobby_start_begin();
extern "C" void bo2_unc_lobby_start_done();
extern "C" bool bo2_unc_peer(uint32_t*,uint16_t*);

extern "C" void *pluto_original_incoming_address(State*, uint32_t, void*);
extern "C" void *pluto_original_session_online(State*, uint32_t, void*);
extern "C" void *pluto_original_read_usercmd_byte(State*, uint32_t, void*);
extern "C" bool bo2_perf_menu_lookup(State*);
extern "C" bool bo2_perf_menu_read(State*, uint32_t, void*, void**);
extern "C" void *pluto_original_send(State*, uint32_t, void*);
extern "C" void *pluto_original_receive(State*, uint32_t, void*);
#if !BO2_PLUTONIUM_ZOMBIES
namespace { void lobbyFrame(State*,void*); }   // the per-frame UNC lobby start trigger (defined with the lobby code)
namespace { bool lobbyStart(State*,void*,const char*); bool lobbyRestore(State*,void*); void setUNCMatchMode(State*,void*); }
#endif
extern "C" void *pluto_original_ui_dispatch(State*, uint32_t, void*);
extern "C" void *pluto_original_allocate(State*, uint32_t, void*);
extern "C" void *pluto_original_audio_fill(State*, uint32_t, void*);
extern "C" void *pluto_original_gamestate_long(State*, uint32_t, void*);
extern "C" void *pluto_original_client_memory(State*, uint32_t, void*);
extern "C" void *pluto_original_server_id(State*, uint32_t, void*);
extern "C" void *pluto_original_packet_event(State*, uint32_t, void*);
extern "C" void *pluto_original_lua_init(State*, uint32_t, void*);
#if BO2_PLUTONIUM_ZOMBIES
extern "C" void *sub_9664a0(State*, uint32_t, void*);
// Crossplay hosting (ZM-HOST-098): the Multiplayer hooks at the Zombies addresses (097 address table).
extern "C" void *pluto_original_convert(State*, uint32_t, void*);            // 0x780ac0
extern "C" void *pluto_original_conn_status(State*, uint32_t, void*);        // 0x5a1550
extern "C" void *pluto_original_lua_read(State*, uint32_t, void*);
extern "C" void *pluto_original_lua_lookup(State*, uint32_t, void*);
extern "C" uint32_t win32_shim_alloc(uint32_t,uint32_t);
#else
extern "C" void *pluto_original_lua_read(State*, uint32_t, void*);
extern "C" void *pluto_original_cbuf(State*, uint32_t, void*);
extern "C" void *pluto_original_lua_lookup(State*, uint32_t, void*);
extern "C" void *pluto_original_disconnect(State*, uint32_t, void*);
extern "C" void *pluto_original_usercmd_byte(State*, uint32_t, void*);
extern "C" void *sub_6cf850(State*, uint32_t, void*);
extern "C" void bo2_unc_disconnected(uint32_t,bool,uint32_t);
extern "C" void *sub_969120(State*, uint32_t, void*);
// Party join hooks (retail t6mp addresses in the comments at each hook) and the retail functions the join start calls.
extern "C" void *pluto_original_convert(State*, uint32_t, void*);
extern "C" void *pluto_original_conn_status(State*, uint32_t, void*);
extern "C" void *pluto_original_dw_register(State*, uint32_t, void*);
extern "C" void *pluto_original_session_mode(State*, uint32_t, void*);
extern "C" void *pluto_original_session_bit2(State*, uint32_t, void*);
extern "C" void *sub_6bf6b0(State*, uint32_t, void*);
extern "C" void *sub_6bddf0(State*, uint32_t, void*);
extern "C" void *sub_578e60(State*, uint32_t, void*);
extern "C" uint32_t win32_shim_alloc(uint32_t, uint32_t);
extern "C" const uint8_t bo2_mp_lua_bytes[];
#endif

namespace {
using Packet = std::vector<uint8_t>;
enum class Phase { Idle, Settings, Rules, Mods, Challenge, Playing };
std::mutex lock;
std::atomic<Phase> phase{Phase::Idle};
int channel=-1, listener=-1;
bool usb=false, configured=false;
in_addr peerIP{};
uint16_t peerPort=0;
std::array<uint8_t,20> gamePeer{};
Packet incoming, outgoing;
Packet serverMap, nextPacket;
size_t written=0;

// Drop only the byte stream. The handshake phase and any pending map packet
// belong to the game connection, which survives a USB reconnect.
void closeChannel() {
    if(channel>=0) close(channel);
    channel=-1;
    incoming.clear();outgoing.clear();written=0;
}
bool nonblocking(int fd) {
    return fd>=0 && fcntl(fd,F_SETFL,fcntl(fd,F_GETFL,0)|O_NONBLOCK)==0;
}
bool ready() {
    if(channel>=0) return true;
    if(listener<0) return false;
    int fd=accept(listener,nullptr,nullptr);
    if(fd<0) return false;
    if(!nonblocking(fd)){close(fd);return false;}
    int yes=1;
    setsockopt(fd,SOL_SOCKET,SO_NOSIGPIPE,&yes,sizeof yes);
    // Game packets are small and frequent. Send each at once.
    setsockopt(fd,IPPROTO_TCP,TCP_NODELAY,&yes,sizeof yes);
    channel=fd;
    return true;
}
bool flush() {
    while(written<outgoing.size()){
        ssize_t n=send(channel,outgoing.data()+written,outgoing.size()-written,0);
        if(n<0 && errno==EINTR) continue;
        if(n<0 && (errno==EAGAIN || errno==EWOULDBLOCK)) return true;
        if(n<=0){closeChannel();return false;}
        written+=static_cast<size_t>(n);
    }
    outgoing.clear();written=0;return true;
}
bool transmit(const Packet& p) {
    if(!ready() || p.empty() || p.size()>65507) return false;
    if(!usb) return send(channel,p.data(),p.size(),0)==static_cast<ssize_t>(p.size());
    if(outgoing.size()-written+p.size()+2>1024*1024) return false;
    if(written){outgoing.erase(outgoing.begin(),outgoing.begin()+written);written=0;}
    outgoing.push_back(p.size()>>8);outgoing.push_back(static_cast<uint8_t>(p.size()));
    outgoing.insert(outgoing.end(),p.begin(),p.end());
    return flush();
}
Packet take() {
    if(!ready()) return {};
    std::array<uint8_t,65536> buffer;
    if(!usb){
        ssize_t n=recv(channel,buffer.data(),buffer.size(),0);
        return n>0?Packet(buffer.begin(),buffer.begin()+n):Packet{};
    }
    if(!flush()) return {};
    while(incoming.size()<2 || incoming.size()<2u+((incoming[0]<<8)|incoming[1])){
        ssize_t n=recv(channel,buffer.data(),buffer.size(),0);
        if(n<0 && errno==EINTR) continue;
        if(n<0 && (errno==EAGAIN || errno==EWOULDBLOCK)) return {};
        if(n<=0){closeChannel();return {};}
        incoming.insert(incoming.end(),buffer.begin(),buffer.begin()+n);
    }
    size_t len=(incoming[0]<<8)|incoming[1];
    if(!len || len>65507){closeChannel();return {};}
    Packet p(incoming.begin()+2,incoming.begin()+2+len);
    incoming.erase(incoming.begin(),incoming.begin()+2+len);
    return p;
}
std::string command(const Packet& p) {
    if(p.size()<5 || std::memcmp(p.data(),"\xff\xff\xff\xff",4)) return {};
    size_t end=4;
    while(end<p.size() && end<36 && p[end]>32 && p[end]<127) ++end;
    return std::string(p.begin()+4,p.begin()+end);
}
bool request(const std::string& cmd) {
    Packet p(4,255);p.insert(p.end(),cmd.begin(),cmd.end());return transmit(p);
}
bool readServerMap(const Packet& packet) {
    std::string text(packet.begin()+4,packet.end());
    char map[64]={},type[64]={};
    if(sscanf(text.c_str(),"connectRes \"%63[a-zA-Z0-9_]\" \"%63[a-zA-Z0-9_]\"",map,type)!=2)
        return false;
    // The retail client loads remote maps through its loadingnewmap handler.
    // Plutonium supplies these two arguments earlier, in the connectRes reply.
    std::string change=std::string("loadingnewmap\n")+map+"\n"+type;
    serverMap.assign(4,255);serverMap.insert(serverMap.end(),change.begin(),change.end());
    return true;
}
bool retry() {
    switch(phase.load()){
    case Phase::Settings:return request("connectReq");
    case Phase::Rules:return request("connectGTSReq");
    case Phase::Mods:return request("moddl_list");
    case Phase::Challenge:{
        char text[72];
        snprintf(text,sizeof text,"getchallenge %04x \"offline\" 5369",arc4random_uniform(65536));
        return request(text);
    }
    default:return false;
    }
}
void returns(State& s,uint32_t result) {s.gpr.rax.dword=result;win32_cdecl_ret(s);}

constexpr uint32_t configOffsets=BO2_PLUTONIUM_ZOMBIES?0x1131b0c:0x1133a7c;
constexpr uint32_t slotFlags=BO2_PLUTONIUM_ZOMBIES?0x10e7e10:0x10e9d80;
// A direct console join skips the lobby that marks local player slot zero
// active. Call the retail slot setter on a scratch frame below the stack.
bool activateLocalSlot(State *s,void *mem) {
    if(win32_mem_read8(slotFlags)&1) return false;
    State saved=*s;
    uint32_t sp=(s->gpr.rsp.dword&~15u)-12;
    win32_mem_write32(sp,0xdead0003);
    win32_mem_write32(sp+4,0);
    win32_mem_write32(sp+8,1);
    s->gpr.rsp.dword=sp;
#if BO2_PLUTONIUM_ZOMBIES
    sub_9664a0(s,0x9664a0,mem);
#else
    sub_969120(s,0x969120,mem);
#endif
    *s=saved;
    return win32_mem_read8(slotFlags)&1;
}
// Read argv[1] from the console connect handler's current command frame.
bool privateConnectCommand(const State& s) {
    uint32_t tls=win32_mem_read32(s.addr.fs_base.dword+0x2c);
    uint32_t index=win32_mem_read32(BO2_PLUTONIUM_ZOMBIES?0x3337df4:0x3339d74);
    if(!tls || uint64_t(tls)+uint64_t(index)*4+4>(uint64_t{1}<<32)) return false;
    uint32_t thread=win32_mem_read32(tls+index*4);
    uint32_t slots=thread?win32_mem_read32(thread+0x58):0;
    uint32_t cmd=slots?win32_mem_read32(slots+16):0;
    if(!cmd) return false;
    uint32_t level=win32_mem_read32(cmd);
    if(level>=8 || win32_mem_read32(cmd+0x84+4*level)!=2) return false;
    uint32_t argv=win32_mem_read32(cmd+0xa4+4*level);
    uint32_t arg=argv?win32_mem_read32(argv+4):0;
    if(bo2_unc_active()) {
        char text[INET_ADDRSTRLEN+6]={};
        if(!arg || uint64_t(arg)+sizeof(text)>UINT32_MAX)return false;
        for(size_t i=0;i<sizeof(text);++i) {
            text[i]=char(win32_mem_read8(arg+i));
            if(!text[i])return bo2_unc_is_peer_text(text);
        }
        return false;
    }
    char ip[INET_ADDRSTRLEN],endpoint[INET_ADDRSTRLEN+6];
    if(!arg || !inet_ntop(AF_INET,&peerIP,ip,sizeof ip)) return false;
    int n=snprintf(endpoint,sizeof endpoint,"%s:%u",ip,unsigned(peerPort));
    if(n<0 || size_t(n)>=sizeof endpoint || uint64_t(arg)+unsigned(n)>UINT32_MAX) return false;
    for(int i=0;i<=n;++i)
        if(win32_mem_read8(arg+i)!=static_cast<uint8_t>(endpoint[i])) return false;
    return true;
}

// r5369 writes NUL-terminated strings, then an empty string, after the
// gamestate checksum. The retail reader expects section 6 immediately there.
bool findSection6(uint32_t msg,uint64_t pos,uint32_t& section) {
    const uint32_t data=win32_mem_read32(msg+8),split=win32_mem_read32(msg+12);
    const uint32_t size=win32_mem_read32(msg+20),splitSize=win32_mem_read32(msg+24);
    const uint64_t end=uint64_t(size)+splitSize;
    if(win32_mem_read32(msg) || end>INT32_MAX || (size && !data) ||
       (splitSize && !split) || uint64_t(data)+size>(uint64_t{1}<<32) ||
       uint64_t(split)+splitSize>(uint64_t{1}<<32)) return false;
    auto byteAt=[&](uint32_t i) {
        return win32_mem_read8(i<size?data+i:split+(i-size));
    };
    unsigned length=0;
    while(pos<end) {
        if(byteAt(static_cast<uint32_t>(pos++))) {
            if(++length>=1024) return false;
        } else if(length) {
            length=0;
        } else {
            section=static_cast<uint32_t>(pos);
            return pos<end && byteAt(section)==6;
        }
    }
    return false;
}

// T6 HavokScript stores a hash mask and 16-byte key/value nodes at +12/+16.
// Only the per-frame pump may be skipped while the requested root is absent.
// Other event types, including errors, follow the original engine path.
struct Member {
    bool inspected;
    uint32_t tag;
    uint32_t value;
};
Member tableValue(uint32_t table,const char *key) {
    uint32_t mask=win32_mem_read32(table+12),nodes=win32_mem_read32(table+16);
    if(!nodes || mask>=65536) return {false,0,0};
    size_t len=strlen(key);
    for(uint32_t j=0;j<=mask;j++){
        uint32_t entry=nodes+16*j;
        if((win32_mem_read32(entry)&15)!=4) continue;
        uint32_t str=win32_mem_read32(entry+4);
        if(!str || (win32_mem_read32(str+4)&0x3fffffff)!=len) continue;
        const auto *bytes=win32_guest_ptr(str+12);
        if(bytes && !memcmp(bytes,key,len))
            return {true,win32_mem_read32(entry+8)&15,win32_mem_read32(entry+12)};
    }
    return {true,0,0};
}
}

extern "C" bool bo2_pluto_active(){return configured;}
extern "C" bool bo2_pluto_start(const char *ip,uint16_t port,bool useUSB) {
    std::lock_guard<std::mutex> guard(lock);
    if(configured || bo2_unc_active() || bo2_unc_host_lan_active() || !ip || !port || inet_pton(AF_INET,ip,&peerIP)!=1) return false;
    peerPort=port;usb=useUSB;
    sockaddr_in addr{};addr.sin_family=AF_INET;addr.sin_len=sizeof(addr);
    int fd=socket(AF_INET,useUSB?SOCK_STREAM:SOCK_DGRAM,0);
    if(!nonblocking(fd)){if(fd>=0)close(fd);return false;}
    if(useUSB){
        addr.sin_addr.s_addr=htonl(INADDR_LOOPBACK);addr.sin_port=htons(19470);
        int yes=1;
        setsockopt(fd,SOL_SOCKET,SO_REUSEADDR,&yes,sizeof yes);
        if(bind(fd,(sockaddr*)&addr,sizeof(addr)) || listen(fd,1)){close(fd);return false;}
        listener=fd;
    }else{
        addr.sin_addr=peerIP;addr.sin_port=htons(port);
        if(connect(fd,(sockaddr*)&addr,sizeof(addr))){close(fd);return false;}
        channel=fd;
    }
    configured=true;return true;
}

extern "C" void *bo2_pluto_send(State *s,uint32_t pc,void *mem){
    if(bo2_unc_active() || bo2_unc_host_lan_active())return bo2_unc_send(s,pc,mem);
    uint32_t addr=s->gpr.rsp.dword+16;
    if(!configured || win32_mem_read32(addr)!=peerIP.s_addr ||
       (win32_mem_read32(addr+4)&65535)!=peerPort || win32_mem_read32(addr+8)!=4)
        return pluto_original_send(s,pc,mem);
    std::lock_guard<std::mutex> guard(lock);
    uint32_t n=win32_arg(*s,1),ptr=win32_arg(*s,2);
    if(!n || n>65507 || uint64_t(ptr)+n>UINT32_MAX){returns(*s,0);return mem;}
    Packet p(n);
    for(uint32_t j=0;j<n;j++) p[j]=win32_mem_read8(ptr+j);
    std::string tag=command(p);
    bool ok;
    if(tag=="getchallenge"){
        for(size_t j=0;j<gamePeer.size();j++)gamePeer[j]=win32_mem_read8(addr+j);
        if(phase==Phase::Idle || phase==Phase::Playing){
            // A new connection attempt must not inherit the last one's map packet.
            serverMap.clear();nextPacket.clear();
            phase=Phase::Settings;
        }
        ok=retry();
    }else {
#if BO2_PLUTONIUM_ZOMBIES
        // The r5369 TranZit LAN server uses 2089. Only translate the retail
        // protocol field inside the quoted connect userinfo, never binary data.
        if(tag=="connect"){
            const std::string retail="\\protocol\\2091";
            std::string text(p.begin()+4,p.end());
            auto begin=text.find('"');
            auto end=begin==text.npos?text.npos:text.find('"',begin+1);
            auto field=begin==text.npos?text.npos:text.find(retail,begin+1);
            if(end!=text.npos && field<end && field+retail.size()<=end &&
               (field+retail.size()==end || text[field+retail.size()]=='\\')){
                size_t offset=4+field+retail.size()-4;
                memcpy(p.data()+offset,"2089",4);
            }
        }
#endif
        ok=transmit(p);
    }
    if(!tag.empty())fprintf(stderr,"[Plutonium LAN] send %s %u bytes\n",tag.c_str(),n);
    returns(*s,ok);return mem;
}

static void steamSwitchFrame(State *s,void *mem);   // SteamSwitch.inc
extern "C" void *bo2_pluto_receive(State *s,uint32_t pc,void *mem){
    steamSwitchFrame(s,mem);
#if !BO2_PLUTONIUM_ZOMBIES
    lobbyFrame(s,mem);
#endif
    if(bo2_unc_active() || bo2_unc_host_lan_active())return bo2_unc_receive(s,pc,mem);
    if(!configured) return pluto_original_receive(s,pc,mem);
    Packet p;
    std::array<uint8_t,20> sender;
    {
        std::lock_guard<std::mutex> guard(lock);
        if(nextPacket.empty()) p=take(); else p.swap(nextPacket);
        sender=gamePeer;
        std::string tag=command(p);
        if(!tag.empty())fprintf(stderr,"[Plutonium LAN] receive %s %zu bytes\n",tag.c_str(),p.size());
        if((phase==Phase::Settings && tag=="connectRes" && readServerMap(p)) ||
           (phase==Phase::Rules && tag=="connectGTSRes") ||
           (phase==Phase::Mods && tag=="moddl_list_r")){
            phase=phase==Phase::Settings?Phase::Rules:phase==Phase::Rules?Phase::Mods:Phase::Challenge;
            retry();p.clear();
        }else if(phase==Phase::Challenge && tag=="challengeResponse") phase=Phase::Playing;
        // Loading the world blocks the retail client's stat upload. The server
        // sends statresponse once it has accepted the player's stats.
        else if(phase==Phase::Playing && tag=="statresponse" && !serverMap.empty())
            nextPacket.swap(serverMap);
    }
    if(p.empty()) return pluto_original_receive(s,pc,mem);
    uint32_t from=win32_arg(*s,0),msg=win32_arg(*s,1);
    uint32_t dest=win32_mem_read32(msg+8);
    if(p.size()>=win32_mem_read32(msg+16) || uint64_t(dest)+p.size()>UINT32_MAX){
        returns(*s,0);return mem;
    }
    for(size_t i=0;i<p.size();i++)win32_mem_write8(dest+i,p[i]);
    for(size_t i=0;i<sender.size();i++)win32_mem_write8(from+i,sender[i]);
    win32_mem_write32(msg+20,p.size());win32_mem_write32(msg+28,0);win32_mem_write32(msg+44,0);
    returns(*s,1);return mem;
}

extern "C" void *bo2_pluto_allocate(State *s,uint32_t pc,void *mem){
    // The first world allocation after a private join can run after ParseGamestate.
    // Flag 4 asks the original allocator to retain the populated configstrings.
    constexpr uint32_t caller=BO2_PLUTONIUM_ZOMBIES?0x556bbe:0x554bde;
    constexpr uint32_t strings=configOffsets+0x57b0;
    uint32_t sp=s->gpr.rsp.dword;
    if(configured && phase==Phase::Playing && win32_mem_read32(sp)==caller &&
       win32_mem_read32(sp+16)==2){
        uint32_t entry=win32_mem_read32(configOffsets+8);
        if(entry && entry<=0x10000-4 && win32_mem_read32(strings+entry)==0x00646f63)
            win32_mem_write32(sp+16,6);
    }
    return pluto_original_allocate(s,pc,mem);
}

// The client scrambles each usercmd with clc.checksumFeed (connection+0x130), the last server
// message sequence and the last acknowledged server command. A direct join loads the map after
// the gamestate was parsed; these record the feed the server sent so a later wipe is visible.
static uint32_t directFeed=0;
static bool directFeedKnown=false,directFeedRestored=false;
static uint32_t directKeyLogged=0,directKeyTime=0;

extern "C" void *bo2_pluto_server_id(State *s,uint32_t pc,void *mem){
    constexpr uint32_t mapInitCaller=BO2_PLUTONIUM_ZOMBIES?0x4d95df:0x4d7f2f;
    constexpr uint32_t state=BO2_PLUTONIUM_ZOMBIES?0x10e7e18:0x10e9d88;
    if(((configured && phase==Phase::Playing) || bo2_unc_active()) && win32_mem_read32(s->gpr.rsp.dword)==mapInitCaller &&
       win32_arg(*s,0)==0 && win32_mem_read32(state)==8){
        // CG_Init rereads configstring 3 after the map has cleared it. Keep
        // the ID that CL_ParseGamestate already parsed for this connection.
        uint32_t active=win32_mem_read32(BO2_PLUTONIUM_ZOMBIES?0x10e8344:0x10ea2b4);
        uint32_t id=win32_mem_read32(BO2_PLUTONIUM_ZOMBIES?0x10f109c:0x10f300c);
        uint32_t offset=win32_mem_read32(configOffsets+12);
        if(active && id && id<=UINT8_MAX && win32_mem_read32(active+0x2abc)==id &&
           offset<0x10000 && !win32_mem_read8(configOffsets+0x57b0+offset)){
            returns(*s,id);
            fprintf(stderr,"[direct join] retained gamestate server ID %u during CG_Init\n",id);
            return mem;
        }
    }
    return pluto_original_server_id(s,pc,mem);
}

extern "C" void *bo2_pluto_client_memory(State *s,uint32_t pc,void *mem){
    uint32_t sp=s->gpr.rsp.dword;
    constexpr uint32_t connectCaller=BO2_PLUTONIUM_ZOMBIES?0x556f3c:0x554ffc;
    if((configured || bo2_unc_active()) && win32_mem_read32(sp)==connectCaller && win32_arg(*s,1)==3 &&
       privateConnectCommand(*s)){
        // CL_InitCGame requests layout 2. Allocate it before connecting so
        // that its later call reuses the live netchan and snapshot buffers.
        win32_mem_write32(sp+8,2);
        // The Android direct-join path activates its local slots before asking
        // for map-layout client memory. Console connect omits the lobby step.
        if(bo2_unc_active())activateLocalSlot(s,mem);
        fprintf(stderr,"[Plutonium LAN] requested map client memory before connect\n");
    }
    return pluto_original_client_memory(s,pc,mem);
}

extern "C" void *bo2_pluto_packet_event(State *s,uint32_t pc,void *mem){
    uint32_t peer=s->gpr.rsp.dword+8;
    bool selectedPeer=bo2_unc_is_peer_address(win32_mem_read32(peer),uint16_t(win32_mem_read32(peer+4))) ||
        (configured && phase==Phase::Playing && win32_mem_read32(peer)==peerIP.s_addr &&
         (win32_mem_read32(peer+4)&65535)==peerPort);
    if(!selectedPeer || win32_arg(*s,0)!=0)
        return pluto_original_packet_event(s,pc,mem);
    constexpr uint32_t connection=BO2_PLUTONIUM_ZOMBIES?0x10e8348:0x10ea2b8;
    constexpr uint32_t realtime=BO2_PLUTONIUM_ZOMBIES?0x10e84b0:0x10ea420;
    uint32_t conn=win32_mem_read32(connection);
    uint32_t sequence=conn?win32_mem_read32(conn+0x4340):0;
    void *result=pluto_original_packet_event(s,pc,mem);
    if(!BO2_PLUTONIUM_ZOMBIES && conn){
        // Samples of what the client is about to send: the newest usercmd and the game-state word
        // whose bit 18 selects the usercmd wire layout in CL_WritePacket. Logged for every kind of
        // join so a private join can be compared with a UNC one.
        static uint32_t cmdLogged=0,cmdTime=0;
        uint32_t now=win32_mem_read32(realtime),client=win32_mem_read32(0x10ea2b4);
        if(client && cmdLogged<40 && (cmdLogged==0 || now-cmdTime>=1500)){
            uint32_t number=win32_mem_read32(client+0x44aa8);
            uint32_t cmd=client+0x42ca8+(number&0x7f)*60;
            uint32_t game=win32_mem_read32(0x10616cc);
            fprintf(stderr,"[usercmd] number %u words %08x %08x %08x %08x %08x %08x layout word %08x state %u unc %d\n",
                    number,win32_mem_read32(cmd),win32_mem_read32(cmd+4),win32_mem_read32(cmd+8),
                    win32_mem_read32(cmd+12),win32_mem_read32(cmd+16),win32_mem_read32(cmd+20),
                    game?win32_mem_read32(game+0x481a8):0xffffffff,win32_mem_read32(0x10e9d88),int(bo2_unc_active()));
            ++cmdLogged;cmdTime=now;
        }
    }
    if(bo2_unc_active() && directFeedKnown && conn && conn==win32_mem_read32(connection)){
        uint32_t feed=win32_mem_read32(conn+0x130);
        if(feed!=directFeed){
            // The host keeps the feed it sent. A different value here makes it decode
            // every usercmd as garbage, which shows as button presses nobody made.
            win32_mem_write32(conn+0x130,directFeed);
            if(!directFeedRestored)
                fprintf(stderr,"[direct join] restored the gamestate checksum feed (it had been %s)\n",feed?"changed":"cleared");
            directFeedRestored=true;
        }
        uint32_t now=win32_mem_read32(realtime);
        if(directKeyLogged<20 && (directKeyLogged==0 || now-directKeyTime>=3000)){
            // A few samples of the other two key inputs: the stored command must not be empty
            // once the server has sent one.
            uint32_t commandSequence=win32_mem_read32(conn+0x4344);
            uint32_t text=conn+0x434c+((commandSequence&0x7f)<<10),length=0;
            while(length<1024 && win32_mem_read8(text+length))++length;
            fprintf(stderr,"[direct join] usercmd key inputs: message %u command %u stored command length %u state %u\n",
                    win32_mem_read32(conn+0x4340),commandSequence,length,
                    win32_mem_read32(BO2_PLUTONIUM_ZOMBIES?0x10e7e18:0x10e9d88));
            ++directKeyLogged;directKeyTime=now;
        }
    }
    // In the map-init checksum fallback the retail dispatcher stops updating
    // lastPacketTime. Refresh it only when the original netchan accepts and
    // parses a new server message. Lost or rejected packets still time out.
    if((s->gpr.rax.dword & 255) && conn && conn==win32_mem_read32(connection) &&
       win32_mem_read32(conn+0x4340)!=sequence){
        if(win32_mem_read8(conn+0x2434f))
            win32_mem_write32(conn+0xc,win32_mem_read32(realtime));
#if !BO2_PLUTONIUM_ZOMBIES
        // A direct console join can enter CA_ACTIVE without the lobby having
        // activated slot zero. GetLocalPlayers then omits its valid entity.
        // Normally done before the in-game UI starts; this is the late fallback.
        if(win32_mem_read32(0x10e9d88)==10 && activateLocalSlot(s,mem))
            fprintf(stderr,"[Plutonium LAN] activated MP local player slot late\n");
#endif
    }
    return result;
}

extern "C" void *bo2_pluto_gamestate_long(State *s,uint32_t pc,void *mem){
    uint32_t caller=win32_mem_read32(s->gpr.rsp.dword);
    constexpr uint32_t clientNumber=BO2_PLUTONIUM_ZOMBIES?0x559a24:0x558a54;
    constexpr uint32_t checksum=BO2_PLUTONIUM_ZOMBIES?0x559a41:0x558a71;
    if(bo2_unc_active() && caller==checksum){
        void *read=pluto_original_gamestate_long(s,pc,mem);
        directFeed=s->gpr.rax.dword;directFeedKnown=true;directFeedRestored=false;directKeyLogged=0;
        fprintf(stderr,"[direct join] gamestate checksum feed recorded\n");
        return read;
    }
    if(!configured || phase!=Phase::Playing || (caller!=clientNumber && caller!=checksum))
        return pluto_original_gamestate_long(s,pc,mem);
    uint32_t msg=win32_arg(*s,0);
    void *result=pluto_original_gamestate_long(s,pc,mem);
    uint32_t section=0;
    uint64_t pos=win32_mem_read32(msg+28);
    // Validate while the caller can still reject the entire gamestate using
    // its invalid-client-number path, before entering either section reader.
    if(!findSection6(msg,pos+(caller==clientNumber?4:0),section)) {
        win32_mem_write32(msg,1);
        s->gpr.rax.dword=UINT32_MAX;
    } else if(caller==checksum) {
        win32_mem_write32(msg+28,section);
        fprintf(stderr,"[Plutonium LAN] gamestate string list %u bytes, section 6 at %u\n",
                section-static_cast<uint32_t>(pos),section);
    }
    return result;
}

extern "C" void *bo2_pluto_audio_fill(State *s,uint32_t pc,void *mem){
    if(configured && phase==Phase::Playing && win32_arg(*s,0)){
        // The codec divides the sample buffer size by the source channel count.
        // A source with no channels cannot fill the buffer this iteration.
        uint32_t source=win32_arg(*s,1);
        uint32_t bank=source?win32_mem_read32(source+0x18):0;
        uint32_t format=bank?win32_mem_read32(bank+0x64):0;
        uint32_t channels=bank?(format?win32_mem_read8(format+0x11):0):
                               (source?win32_mem_read32(source+4):0);
        if(!channels){returns(*s,0);return mem;}
    }
    return pluto_original_audio_fill(s,pc,mem);
}

extern "C" void *bo2_pluto_lua_init(State *s,uint32_t pc,void *mem){
    uint32_t clientState=win32_mem_read32(BO2_PLUTONIUM_ZOMBIES?0x10e7e18:0x10e9d88);
    bool uncLoading=bo2_unc_active() && clientState>=6 && clientState<=9;
    if((configured && phase==Phase::Playing) || uncLoading){
        // A private join reaches this call asking for the frontend UI. Select
        // the in-game initializer while the client is connecting or loading.
        uint32_t sp=s->gpr.rsp.dword;
        if(win32_mem_read32(sp)==(BO2_PLUTONIUM_ZOMBIES?0x55d38f:0x55c04f) && win32_arg(*s,0)==1){
            uint32_t state=win32_mem_read32(BO2_PLUTONIUM_ZOMBIES?0x10e7e18:0x10e9d88);
            if(state>=6 && state<=9) win32_mem_write32(sp+4,0);
        }
        // The in-game initializer creates the player's UI root and adds the
        // HUD menu only while local player slot zero is active.
        if(!(win32_arg(*s,0)&255) && activateLocalSlot(s,mem))
            fprintf(stderr,"[direct join] activated local player slot before in-game UI init\n");
    }
    return pluto_original_lua_init(s,pc,mem);
}

// ---- The UNC main menu (Multiplayer and Zombies) ----------------------------------------------------------------
// The launcher installs this immutable chunk before starting the guest thread.
static std::vector<uint8_t> uncMainMenu,uncDirectory;
static constexpr size_t directorySpace=65536;
static size_t directoryOffset;
static std::mutex menuLock;
static std::string menuData="I\tstatus\tREFRESH\n",menuAction;
extern "C" bool bo2_unc_frontend_prepare(const uint8_t *main,size_t mainSize,const uint8_t *directory,size_t size){
    if(!main || !directory || mainSize<11 || size<directorySpace || mainSize>1024*1024 || size>1024*1024)return false;
    const std::string_view image(reinterpret_cast<const char*>(directory),size);
    const size_t at=image.find(std::string(directorySpace,'Q'));
    if(at==image.npos || memcmp(main,"\x1bLua",4) || memcmp(directory,"\x1bLua",4))return false;
    directoryOffset=at;
    uncDirectory.assign(directory,directory+size);
    uncMainMenu.assign(main,main+mainSize);
    return true;
}
extern "C" void bo2_unc_menu_data(const char *s){
    if(!s)return;
    std::lock_guard<std::mutex> guard(menuLock);
    menuData.assign(s,strnlen(s,directorySpace));
}
extern "C" bool bo2_unc_menu_action(char *out,size_t capacity){
    std::lock_guard<std::mutex> guard(menuLock);
    if(menuAction.empty() || menuAction.size()>=capacity)return false;
    memcpy(out,menuAction.c_str(),menuAction.size()+1);menuAction.clear();return true;
}

// The two private require() names of the UNC main menu: bo2uncaction_<hex of a command> (queues the command for the launcher,
// answers with the directory chunk) and bo2unclist_<n> (answers with the directory chunk, a fresh snapshot each time).
// Both Multiplayer and Zombies use it. Returns true when it answered the lookup.
static bool uncModuleLookup(State *s,const char *name){
    if(uncMainMenu.empty())return false;
    const char *leaf=name?strrchr(name,'/'):nullptr;
    bool actionModule=leaf && !strncasecmp(leaf+1,"bo2uncaction_",13);
    if(actionModule){
        const char *hex=leaf+14;
        std::string cmd;
        auto digit=[](char c)->int{
            if(c>='0' && c<='9')return c-'0';
            if(c>='a' && c<='f')return c-'a'+10;
            if(c>='A' && c<='F')return c-'A'+10;
            return -1;
        };
        while(cmd.size()<120 && digit(hex[0])>=0 && digit(hex[1])>=0){
            cmd.push_back(char(digit(hex[0])*16+digit(hex[1])));
            hex+=2;
        }
        if(!strcasecmp(hex,".lua") && (cmd=="bo2_unc_refresh" || cmd=="bo2_unc_steam" || cmd.rfind("bo2_unc_join ",0)==0 || cmd.rfind("bo2_unc_find ",0)==0)){
            std::lock_guard<std::mutex> guard(menuLock);
            if(menuAction.empty() || menuAction=="bo2_unc_refresh")menuAction=cmd;
        }
    }
    if(actionModule || (leaf && !strncasecmp(leaf+1,"bo2unclist_",11))){
        static uint32_t record=0;
        if(!record){
            record=win32_shim_alloc(uint32_t(12+uncDirectory.size()+32),4);
            if(record){
                uint32_t label=record+12+uint32_t(uncDirectory.size());
                strcpy((char*)win32_guest_ptr(label),"ui/t6/bo2unclist.lua");
                win32_mem_write32(record,label);
                win32_mem_write32(record+4,uint32_t(uncDirectory.size()));
                win32_mem_write32(record+8,record+12);
                memcpy(win32_guest_ptr(record+12),uncDirectory.data(),uncDirectory.size());
            }
        }
        if(record){
            std::lock_guard<std::mutex> guard(menuLock);
            char *dest=(char*)win32_guest_ptr(record+12+uint32_t(directoryOffset));
            memset(dest,' ',directorySpace);
            memcpy(dest,menuData.data(),menuData.size());
            returns(*s,record);return true;
        }
    }
    return false;
}

#if BO2_PLUTONIUM_ZOMBIES
namespace {
std::vector<uint8_t> zombieReadyMenu;
uint32_t zombieMenuAlias=0,zombieMenuChunk=0;
}
// The same difference as in Multiplayer (bo2_pluto_usercmd_byte there): the Android Zombies host reads one more one-byte
// field in each usercmd, at +0x26, than the PC client writes. Add the "unchanged" bit it expects after +0x25.
extern "C" void *pluto_original_usercmd_byte(State*, uint32_t, void*);
extern "C" void *sub_6d0820(State*, uint32_t, void*);
extern "C" void *bo2_pluto_usercmd_byte(State *s,uint32_t pc,void *mem){
    const uint32_t caller=win32_mem_read32(s->gpr.rsp.dword),msg=win32_arg(*s,0);
    void *result=pluto_original_usercmd_byte(s,pc,mem);
    // The two calls in MSG_WriteDeltaUsercmdKey that write usercmd+0x25.
    if((caller==0x6d2845 || caller==0x6d2931) && (bo2_unc_host_crossplay_active() || bo2_unc_active())){
        State saved=*s;
        const uint32_t sp=(s->gpr.rsp.dword&~15u)-64;
        win32_mem_write32(sp,0xdead0004);
        win32_mem_write32(sp+4,msg);
        s->gpr.rsp.dword=sp;
        sub_6d0820(s,0x6d0820,mem);  // MSG_WriteBit0
        *s=saved;
    }
    return result;
}
// Both branches of MSG_ReadDeltaUsercmdKey (0x6d22f0) skip offset 0x26 in retail. A crossplay host reads the extra
// presence bit and optional byte the Android guests send before it reads 0x27 (0x6cee20 is the one-byte reader).
extern "C" void *bo2_pluto_read_usercmd_byte(State *s,uint32_t pc,void *mem){
    const uint32_t caller=win32_mem_read32(s->gpr.rsp.dword);
    if((caller==0x6d23cb || caller==0x6d2472) && bo2_unc_host_crossplay_active()){
        const uint32_t args[3]={win32_arg(*s,0),win32_arg(*s,1),0u};
        State saved=*s;
        uint32_t sp=((s->gpr.rsp.dword-64-4*4)&~15u)-4;   // sp+4 is 16-byte aligned, as at a call
        win32_mem_write32(sp,0xdead0005);
        for(size_t i=0;i<3;++i)win32_mem_write32(sp+4+4*i,args[i]);
        s->gpr.rsp.dword=sp;
        pluto_original_read_usercmd_byte(s,0x6cee20,mem);
        *s=saved;
    }
    return pluto_original_read_usercmd_byte(s,pc,mem);
}
extern "C" void *bo2_pluto_incoming_address(State *s,uint32_t pc,void *mem){
    if(!uncIncomingAddress(s))return pluto_original_incoming_address(s,pc,mem);
    returns(*s,1);return mem;
}
// SVC_Info (0x6e0040) answers "getinfo" in an online session only. UNC hosts run a System Link session, so a guest joining a
// running match gets no answer and never goes on to connect. Answer for a crossplay host (call site 0x6e0049).
extern "C" void *bo2_pluto_session_online(State *s,uint32_t pc,void *mem){
    if(win32_mem_read32(s->gpr.rsp.dword)==0x6e0049 && bo2_unc_host_crossplay_active()){returns(*s,1);return mem;}
    return pluto_original_session_online(s,pc,mem);
}
// Retail 0x780ac0 (XSESSION_INFO*, netadr* out; al = success): the guest's NDIR record carries the endpoint. Hosting only.
extern "C" void *bo2_pluto_convert(State *s,uint32_t pc,void *mem){
    if(!bo2_unc_host_lan_active())return pluto_original_convert(s,pc,mem);
    const uint32_t info=win32_arg(*s,0),out=win32_arg(*s,1);
    if(!info || !out){returns(*s,0);return mem;}
    uint8_t record[bo2unc::kNdirSize],address[4];
    for(size_t i=0;i<sizeof record;++i)record[i]=win32_mem_read8(info+8+i);
    uint16_t memberPort=0;
    if(!bo2unc::parseNdir(record,address,memberPort))return pluto_original_convert(s,pc,mem);
    uint32_t memberIp=0;memcpy(&memberIp,address,4);
    if(!bo2_unc_host_lan_peer(memberIp,memberPort)){returns(*s,0);return mem;}
    uint8_t raw[4],adr[bo2unc::kNetadrSize];
    memcpy(raw,&memberIp,4);bo2unc::buildNetadr(adr,raw,memberPort);
    for(size_t i=0;i<sizeof adr;++i)win32_mem_write8(out+i,adr[i]);
    returns(*s,1);return mem;
}
// Retail 0x5a1550 (netadr*; returns the Demonware connection state, 2 = connected). A UNC host has no Demonware connection.
extern "C" void *bo2_pluto_conn_status(State *s,uint32_t pc,void *mem){
    const uint32_t address=win32_arg(*s,0);
    if(bo2_unc_host_lan_active() && address && win32_mem_read32(address+8)==4 &&
       bo2_unc_host_lan_peer(win32_mem_read32(address),uint16_t(win32_mem_read32(address+4)))){
        returns(*s,2);return mem;
    }
    return pluto_original_conn_status(s,pc,mem);
}
// Called before starting the Zombies guest. A missing optional resource leaves
// the stock private lobby intact.
extern "C" bool bo2_zm_ready_prepare(const uint8_t *bytes,size_t size){
    const uint8_t header[]={0x1b,'L','u','a',0x51,0x0d,1,4,4,4,4};
    if(!bytes || size<sizeof(header) || size>1024*1024 || memcmp(bytes,header,sizeof(header)))return false;
    zombieReadyMenu.assign(bytes,bytes+size);return true;
}
extern "C" void *bo2_pluto_lua_lookup(State *s,uint32_t pc,void *mem){
    if (bo2_perf_menu_lookup(s)) return mem;
    const char *name=(const char*)win32_guest_ptr(win32_arg(*s,0));
    if(zombieMenuAlias && name && (!strcasecmp(name,"ui/t6/bo2stockzombiemainmenu.lua") ||
       !strcasecmp(name,"ui_zm/t6/bo2stockzombiemainmenu.lua") || !strcasecmp(name,"ui_mp/t6/bo2stockzombiemainmenu.lua"))){
        returns(*s,zombieMenuAlias);return mem;
    }
    if(uncModuleLookup(s,name))return mem;   // the UNC main menu's command and directory modules (only with that menu installed)
    return pluto_original_lua_lookup(s,pc,mem);
}
extern "C" void *bo2_pluto_lua_read(State *s,uint32_t pc,void *mem){
    void *performanceMenu;
    if (bo2_perf_menu_read(s,pc,mem,&performanceMenu)) return performanceMenu;
    const uint32_t raw=win32_arg(*s,1),sizeOut=win32_arg(*s,2);
    // With the UNC main menu installed it replaces the Zombies menu (it carries the ready-up row too); otherwise the ready-up menu.
    const std::vector<uint8_t> &menu=uncMainMenu.empty()?zombieReadyMenu:uncMainMenu;
    if(!uncMainMenu.empty() && raw && sizeOut){
        const char *listName=(const char*)win32_guest_ptr(win32_mem_read32(raw));
        if(listName && !strcmp(listName,"ui/t6/bo2unclist.lua")){   // the directory chunk (see uncModuleLookup)
            win32_mem_write32(sizeOut,win32_mem_read32(raw+4));
            returns(*s,win32_mem_read32(raw+8));return mem;
        }
    }
    const char *name=raw && raw!=zombieMenuAlias && !menu.empty() ?
        (const char*)win32_guest_ptr(win32_mem_read32(raw)):nullptr;
    if(name && sizeOut && (!strcasecmp(name,"ui/t6/mainmenu.lua") || !strcasecmp(name,"ui_zm/t6/mainmenu.lua") ||
       !strcasecmp(name,"ui_mp/t6/mainmenu.lua"))){
        static bool logged=false;
        if(!logged){logged=true;fprintf(stderr,"[unc-menu] Zombies main menu read as %s, replaced by the %s menu\n",name,uncMainMenu.empty()?"ready-up":"UNC");}
        if(!zombieMenuAlias){
            zombieMenuAlias=win32_shim_alloc(uint32_t(12+menu.size()),4);
            if(zombieMenuAlias){
                zombieMenuChunk=zombieMenuAlias+12;
                memcpy(win32_guest_ptr(zombieMenuChunk),menu.data(),menu.size());
            }
        }
        if(zombieMenuAlias)memcpy(win32_guest_ptr(zombieMenuAlias),win32_guest_ptr(raw),12);
        void *result=pluto_original_lua_read(s,pc,mem);
        if(zombieMenuChunk && s->gpr.rax.dword){
            s->gpr.rax.dword=zombieMenuChunk;win32_mem_write32(sizeOut,uint32_t(menu.size()));
        }
        return result;
    }
    return pluto_original_lua_read(s,pc,mem);
}
#else

// UNC hosts read five one-byte movement fields in each usercmd where the retail client writes
// four: theirs has one more at usercmd+0x26, between the two this client writes at +0x25 and
// +0x27. Without it the host reads every later bit of the packet one place early and sees button
// presses nobody made. After retail writes +0x25, add the "unchanged" bit the host expects.
extern "C" void *bo2_pluto_usercmd_byte(State *s,uint32_t pc,void *mem){
    uint32_t caller=win32_mem_read32(s->gpr.rsp.dword),msg=win32_arg(*s,0);
    void *result=pluto_original_usercmd_byte(s,pc,mem);
    // The two calls in MSG_WriteDeltaUsercmdKey that write usercmd+0x25.
    if((caller==0x6d1875 || caller==0x6d1961) && (bo2_unc_host_crossplay_active() || bo2_unc_active())){
        State saved=*s;
        uint32_t sp=(s->gpr.rsp.dword&~15u)-64;
        win32_mem_write32(sp,0xdead0004);
        win32_mem_write32(sp+4,msg);
        s->gpr.rsp.dword=sp;
        sub_6cf850(s,0x6cf850,mem);  // MSG_WriteBit0
        *s=saved;
    }
    return result;
}

extern "C" void *bo2_pluto_disconnect(State *s,uint32_t pc,void *mem){
    uint32_t localClient=win32_arg(*s,0);
    uint32_t caller=win32_mem_read32(s->gpr.rsp.dword);
    bool connectReset=caller==0x55508e;
    // Let retail send its final disconnect packets and finish guest cleanup.
    // The initial CL_Connect_f reset is distinguished inside the transport.
    void *result=pluto_original_disconnect(s,pc,mem);
    if(!localClient && !connectReset)directFeedKnown=false;
    bo2_unc_disconnected(localClient,connectReset,caller);
    if(!localClient && connectReset && bo2_unc_active() && !bo2_unc_lobby_active())
        setUNCMatchMode(s,mem);
    if(!localClient && !bo2_unc_active())lobbyRestore(s,mem);
    return result;
}

// The launcher installs this immutable chunk before starting the guest thread (the menu data and chunks are in the shared part above).
static std::vector<uint8_t> uncOptions;
static uint32_t stockMenuRecord;
// Two private require() names. The stock alias uses the game's own bytecode.
extern "C" void *bo2_pluto_lua_lookup(State *s,uint32_t pc,void *mem){
    if (bo2_perf_menu_lookup(s)) return mem;
    if(uncMainMenu.empty())return pluto_original_lua_lookup(s,pc,mem);
    const char *name=(const char*)win32_guest_ptr(win32_arg(*s,0));
    if(name && (!strcasecmp(name,"ui/t6/bo2stockmainmenu.lua") || !strcasecmp(name,"ui_mp/t6/bo2stockmainmenu.lua")) && stockMenuRecord){
        static uint32_t alias=0;
        if(!alias)alias=win32_shim_alloc(12,4);
        if(alias){
            memcpy(win32_guest_ptr(alias),win32_guest_ptr(stockMenuRecord),12);
            returns(*s,alias);return mem;
        }
    }
    if(uncModuleLookup(s,name))return mem;
    return pluto_original_lua_lookup(s,pc,mem);
}
static std::atomic<bool> uncBrowserRequested{false};
extern "C" bool bo2_unc_menu_prepare(const uint8_t *bytes,size_t size){
    static const uint8_t header[]={0x1b,'L','u','a',0x51,0x0d,1,4,4,4,4};
    if(!bytes || size<sizeof(header) || size>1024*1024 || memcmp(bytes,header,sizeof(header)))return false;
    uncOptions.assign(bytes,bytes+size);
    return true;
}
extern "C" bool bo2_unc_take_browser_request(){return uncBrowserRequested.exchange(false);}
extern "C" void *bo2_pluto_cbuf(State *s,uint32_t pc,void *mem){
    const uint32_t text=win32_arg(*s,1);
    if(text){
        const char *cmd=(const char*)win32_guest_ptr(text);
        if(cmd && !strcmp(cmd,"bo2_unc_party_tick\n")){
            if(bo2_unc_lobby_start_pending())lobbyStart(s,mem,"frontend command");
            else if(!bo2_unc_active())lobbyRestore(s,mem);
            win32_cdecl_ret(*s);return mem;
        }
    }
    if((!uncOptions.empty() || !uncMainMenu.empty()) && text){
        const char *line=(const char*)win32_guest_ptr(text);
        if(line && !strncmp(line,"bo2_unc_",8) && !uncMainMenu.empty()){
            size_t n=strnlen(line,80);
            if(n<80){
                std::string command(line,n);
                while(!command.empty() && (command.back()=='\r' || command.back()=='\n'))command.pop_back();
                if(command=="bo2_unc_refresh" || command.rfind("bo2_unc_find ",0)==0 || command.rfind("bo2_unc_join ",0)==0){
                    std::lock_guard<std::mutex> guard(menuLock);
                    if(menuAction.empty() || menuAction=="bo2_unc_refresh")menuAction=command;
                    win32_cdecl_ret(*s);return mem;
                }
            }
        }
        if(line && (!strcmp(line,"bo2_unc_browser") || !strcmp(line,"bo2_unc_browser\n"))){
            uncBrowserRequested=true;
            win32_cdecl_ret(*s);
            return mem;
        }
    }
    return pluto_original_cbuf(s,pc,mem);
}

extern "C" void *bo2_pluto_lua_read(State *s,uint32_t pc,void *mem){
    void *performanceMenu;
    if (bo2_perf_menu_read(s,pc,mem,&performanceMenu)) return performanceMenu;
    struct Script { const char *name; uint32_t offset,size,compiledSize,rawfile; };
    static Script scripts[]={
#include "mp-lua.inc"
    };
    static std::mutex scriptMutex;
    uint32_t raw=win32_arg(*s,1),sizeOut=win32_arg(*s,2);
    if(!uncMainMenu.empty() && raw && sizeOut){
        const char *name=(const char*)win32_guest_ptr(win32_mem_read32(raw));
        if(name && !strcasecmp(name,"ui_mp/t6/mainmenu.lua") && (!stockMenuRecord || raw==stockMenuRecord)){
            stockMenuRecord=raw;
            static uint32_t chunk=0;
            if(!chunk){
                chunk=win32_shim_alloc(uint32_t(uncMainMenu.size()),4);
                if(chunk)memcpy(win32_guest_ptr(chunk),uncMainMenu.data(),uncMainMenu.size());
            }
            void *result=pluto_original_lua_read(s,pc,mem);
            if(chunk && s->gpr.rax.dword){
                s->gpr.rax.dword=chunk;win32_mem_write32(sizeOut,uint32_t(uncMainMenu.size()));
            }
            return result;
        }
        if(name && !strcmp(name,"ui/t6/bo2unclist.lua")){
            win32_mem_write32(sizeOut,win32_mem_read32(raw+4));
            returns(*s,win32_mem_read32(raw+8));return mem;
        }
    }
    if(!uncOptions.empty() && raw && sizeOut){
        const char *name=(const char*)win32_guest_ptr(win32_mem_read32(raw));
        if(name && !strcmp(name,"ui/t6/menus/optionssettings.lua")){
            std::lock_guard<std::mutex> guard(scriptMutex);
            static uint32_t chunk=0;
            if(!chunk){
                chunk=win32_shim_alloc(uint32_t(uncOptions.size()),4);
                if(chunk)memcpy(win32_guest_ptr(chunk),uncOptions.data(),uncOptions.size());
            }
            void *result=pluto_original_lua_read(s,pc,mem);
            if(chunk && s->gpr.rax.dword){
                s->gpr.rax.dword=chunk;
                win32_mem_write32(sizeOut,uint32_t(uncOptions.size()));
            }
            return result;
        }
    }
    if(configured && phase==Phase::Playing && raw && win32_mem_read32(raw+4)){
        const char *name=reinterpret_cast<const char*>(win32_guest_ptr(win32_mem_read32(raw)));
        for(auto& script:scripts){
            if(!name || strcmp(name,script.name)) continue;
            std::lock_guard<std::mutex> guard(scriptMutex);
            if(!script.rawfile){
                uint32_t nameSize=static_cast<uint32_t>(strlen(script.name))+1;
                uint32_t payload=script.size+script.compiledSize;
                uint32_t record=win32_shim_alloc(12+payload+nameSize,4);
                if(!record) break;
                uint32_t bytes=record+12,guestName=bytes+payload;
                memcpy(win32_guest_ptr(bytes),bo2_mp_lua_bytes+script.offset,payload);
                memcpy(win32_guest_ptr(guestName),script.name,nameSize);
                win32_mem_write32(record,guestName);
                win32_mem_write32(record+4,script.size);
                win32_mem_write32(record+8,bytes);
                script.rawfile=record;
            }
            win32_mem_write32(s->gpr.rsp.dword+8,script.rawfile);
            // Retail hashes the original file. Give the VM the compiled form
            // of that same file, as its retail assets use T6 bytecode.
            void *result=pluto_original_lua_read(s,pc,mem);
            if(s->gpr.rax.dword && sizeOut){
                s->gpr.rax.dword=script.rawfile+12+script.size;
                win32_mem_write32(sizeOut,script.compiledSize);
            }
            return result;
        }
    }
    return pluto_original_lua_read(s,pc,mem);
}

// ---- UNC lobby join (Multiplayer only) ----------------------------------------------------------
// The retail client joins a party through its prober: StartInvite, then "joinParty", the host's
// "partyaccept", "memberJoin" and the party state. Retail resolves the host through Demonware; a UNC host
// is a plain UDP endpoint with an NDIR address. The hooks below make the same party code run against it,
// as the UNC PC client does. Every hook acts only while bo2_unc_lobby_active().
namespace {
// Calls a retail cdecl function on a scratch frame below the stack, as activateLocalSlot does. Returns eax.
template<size_t N>
uint32_t guestCall(State *s,void *mem,void *(*function)(State*,uint32_t,void*),uint32_t address,const uint32_t (&args)[N]) {
    State saved=*s;
    uint32_t sp=((s->gpr.rsp.dword-64-4*(N+1))&~15u)-4;   // sp+4 is 16-byte aligned, as at a call
    win32_mem_write32(sp,0xdead0005);
    for(size_t i=0;i<N;++i)win32_mem_write32(sp+4+4*i,args[i]);
    s->gpr.rsp.dword=sp;
    function(s,address,mem);
    uint32_t result=s->gpr.rax.dword;
    *s=saved;
    return result;
}
void writeNetadr(uint32_t out,uint32_t ip,uint16_t port) {
    uint8_t raw[4],adr[bo2unc::kNetadrSize];
    memcpy(raw,&ip,4);bo2unc::buildNetadr(adr,raw,port);
    for(size_t i=0;i<sizeof adr;++i)win32_mem_write8(out+i,adr[i]);
}
// Starts the party join once: the same calls as the UNC client's join command (retail addresses from the
// translated t6mp): session mode system link (0x6bf6b0 bit 2 off, bit 1 on), game mode private match
// (0x6bddf0), then PartyProber_StartInvite (0x578e60: prober, controller, session info, max players, 1, 0).
// The session and game mode words the start flips (bits 1 and 2 of the session word, bit 1 of the game mode
// word), as they were before the start; restored when the join has ended. Guest UI thread only.
struct LobbyFlips {bool applied=false;uint32_t session=0,gameMode=0;} lobbyFlips;
constexpr uint32_t kSessionModeWord=0x24848c4,kGameModeWord=0x2482690,kSessionLock=0x24848c0,kGameModeLock=0x248268c;
// The first Sys_GetPacket call of each client frame (retail 0x55d080, the client packet loop, which the main loop
// runs every frame whatever menu is open): the per-frame trigger that does not depend on any UI event.
constexpr uint32_t kClientPacketLoopCaller=0x55d0a7;
bool lobbyRestoreOwed(){return lobbyFlips.applied;}
// Private-match stats belong to the game connection. Preserve the frontend's mode
// so rebuilding its menus after a disconnect uses the same state as the first launch.
void setUNCMatchMode(State *s,void *mem) {
    if(win32_mem_read8(kSessionLock) || win32_mem_read8(kGameModeLock))return;
    if(!lobbyFlips.applied)lobbyFlips={true,win32_mem_read32(kSessionModeWord),win32_mem_read32(kGameModeWord)};
    guestCall(s,mem,sub_6bf6b0,0x6bf6b0,{2,0});
    guestCall(s,mem,sub_6bf6b0,0x6bf6b0,{1,1});
    guestCall(s,mem,sub_6bddf0,0x6bddf0,{1,1});
}

// ---- Tracing: one throttled line per gate (at most one a second, and one when what it tests changes) ----------
// The log names the gate and the values it tested; it holds no address, name or PIN.
enum LobbyGate : unsigned {GateRoot,GatePeer,GateProber,GateLock,GateAlloc,GateBegin,GateBeat,GateCount};
std::mutex traceLock;                       // guards the throttles, the pending clock and the seen list
bo2unc::ThrottledLog gateLogs[GateCount];
bo2unc::PendingClock pendingClock;
int64_t lastPendingAge=0;
std::vector<std::string> seenEvents;        // distinct (event, root) pairs of the UI dispatch while a start is pending
std::atomic<bool> uiRootSeen{false};        // the UI dispatch has seen the frontend's root
std::atomic<bool> pendingHint{false};       // the last answer of the per-frame trigger
std::atomic<bool> startRan{false};          // for the current request
std::atomic<unsigned> uiCalls{0},uiPumpCalls{0},frameCalls{0};
std::atomic<bool> lobbyBusy{false};         // a start or restore is in its guest calls (a nested hook must not begin another)
struct BusyRelease {~BusyRelease(){lobbyBusy=false;}};
int64_t lobbyNowMs(){
    return std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}
bool gateAllowed(LobbyGate gate,uint64_t key){
    std::lock_guard<std::mutex> guard(traceLock);
    return gateLogs[gate].allow(lobbyNowMs(),key);
}
// Follows the pending state as the guest asks for it. Returns the pending age in ms, or -1. Logs once when a
// pending start ends, and whether the start had run.
int64_t trackPending(bool pending){
    std::lock_guard<std::mutex> guard(traceLock);
    const bool was=pendingClock.seen();
    const int64_t age=pendingClock.observe(pending,lobbyNowMs());
    if(pending){
        lastPendingAge=age;
        if(!was){startRan=false;seenEvents.clear();}
    } else if(was)
        fprintf(stderr,"[unc-lobby] pending ended after %lld ms (the start had %srun)\n",(long long)lastPendingAge,startRan?"":"not ");
    pendingHint=pending;
    return age;
}
// Notes an (event, root) pair of the UI dispatch while a start is pending (engine strings; at most 16 distinct).
void noteUiEvent(const char *event,const char *root){
    std::string names[2];
    const char *texts[2]={event,root};
    for(int i=0;i<2;++i){
        size_t n=0;
        while(n<40 && texts[i][n]>=32 && texts[i][n]<127)++n;
        names[i].assign(texts[i],n);
        if(n==40)names[i]+="...";
    }
    std::lock_guard<std::mutex> guard(traceLock);
    if(seenEvents.size()>=16)return;
    const std::string pair=names[0]+"|"+names[1];
    for(const auto &known:seenEvents)if(known==pair)return;
    seenEvents.push_back(pair);
    fprintf(stderr,"[unc-lobby] ui event seen while pending: %s on %s\n",names[0].c_str(),names[1].c_str());
}

bool lobbyStart(State *s,void *mem,const char *source) {
    uint32_t ip=0;uint16_t port=0;
    // Nothing pending is the normal state of every call: no line.
    if(!bo2_unc_lobby_start_pending())return false;
    if(!bo2_unc_peer(&ip,&port)){
        if(gateAllowed(GatePeer,0))fprintf(stderr,"[unc-lobby] gate peer (%s): no route is installed\n",source);
        return false;
    }
    uint32_t prober=win32_mem_read32(0xc888e4);
    if(!prober){
        if(gateAllowed(GateProber,0))fprintf(stderr,"[unc-lobby] gate prober (%s): the prober pointer is null\n",source);
        return false;
    }
    // The session-mode setters (0x6bf6b0 locks on byte 0x24848c0) and the game-mode setter (0x6bddf0 locks on
    // byte 0x248268c) raise an engine error while locked; wait for the frontend instead.
    const uint32_t sessionLock=win32_mem_read8(kSessionLock),gameModeLock=win32_mem_read8(kGameModeLock);
    if(sessionLock || gameModeLock){
        if(gateAllowed(GateLock,(sessionLock?1u:0u)|(gameModeLock?2u:0u)))
            fprintf(stderr,"[unc-lobby] gate lock (%s): session mode lock %u, game mode lock %u\n",source,sessionLock,gameModeLock);
        return false;
    }
    if(lobbyBusy.exchange(true))return false;
    BusyRelease release;
    static uint32_t info=0;
    if(!info && !(info=win32_shim_alloc(0x40,4))){
        if(gateAllowed(GateAlloc,0))fprintf(stderr,"[unc-lobby] gate alloc (%s): the session info buffer could not be allocated\n",source);
        return false;
    }
    uint8_t raw[4],bytes[bo2unc::kSessionInfoSize];
    memcpy(raw,&ip,4);bo2unc::buildSessionInfo(bytes,raw,port);
    for(size_t i=0;i<sizeof bytes;++i)win32_mem_write8(info+i,bytes[i]);
    // Claim the start before any guest call: an event dispatched while they run must not start the join again.
    if(!bo2_unc_lobby_start_begin()){
        if(gateAllowed(GateBegin,0))fprintf(stderr,"[unc-lobby] gate begin (%s): the start was no longer pending\n",source);
        return false;
    }
    startRan=true;
    fprintf(stderr,"[unc-lobby] start running from the %s trigger after %lld ms pending (frontend root seen %d)\n",
        source,(long long)lastPendingAge,int(uiRootSeen.load()));
    // (A restore still owed from an earlier join keeps its saved values: the words now are not the original ones.)
    setUNCMatchMode(s,mem);
    uint32_t result=guestCall(s,mem,sub_578e60,0x578e60,{prober,0,info,18,1,0});
    fprintf(stderr,"[unc-lobby] call StartInvite(prober present, controller 0, info present, 18, 1, 0) -> %u\n",result);
    // The retry budget of the prober's JoinFrame state 6 (one more second of joinParty each): 8 as the UNC
    // client uses for a join found through the directory.
    win32_mem_write32(prober+0x1f5c,8);
    fprintf(stderr,"[unc-lobby] retry budget written: %u\n",win32_mem_read32(prober+0x1f5c));
    bo2_unc_lobby_start_done();
    fprintf(stderr,"[unc-lobby] party join started\n");
    return true;
}
// The join has ended: put back the session and game mode bits the start flipped, to what they were before it.
// The bits are set through the same retail setters (never written directly); while the engine holds their lock
// the restore waits for a later frame. Returns true once nothing is owed.
bool lobbyRestore(State *s,void *mem) {
    if(!lobbyFlips.applied)return true;
    if(win32_mem_read8(kSessionLock) || win32_mem_read8(kGameModeLock))return false;
    if(lobbyBusy.exchange(true))return false;
    BusyRelease release;
    if(!lobbyFlips.applied)return true;
    for(uint32_t bit:{1u,2u}) {
        uint32_t before=(lobbyFlips.session>>bit)&1;
        if(((win32_mem_read32(kSessionModeWord)>>bit)&1)!=before)guestCall(s,mem,sub_6bf6b0,0x6bf6b0,{bit,before});
    }
    uint32_t before=(lobbyFlips.gameMode>>1)&1;
    if(((win32_mem_read32(kGameModeWord)>>1)&1)!=before)guestCall(s,mem,sub_6bddf0,0x6bddf0,{1,before});
    lobbyFlips.applied=false;
    fprintf(stderr,"[unc-lobby] session and game mode restored after the join ended\n");
    return true;
}
// The per-frame trigger, run from the client packet loop's first Sys_GetPacket call of each frame (the main loop's
// thread, where a join command would run). It serves the pending start when the UI dispatch has seen the
// frontend's root, or after a grace time of waiting for it, and the restore after a join has ended. While a start
// is pending it also logs a heartbeat, so a UI dispatch that never arrives shows up as a counter that stays at zero.
void lobbyFrame(State *s,void *mem) {
    if(win32_mem_read32(s->gpr.rsp.dword)!=kClientPacketLoopCaller)return;
    const bool owed=lobbyRestoreOwed();
    if(!owed && !bo2_unc_active()){
        if(pendingHint.load())trackPending(false);
        return;
    }
    ++frameCalls;
    const bool pending=bo2_unc_lobby_start_pending();
    const int64_t age=trackPending(pending);
    if(pending){
        const bool rootSeen=uiRootSeen.load();
        const unsigned pumps=uiPumpCalls.load(),calls=uiCalls.load();
        if(gateAllowed(GateBeat,(calls?1u:0u)|(pumps?2u:0u)|(rootSeen?4u:0u)))
            fprintf(stderr,"[unc-lobby] waiting to start: pending %lld ms, ui dispatch calls %u, process_events on UIRoot0 %u, frontend root seen %d, frame trigger calls %u\n",
                (long long)age,calls,pumps,int(rootSeen),frameCalls.load());
        if(bo2unc::lobbyStartReady(rootSeen,age))lobbyStart(s,mem,"frame");
    } else if(owed && !bo2_unc_active())lobbyRestore(s,mem);
}
}

// Retail 0x77fa10 (cdecl: XSESSION_INFO*, netadr* out; al = success): the host or member address of a
// session info. Retail registers the security key and converts through Demonware; here the NDIR record
// carries the endpoint. The party state header names the host: the UNC host is the route's endpoint, in the
// form the prober's host slot has after the retail clobber (port 0x1370), which the transport answers for.
extern "C" void *bo2_pluto_read_usercmd_byte(State *s,uint32_t pc,void *mem){
    uint32_t caller=win32_mem_read32(s->gpr.rsp.dword);
    if((caller==0x6d13fb || caller==0x6d14a2) && bo2_unc_host_crossplay_active()){
        guestCall(s,mem,pluto_original_read_usercmd_byte,0x6cde10,
                  {win32_arg(*s,0),win32_arg(*s,1),0u});
    }
    return pluto_original_read_usercmd_byte(s,pc,mem);
}

extern "C" void *bo2_pluto_incoming_address(State *s,uint32_t pc,void *mem){
    if(!uncIncomingAddress(s))return pluto_original_incoming_address(s,pc,mem);
    returns(*s,1);return mem;
}

// Retail 0x77fa10 (cdecl: XSESSION_INFO*, netadr* out; al = success): the host or member address of a
// session info. Retail registers the security key and converts through Demonware; here the NDIR record
// carries the endpoint. The party state header names the host: the UNC host is the route's endpoint, in the
// form the prober's host slot has after the retail clobber (port 0x1370), which the transport answers for.
extern "C" void *bo2_pluto_convert(State *s,uint32_t pc,void *mem){
    uint32_t ip=0;uint16_t port=0;
    const bool hosting=bo2_unc_host_lan_active();
    if(!hosting && (!bo2_unc_lobby_active() || !bo2_unc_peer(&ip,&port)))return pluto_original_convert(s,pc,mem);
    uint32_t caller=win32_mem_read32(s->gpr.rsp.dword),info=win32_arg(*s,0),out=win32_arg(*s,1);
    if(!info || !out){returns(*s,0);return mem;}
    // 0x56649e: ParsePartyStateHeaderData; 0x5694a9: DoneParsingPartyState's resend.
    if(!hosting && (caller==0x56649e || caller==0x5694a9)){writeNetadr(out,ip,bo2unc::kPartyDirectPort);returns(*s,1);return mem;}
    uint8_t record[bo2unc::kNdirSize],address[4];
    for(size_t i=0;i<sizeof record;++i)record[i]=win32_mem_read8(info+8+i);
    uint16_t memberPort=0;
    if(!bo2unc::parseNdir(record,address,memberPort)){
        if(hosting)return pluto_original_convert(s,pc,mem);
        returns(*s,0);return mem;
    }
    uint32_t memberIp=0;memcpy(&memberIp,address,4);
    if(hosting && !bo2_unc_host_lan_peer(memberIp,memberPort)){returns(*s,0);return mem;}
    writeNetadr(out,memberIp,memberPort);
    returns(*s,1);return mem;
}

// Retail 0x59fe40 (cdecl: netadr*; returns the Demonware connection state, 2 = connected, 3 = none). A
// UNC host has no Demonware connection: its packets go out over the game socket at once.
extern "C" void *bo2_pluto_conn_status(State *s,uint32_t pc,void *mem){
    uint32_t ip=0;uint16_t port=0;
    const uint32_t address=win32_arg(*s,0);
    if(bo2_unc_host_lan_active() && address && win32_mem_read32(address+8)==4 &&
       bo2_unc_host_lan_peer(win32_mem_read32(address),uint16_t(win32_mem_read32(address+4)))){
        returns(*s,2);return mem;
    }
    if(bo2_unc_lobby_active() && bo2_unc_peer(&ip,&port)) {
        uint32_t adr=win32_arg(*s,0);
        if(adr && win32_mem_read32(adr)==ip){returns(*s,2);return mem;}
    }
    return pluto_original_conn_status(s,pc,mem);
}

// Retail 0x5a0ac0 (cdecl: XSESSION_INFO*, key*; al = registered): registers a security ID and key with
// Demonware. Without a Demonware service it reports failure, which the session code on the party path
// tests. There is nothing to register for a UNC host.
extern "C" void *bo2_pluto_dw_register(State *s,uint32_t pc,void *mem){
    if(bo2_unc_lobby_active()){returns(*s,1);return mem;}
    return pluto_original_dw_register(s,pc,mem);
}

// Retail PartyClient_JoinPotentialHost (0x569830) switches the session to ONLINE for an invited host
// (SessionModeSetMode 0 off at 0x569872, 1 off at 0x56987b, then 0x6bf810 on at 0x569882). A direct host
// keeps the system-link session the join start set up, as in the UNC client.
extern "C" void *bo2_pluto_session_mode(State *s,uint32_t pc,void *mem){
    uint32_t caller=win32_mem_read32(s->gpr.rsp.dword);
    if((caller==0x569877 || caller==0x569880) && bo2_unc_lobby_active()){returns(*s,0);return mem;}
    return pluto_original_session_mode(s,pc,mem);
}
extern "C" void *bo2_pluto_session_bit2(State *s,uint32_t pc,void *mem){
    if(win32_mem_read32(s->gpr.rsp.dword)==0x569887 && bo2_unc_lobby_active()){returns(*s,0);return mem;}
    return pluto_original_session_bit2(s,pc,mem);
}
// SVC_Info (6df260) answers "getinfo" in an online session only. A guest joining a running UNC match asks that first;
// without an answer it never goes on to connect. UNC hosts run a System Link session, so answer for them too.
extern "C" void *bo2_pluto_session_online(State *s,uint32_t pc,void *mem){
    if(win32_mem_read32(s->gpr.rsp.dword)==0x6df269 && bo2_unc_host_crossplay_active()){returns(*s,1);return mem;}
    return pluto_original_session_online(s,pc,mem);
}
#endif

extern "C" void *bo2_pluto_ui_dispatch(State *s,uint32_t pc,void *mem){
    const bool wanted=(configured && phase!=Phase::Idle) || bo2_unc_active();
    // After a lobby join has ended its route is closed and UNC is no longer active, but the mode flips the
    // start made are still to be put back.
#if !BO2_PLUTONIUM_ZOMBIES
    const bool restoreOwed=lobbyRestoreOwed();
#else
    const bool restoreOwed=false;
#endif
    if(wanted || restoreOwed){
        const char *event=(const char*)win32_guest_ptr(win32_arg(*s,1));
        const char *root=(const char*)win32_guest_ptr(win32_arg(*s,0));
        uint32_t vm=win32_arg(*s,2);
#if !BO2_PLUTONIUM_ZOMBIES
        ++uiCalls;
        if(pendingHint.load() && event && root)noteUiEvent(event,root);
#endif
        if(vm && event && root && !strcmp(event,"process_events") && !strcmp(root,"UIRoot0")){
            uint32_t env=win32_mem_read32(vm+0x3c);
            Member lui=env?tableValue(env,"LUI"):Member{false,0,0};
            Member roots=lui.tag==5?tableValue(lui.value,"roots"):Member{lui.inspected && !lui.tag,0,0};
            Member target=roots.tag==5?tableValue(roots.value,root):Member{roots.inspected && !roots.tag,0,0};
            static unsigned observations=0;
            if(observations++<4) fprintf(stderr,"[Plutonium LAN] UI dispatch %s, tags %u/%u/%u (resolved %d)\n",root,lui.tag,roots.tag,target.tag,target.inspected);
#if !BO2_PLUTONIUM_ZOMBIES
            ++uiPumpCalls;
            if(target.inspected && target.tag)uiRootSeen=true;
            else if(pendingHint.load() && gateAllowed(GateRoot,(uint64_t(lui.tag)<<8)|(uint64_t(roots.tag)<<4)|target.tag|(target.inspected?0x1000u:0u)))
                fprintf(stderr,"[unc-lobby] gate root (ui): LUI/roots/UIRoot0 tags %u/%u/%u, resolved %d\n",lui.tag,roots.tag,target.tag,int(target.inspected));
            // A UNC lobby join starts here, on the guest UI thread, once the frontend's root exists.
            if(target.inspected && target.tag && bo2_unc_lobby_start_pending()) lobbyStart(s,mem,"ui");
            // A join that has ended (failed, refused, timed out, left, cancelled): restore the flips from the start.
            if(restoreOwed && target.inspected && target.tag && !bo2_unc_active()) lobbyRestore(s,mem);
#endif
            if(wanted && target.inspected && !target.tag){returns(*s,0);return mem;}
        }
    }
    return pluto_original_ui_dispatch(s,pc,mem);
}

#include "SteamSwitch.inc"
