#pragma once
#include "UNCProtocol.h"
#include <algorithm>
#include <charconv>

namespace bo2unc {
enum class HostPhase { Waiting, Starting, Playing, Returning };

// A fresh snapshot of the ordinary, unmodded listen party. The engine adapter
// supplies its active protocol, schema and occupancy (including loading players).
struct HostLobby {
    std::string name, map, gametype, mode, location, installID, pin, group, laddr;
    unsigned players=0, capacity=0, protocol=0, checksum=0, readyPlayers=0;
    HostPhase phase=HostPhase::Waiting;
};

inline bool hostToken(const std::string &value,size_t limit) {
    return !value.empty() && value.size()<=limit && std::all_of(value.begin(),value.end(),[](unsigned char c){
        return (c>='0' && c<='9') || (c>='a' && c<='z') || (c>='A' && c<='Z') || c=='_' || c=='-';
    });
}

inline bool hostNameValid(const std::string &name) {
    return !name.empty() && name.size()<=31 && std::none_of(name.begin(),name.end(),
        [](unsigned char c){return c<32 || c>126 || c=='\\' || c=='"' || c==';';});
}

// The host's address on its own network as "a.b.c.d:port" (the reference host's \laddr\ key): private IPv4 only (10/8, 172.16/12,
// 192.168/16), port 1..65535. A public, shared (100.64/10), loopback or link-local address is never listed.
inline bool lanAddressValid(const std::string &value) {
    unsigned part[4]={0,0,0,0},port=0,digits=0,field=0;
    size_t i=0;
    for(;i<value.size();++i){
        char c=value[i];
        if(c>='0' && c<='9'){
            if(++digits>5)return false;
            if(field<4)part[field]=part[field]*10+unsigned(c-'0');else port=port*10+unsigned(c-'0');
        }else if(c=='.' && field<3 && digits){++field;digits=0;}
        else if(c==':' && field==3 && digits){field=4;digits=0;}
        else return false;
    }
    if(field!=4 || !digits || !port || port>65535)return false;
    for(unsigned p:part)if(p>255)return false;
    return part[0]==10 || (part[0]==172 && part[1]>=16 && part[1]<=31) || (part[0]==192 && part[1]==168);
}

// ip in host byte order: 10/8, 172.16/12, 192.168/16.
inline bool lanRange(uint32_t ip) {return (ip>>24)==10 || (ip>>20)==0xac1 || (ip>>16)==0xc0a8;}
// A first packet from `source` (a private address) arrives while a direct route to `route` (the guest's public mapping the
// directory named) is still unanswered: the guest is behind the same router as this host (see MatchHost::lanGuest).
inline bool lanRebindAllowed(uint32_t source,uint32_t route,bool relay,bool heard,bool forwarded,bool playing,bool live) {
    return lanRange(source) && live && route && !lanRange(route) && !relay && !heard && !forwarded && !playing;
}

inline std::optional<std::string> hostInfo(const HostLobby &lobby) {
    if(!hostNameValid(lobby.name))return {};
    if((lobby.mode!="mp" && lobby.mode!="zm") || !hostToken(lobby.map,63) || !hostToken(lobby.gametype,31) ||
       !installIdValid(lobby.installID) || (!lobby.pin.empty() && !pinValid(lobby.pin)) ||
       !lobby.protocol || !lobby.checksum || !lobby.players || lobby.players>lobby.capacity || lobby.capacity>18 ||
       lobby.readyPlayers>lobby.players)return {};
    if(lobby.map.compare(0,3,lobby.mode+"_") || lobby.gametype=="k9" || lobby.gametype=="K9")return {};
    if(!lobby.location.empty() && (lobby.mode!="zm" || !hostToken(lobby.location,31)))return {};
    if(!lobby.group.empty() && (lobby.mode!="zm" || !hostToken(lobby.group,31)))return {};
    if(!lobby.laddr.empty() && !lanAddressValid(lobby.laddr))return {};
    std::string phase;
    switch(lobby.phase){
        case HostPhase::Waiting: phase=lobby.mode=="zm" && lobby.players==lobby.readyPlayers?"ready":"wait";break;
        case HostPhase::Starting: phase="start";break;
        case HostPhase::Playing: phase="play";break;
        case HostPhase::Returning: phase="return";break;
    }
    std::string info="\\hostname\\"+lobby.name+"\\mapname\\"+lobby.map+"\\gametype\\"+lobby.gametype+
        "\\players\\"+std::to_string(lobby.players)+"\\max\\"+std::to_string(lobby.capacity)+
        "\\state\\"+(lobby.phase==HostPhase::Playing?"match":"lobby")+"\\phase\\"+phase+
        "\\protocol\\"+std::to_string(lobby.protocol)+"\\netfieldchk\\"+std::to_string(lobby.checksum)+
        "\\mode\\"+lobby.mode+"\\plat\\ios\\uid\\"+lobby.installID+"\\showip\\0";
    if(!lobby.location.empty())info+="\\zmloc\\"+lobby.location;
    if(!lobby.group.empty())info+="\\zmgroup\\"+lobby.group;
    if(!lobby.laddr.empty())info+="\\laddr\\"+lobby.laddr;
    if(!lobby.pin.empty())info+="\\pin\\"+lobby.pin;
    return info;
}

// One owner per bound socket and resolved indexer endpoint. Feed replies only
// after validating their source on that socket. Destroy on path/socket change.
class HostListing {
public:
    const std::string &serverID() const {return id;}
    bool closed() const {return stopped;}
    bool authorizes(const Packet &packet) const {
        const auto &f=packet.fields;
        return !id.empty() && cookie!="-" && f.size()>=4 && f[0]=="punch" &&
               f[3]==cookie && packet.body.empty();
    }

    std::optional<std::string> frame(const HostLobby &lobby,int64_t nowMs) {
        if(stopped)return {};
        auto info=hostInfo(lobby);
        if(!info)return withdraw();
        if(!id.empty() && nowMs-lastAck>=3*interval){
            id.clear();
            interval=2000;
        }
        bool changed=!id.empty() && *info!=lastInfo && nowMs-lastSend>=1000;
        if(sent && nowMs-lastSend<interval && !changed)return {};
        lastInfo=std::move(*info);
        sent=true;
        lastSend=nowMs;
        return "T6IX1 hb "+cookie+" "+std::to_string(++sequence)+"\n"+lastInfo;
    }

    void reply(const Packet &packet,int64_t nowMs) {
        const auto &f=packet.fields;
        if(!sent || stopped || f.empty())return;
        if(f[0]=="cookie" && f.size()==2 && f[1]!="-" && hostToken(f[1],23) && f[1]!=cookie){
            cookie=f[1];
            id.clear();
            sent=false;
            interval=2000;
        }else if(f[0]=="ok" && f.size()==3 && cookie!="-" && hostToken(f[1],7) && f[1]!="-"){
            unsigned seconds=0;
            auto parsed=std::from_chars(f[2].data(),f[2].data()+f[2].size(),seconds);
            if(parsed.ec!=std::errc{} || parsed.ptr!=f[2].data()+f[2].size())return;
            interval=seconds>=2 && seconds<=120?seconds*1000:10000;
            id=f[1];
            lastAck=nowMs;
        }else if(f[0]=="stop" && f.size()==2 && cookie!="-" && f[1]==cookie){
            stopped=true;
            id.clear();
        }else if(f[0]=="err" && f.size()>=2){
            interval=30000;
            lastSend=nowMs;
            id.clear();
        }
    }

    std::optional<std::string> withdraw() {
        std::optional<std::string> bye;
        if(cookie!="-" && !stopped)bye="T6IX1 bye "+cookie;
        *this=HostListing{};
        return bye;
    }
private:
    std::string cookie="-",id,lastInfo;
    uint32_t sequence=0;
    int64_t lastSend=0,lastAck=0,interval=2000;
    bool stopped=false,sent=false;
};
}
