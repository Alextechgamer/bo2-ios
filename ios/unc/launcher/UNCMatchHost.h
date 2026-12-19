#pragma once
#include "UNCHost.h"
#include "../common/UNCHostLAN.h"
#include "UNCNetInfo.h"
#include <ifaddrs.h>
#include <net/if.h>
#include <arpa/inet.h>
#include <unistd.h>
#include <array>
#include <cstring>
#include <cstdlib>
#include <cstdio>
#include <string>

namespace bo2unc {
// Each admitted internet endpoint gets a separate, connected loopback socket.
// The engine's LAN transport never has a wildcard peer or a public listener.
class MatchHost {
    struct Peer {
        int fd=-1;
        sockaddr_in remote{};
        int64_t expires=0,nextProbe=0;
        unsigned probes=0;
        bool playing=false,heard=false,forwarded=false,replied=false;
        uint8_t nonces[16][4]{};   // the last probes' nonces: a relay's answer can be several probes late
        // Diagnostics only: what this route did, so a phone log says why a guest never got in.
        bool relay=false;
        int64_t born=0;
        unsigned acks=0,stale=0,inbound=0,frames=0,replies=0,dropped=0,pings=0;
    };
    std::array<Peer,17> peers{};
    int external=-1, game=-1;
    sockaddr_in directory{},local{};
    HostListing listing;
    HostLobby lobby;
    bool refused=false;
    int64_t nextListingCheck=0;
    const char *notice=nullptr;
    bool busy=false;
    int64_t lastStep=0;
    int64_t pongSecond=0,lastStrayLog=0;
    unsigned pongs=0,strays=0,directoryOdd=0;
    std::string lastInfoLogged,loggedId,lastDirWord;
    int64_t lastDirAt=0,maxGap=0;
    void report(const char *event){
        fprintf(stderr,"[unc-host] %s\n",event);
        if(lobby.phase==HostPhase::Playing)notice=event;
    }
    static std::string head(const uint8_t *b,ssize_t n){
        static const char digits[]="0123456789abcdef";
        std::string out;
        for(ssize_t i=0;i<n && i<8;++i){out.push_back(digits[b[i]>>4]);out.push_back(digits[b[i]&15]);}
        return out;
    }
    // The shape of a packet for the log: digits as 9, letters as a, other printable characters as they are, the rest ?. No value is kept.
    static std::string shape(const uint8_t *b,ssize_t n){
        std::string out;
        for(ssize_t i=0;i<n && i<48;++i){
            const unsigned char c=b[i];
            out.push_back(c>='0'&&c<='9'?'9':((c>='a'&&c<='z')||(c>='A'&&c<='Z'))?'a':(c>=32&&c<127)?char(c):'?');
        }
        return out;
    }
    // Words from the directory are logged only as short ASCII tokens.
    static std::string token(const std::string &w){
        std::string out;
        for(char c:w){if(out.size()>=16)break;out.push_back((c>='0'&&c<='9')||(c>='a'&&c<='z')||(c>='A'&&c<='Z')?c:'?');}
        return out;
    }
    // One line when a route ends: no addresses, only counts. A route that only ever answered probes is what a
    // server browser's ping through the relay looks like; a route that sent game frames is a player.
    void endPeer(const Peer &peer,int64_t now,const char *how){
        if(!peer.expires)return;
        const char *verdict=peer.playing?"joined":peer.replied?"game replied, no accept":peer.forwarded?"frames, no game reply":
            peer.heard?"echo only (probe or browser ping, no game data)":"silent";
        fprintf(stderr,"[unc-host] route ended (%s): %s, %llds, probes sent %u, acks %u, stale acks %u, inbound probes %u, pings %u, game frames %u, game replies %u, dropped %u -> %s\n",
                how,peer.relay?"relay":"direct",(long long)((now-peer.born)/1000),peer.probes,peer.acks,peer.stale,peer.inbound,peer.pings,
                peer.frames,peer.replies,peer.dropped,verdict);
    }
    // The heartbeat's info string without the name, the install ID and the PIN.
    static std::string publicInfo(const std::string &frame){
        auto nl=frame.find('\n');
        std::string info=nl==frame.npos?"":frame.substr(nl+1),out;
        size_t pos=0;
        while(pos<info.size()){
            if(info[pos]=='\\')++pos;
            auto k=info.find('\\',pos);if(k==info.npos)break;
            auto v=info.find('\\',k+1);
            std::string key=info.substr(pos,k-pos),val=info.substr(k+1,v==info.npos?info.npos:v-k-1);
            pos=v==info.npos?info.size():v+1;
            if(key=="hostname"||key=="uid"||key=="pin"||key=="laddr")val="*";
            out+=" "+key+"="+val;
        }
        return out;
    }
    // An answer to one of the last 16 probes. With a relay round trip of 300 ms the answer to a probe arrives after
    // three newer probes went out, so only the newest nonce would reject most answers.
    static bool ackedProbe(const Peer &peer,const uint8_t *nonce){
        for(unsigned i=0;i<peer.probes && i<16;++i)if(!memcmp(peer.nonces[(peer.probes-1-i)%16],nonce,4))return true;
        return false;
    }
    bool pong(const sockaddr_in &to,const uint8_t *b,ssize_t n,int64_t now){
        // "T6IX1 ping <token>" is a server browser's ping (the reference host, net_direct_index.cpp 1673-1683, answers "T6IX1 pong <token>" to any
        // sender for a token shorter than 24 characters, up to 50 a second). Through the relay the directory sends it as a 29-byte message with
        // an opaque 18-character token of letters and digits (phone log, 15 Dec): 0.8.20 only accepted "digits:digits" tokens, so every
        // browser ping through the relay went unanswered and the listing showed no ping. Here only an admitted route is answered: the
        // listing hides this address, and strangers must not use the budget.
        if(n<12 || n>11+23 || memcmp(b,"T6IX1 ping ",11))return false;
        for(ssize_t i=11;i<n;++i)if(!((b[i]>='0' && b[i]<='9') || (b[i]>='a' && b[i]<='z') || (b[i]>='A' && b[i]<='Z') || b[i]==':' || b[i]=='_' || b[i]=='-'))return false;
        if(now/1000!=pongSecond){pongSecond=now/1000;pongs=0;}
        if(++pongs>50)return true;
        uint8_t reply[48];
        memcpy(reply,"T6IX1 pong ",11);memcpy(reply+11,b+11,size_t(n-11));
        emit(to,reply,size_t(n));
        return true;
    }
    void stray(const sockaddr_in &from,const uint8_t *b,ssize_t n,int64_t now){
        // A route that is not (or no longer) in the table: late packets, a relay answering from another port, noise.
        ++strays;
        bool directoryIp=from.sin_addr.s_addr==directory.sin_addr.s_addr,peerIp=false;
        for(auto &p:peers)if(p.expires>now && p.remote.sin_addr.s_addr==from.sin_addr.s_addr)peerIp=true;
        if(strays<=12 || now-lastStrayLog>=60000){
            lastStrayLog=now;
            fprintf(stderr,"[unc-host] stray packet #%u: port %u, len %zd, head %s, directory ip %d, route ip %d\n",
                    strays,unsigned(ntohs(from.sin_port)),n,head(b,n).c_str(),directoryIp,peerIp);
        }
    }
    // A first packet from a private address while a direct route to a PUBLIC address is still unanswered: a guest behind the
    // same router as this host (same public IP; the directory sent us its public mapping, a router without hairpin never delivers
    // it, so the guest was told our \laddr\ and sends from its LAN address). The oldest such route moves to that address. Only
    // punch probes and game frames count, only private source addresses, and only a route nothing has been heard on.
    bool lanGuest(const sockaddr_in &from,const uint8_t *b,ssize_t n,int64_t now){
        const uint32_t a=ntohl(from.sin_addr.s_addr);
        if(!lanRange(a))return false;
        const bool probe=(n==12 && !memcmp(b,"T6PUNCH\2",8)) || (n==8 && !memcmp(b,"T6PUNCH\1",8));
        const bool frame=n>=6 && n<=1269 && b[0]==0x57 && b[1]==4;
        if(!probe && !frame)return false;
        Peer *pick=nullptr;
        for(auto &peer:peers){
            if(!lanRebindAllowed(a,ntohl(peer.remote.sin_addr.s_addr),peer.relay,peer.heard,peer.forwarded,peer.playing,peer.expires>now))continue;
            if(!pick || peer.born<pick->born)pick=&peer;
        }
        if(!pick)return false;
        pick->remote=from;
        fprintf(stderr,"[unc-host] route moved to the guest's own network address (same router), port %u\n",unsigned(ntohs(from.sin_port)));
        return true;
    }
    static bool same(const sockaddr_in &a,const sockaddr_in &b){
        return a.sin_addr.s_addr==b.sin_addr.s_addr && a.sin_port==b.sin_port;
    }
    static int bound(sockaddr_in &address,uint32_t ip){
        int fd=socket(AF_INET,SOCK_DGRAM,0);
        if(fd<0)return -1;
        address={};address.sin_family=AF_INET;address.sin_addr.s_addr=ip;
        socklen_t n=sizeof(address);
        if(bind(fd,(sockaddr*)&address,n) || getsockname(fd,(sockaddr*)&address,&n)){
            close(fd);return -1;
        }
        return fd;
    }
    // "a.b.c.d:port" of this socket on its own network when that address is private (the reference host's \laddr\ key): the
    // directory can then send a guest behind the same router to it instead of the public address, which a router that does
    // not loop traffic back (no NAT hairpin) never delivers. "" when the way out is not a private address. No packet is sent.
    // BO2_UNC_LADDR=0 turns it off (testing).
    static std::string lanAddress(int fd,const sockaddr_in &toward){
        if(const char *off=getenv("BO2_UNC_LADDR"))if(!strcmp(off,"0"))return "";
        int probe=socket(AF_INET,SOCK_DGRAM,0);
        if(probe<0)return "";
        sockaddr_in me{};socklen_t n=sizeof(me);
        bool known=!connect(probe,(const sockaddr*)&toward,sizeof(toward)) && !getsockname(probe,(sockaddr*)&me,&n);
        close(probe);
        // Not on cellular: carriers put many phones behind one public address, and their private addresses are no use to each other.
        if(known){
            ifaddrs *list=nullptr;
            if(!getifaddrs(&list)){
                for(ifaddrs *item=list;item;item=item->ifa_next)
                    if(item->ifa_addr && item->ifa_addr->sa_family==AF_INET &&
                       ((sockaddr_in*)item->ifa_addr)->sin_addr.s_addr==me.sin_addr.s_addr &&
                       !strcmp(interfaceKind(item->ifa_name),"cellular")){known=false;break;}
                freeifaddrs(list);
            }
        }
        sockaddr_in bound{};socklen_t m=sizeof(bound);
        if(!known || getsockname(fd,(sockaddr*)&bound,&m) || !bound.sin_port)return "";
        char text[INET_ADDRSTRLEN];
        if(!inet_ntop(AF_INET,&me.sin_addr,text,sizeof(text)))return "";
        std::string value=std::string(text)+":"+std::to_string(ntohs(bound.sin_port));
        return lanAddressValid(value)?value:"";
    }
    void emit(const sockaddr_in &to,const void *bytes,size_t size){
        sendto(external,bytes,size,MSG_DONTWAIT,(const sockaddr*)&to,sizeof(to));
    }
    void control(const Packet &packet,int64_t now) {
        if(listing.authorizes(packet)){
            const auto &f=packet.fields;
            sockaddr_in dest{};dest.sin_family=AF_INET;
            unsigned port=0;
            auto end=f[2].data()+f[2].size();
            auto p=std::from_chars(f[2].data(),end,port);
            const bool viaRelay=f[1]=="0";
            if(p.ec!=std::errc{} || p.ptr!=end || !port || port>65535){
                fprintf(stderr,"[unc-host] punch ignored: bad port (%s)\n",viaRelay?"relay":"direct");return;
            }
            dest.sin_port=htons(port);
            if(viaRelay)dest.sin_addr=directory.sin_addr;
            else {
                if(inet_pton(AF_INET,f[1].c_str(),&dest.sin_addr)!=1){
                    fprintf(stderr,"[unc-host] punch ignored: bad address (direct, port %u)\n",port);return;
                }
                uint32_t a=ntohl(dest.sin_addr.s_addr);
                if(!(a>>24) || a>>24==127 || a>>24==10 || a>>20==0xac1 || a>>16==0xc0a8 ||
                   a>>16==0xa9fe || a>>22==0x191 || a>>24>=224){
                    fprintf(stderr,"[unc-host] punch ignored: private or reserved address (direct, port %u)\n",port);return;
                }
            }
            if(same(dest,directory)){fprintf(stderr,"[unc-host] punch ignored: the directory itself\n");return;}
            Peer *slot=nullptr;
            for(auto &peer:peers){
                if(peer.expires>now && same(dest,peer.remote)){
                    // A fresh directory grant can arrive just before the old route expires.
                    if(!peer.playing){
                        peer.expires=now+20000;
                        peer.probes=0;peer.nextProbe=now;
                        peer.heard=peer.forwarded=peer.replied=false;
                        fprintf(stderr,"[unc-host] punch repeated for a known route (%s, port %u)\n",viaRelay?"relay":"direct",port);
                        report("Guest retrying connection");
                    }
                    return;
                }
                if(!slot && peer.expires<=now)slot=&peer;
            }
            // Server browsers measure their ping through the same route as a join and never send a game frame.
            // They must not keep a player out: the oldest such probe gives up its place.
            if(!slot)for(auto &peer:peers)if(!peer.forwarded && (!slot || peer.expires<slot->expires))slot=&peer;
            if(!slot){fprintf(stderr,"[unc-host] punch ignored: every route is in use by a player\n");return;}
            endPeer(*slot,now,"replaced");
            // Discard replies to the previous occupant before reusing its port.
            char discard[1400];
            while(recv(slot->fd,discard,sizeof(discard),MSG_DONTWAIT)>0){}
            *slot=Peer{slot->fd,dest,now+20000,now};
            slot->relay=viaRelay;slot->born=now;
            fprintf(stderr,"[unc-host] punch request: %s, port %u\n",viaRelay?"relay":"direct",port);
            report(viaRelay?"Guest connecting via relay":"Guest connecting");
            return;
        }
        if(packet.fields[0]=="punch"){
            fprintf(stderr,"[unc-host] punch not accepted: %zu words, listed %d\n",packet.fields.size(),int(!listing.serverID().empty()));
            report("Guest route not authorized. Refresh and retry.");return;
        }
        {
            const auto &w=packet.fields[0];
            if(w!="cookie" && w!="ok" && w!="err" && w!="stop" && directoryOdd++<8)
                fprintf(stderr,"[unc-host] directory sent an unhandled word: %s (%zu words)\n",token(w).c_str(),packet.fields.size());
        }
        lastDirWord=token(packet.fields[0]);lastDirAt=now;
        listing.reply(packet,now);
        nextListingCheck=now;
        if(packet.fields[0]=="err")refused=true;
        if(!listing.serverID().empty())refused=false;
    }
public:
    MatchHost()=default;
    MatchHost(const MatchHost &)=delete;
    MatchHost &operator=(const MatchHost &)=delete;
    ~MatchHost(){stop();}
    bool open(const sockaddr_in &index,const HostLobby &settings,
              bool (*attach)(int,const BO2UNCHostPeer*,size_t)){
        if(external>=0 || !attach || index.sin_family!=AF_INET || !index.sin_port ||
           (settings.mode!="mp" && settings.mode!="zm") || settings.phase!=HostPhase::Waiting ||
           settings.capacity<2 || settings.capacity>peers.size()+1 || !hostInfo(settings))return false;
        directory=index;lobby=settings;refused=false;nextListingCheck=0;
        sockaddr_in outside{};
        external=bound(outside,INADDR_ANY);
        game=bound(local,htonl(INADDR_LOOPBACK));
        std::array<BO2UNCHostPeer,17> endpoints{};
        if(external<0 || game<0){stop();return false;}
        for(size_t i=0;i<peers.size();++i){
            sockaddr_in addr{};
            peers[i].fd=bound(addr,htonl(INADDR_LOOPBACK));
            if(peers[i].fd<0 || connect(peers[i].fd,(sockaddr*)&local,sizeof(local))){stop();return false;}
            endpoints[i]={addr.sin_addr.s_addr,ntohs(addr.sin_port)};
        }
        if(!attach(game,endpoints.data(),endpoints.size())){stop();return false;}
        lobby.laddr=lanAddress(external,directory);
        if(!hostInfo(lobby))lobby.laddr.clear();
        close(game);game=-1; // runtime duplicated the socket
        return true;
    }
    void roster(const std::string &map,const std::string &mode,unsigned count,HostPhase phase){
        if(!count || count>lobby.capacity || !hostToken(map,63) || map.rfind(lobby.mode+"_",0)!=0 ||
           !hostToken(mode,31) || mode=="k9" || mode=="K9")return;
        if(map!=lobby.map || mode!=lobby.gametype || count!=lobby.players || phase!=lobby.phase)
            nextListingCheck=0;
        if(phase!=lobby.phase){
            fprintf(stderr,"[unc-host] phase=%d\n",int(phase));
            // The match is over but its party is not. Give guests time to load their menus, then treat them as lobby
            // members again so the next match connects them from the start.
            for(auto &p:peers)if(p.expires>lastStep && p.playing){
                if(phase==HostPhase::Returning)p.expires=lastStep+60000;
                else if(lobby.phase==HostPhase::Returning && phase!=HostPhase::Playing){p.playing=false;p.replied=true;p.expires=std::max(p.expires,lastStep+30000);}
            }
            // A paired guest can be silent while both devices load the map.
            // Bound the grace period and end it on cancellation or map entry.
            for(auto &p:peers)if(p.expires>lastStep && p.forwarded && p.replied && !p.playing){
                if(phase==HostPhase::Starting)p.expires=lastStep+120000;
                else if(lobby.phase==HostPhase::Starting)p.expires=lastStep+30000;
            }
        }
        lobby.map=map;lobby.gametype=mode;lobby.players=count;lobby.phase=phase;
    }
    // Zombies: the start location and mode group of the lobby, and its size (4, 8 in grief), as the stock lobby has them now.
    void zombies(const std::string &location,const std::string &group,unsigned capacity){
        if(lobby.mode!="zm" || (!location.empty() && !hostToken(location,31)) || (!group.empty() && !hostToken(group,31)) ||
           capacity<2 || capacity>peers.size()+1 || capacity<lobby.players)return;
        if(location!=lobby.location || group!=lobby.group || capacity!=lobby.capacity)nextListingCheck=0;
        lobby.location=location;lobby.group=group;lobby.capacity=capacity;
    }
    void returning(){
        if(lobby.phase==HostPhase::Playing)roster(lobby.map,lobby.gametype,lobby.players,HostPhase::Returning);
    }
    const std::string &id()const{return listing.serverID();}
    bool rejected()const{return refused || listing.closed();}
    bool closed()const{return listing.closed();}
    bool hasRoutes()const{return busy;}
    const char *takeNotice(){auto result=notice;notice=nullptr;return result;}
    // The publisher owns the duplicates until its dispatch cancellation handlers run.
    int copySocket(size_t index)const{
        if(index>peers.size() || external<0)return -1;
        return dup(index==0?external:peers[index-1].fd);
    }
    // -1 services all sockets (fallback and tests), -2 only scheduled work.
    void step(int64_t now,int ready=-1){
        if(external<0 || listing.closed())return;
        if(lastStep)maxGap=std::max(maxGap,now-lastStep);
        lastStep=now;
        for(auto &peer:peers)if(peer.expires && peer.expires<=now){
            if(!peer.playing && lobby.phase==HostPhase::Playing){
                const char *why=peer.replied?"Guest handshake timed out. Retry joining.":
                    peer.forwarded?"No game reply. Try joining before start.":
                    peer.heard?"Guest reached host but sent no game data. Retry.":
                    "No guest traffic. Check network and retry.";
                bool other=false;
                for(auto &p:peers)if(p.expires>now)other=true;
                if(!other && peer.forwarded)report(why);
                else fprintf(stderr,"[unc-host] %s\n",why);
            }
            endPeer(peer,now,peer.playing?"left":"expired");
            peer=Peer{peer.fd};
        }
        uint8_t b[1401];
        for(unsigned i=0;(ready==-1 || ready==0) && i<96;++i){
            sockaddr_in from{};socklen_t len=sizeof(from);
            ssize_t n=recvfrom(external,b,sizeof(b),MSG_DONTWAIT,(sockaddr*)&from,&len);
            if(n<0)break;
            if(same(from,directory)){
                if(auto pkt=decode(std::string((char*)b,n)))control(*pkt,now);
                if(listing.closed())return;
                continue;
            }
            bool matched=false;
            for(auto &peer:peers)if(peer.expires>now && same(peer.remote,from)){
                matched=true;
                if(n==12 && !memcmp(b,"T6PUNCH\2",8)){
                    memcpy(b,"T6PACK!\2",8);emit(from,b,12);
                    if(!peer.inbound)fprintf(stderr,"[unc-host] inbound probe%s\n",peer.heard?" (route already acknowledged)":"");
                    ++peer.inbound;peer.heard=true;
                }else if(n==8 && !memcmp(b,"T6PUNCH\1",8)){
                    // The old one-way punch: nothing to answer.
                    ++peer.inbound;peer.heard=true;
                }else if(n==12 && !memcmp(b,"T6PACK!\2",8)){
                    // An answer to a probe of a route that was reset in between counts apart from the drops.
                    if(ackedProbe(peer,b+8)){
                        if(!peer.acks)fprintf(stderr,"[unc-host] probe acknowledged\n");
                        ++peer.acks;
                    }else ++peer.stale;
                    peer.heard=true;
                }else if(pong(from,b,n,now)){
                    ++peer.pings;peer.heard=true;
                }else if(n>=6 && n<=1269 && b[0]==0x57 && b[1]==4 && (b[2]>>4)<=5 && (b[2]&15)<=5){
                    // The runtime checks the full checksum before the engine sees it.
                    if(send(peer.fd,b,n,MSG_DONTWAIT)!=n)break;
                    if(!peer.forwarded)fprintf(stderr,"[unc-host] first guest frame forwarded\n");
                    peer.forwarded=true;++peer.frames;
                    if(peer.playing)peer.expires=std::max(peer.expires,now+30000);
                }else{
                    // Nothing in this route's grammar: say what it was, for the first few only.
                    if(++peer.dropped<=4)
                        fprintf(stderr,"[unc-host] route dropped packet %u: len %zd, head %s, shape \"%s\" (%s)\n",peer.dropped,n,head(b,n).c_str(),shape(b,n).c_str(),peer.relay?"relay":"direct");
                }
                break;
            }
            if(!matched && lanGuest(from,b,n,now)){
                // The guest sits behind the same router: its packets come from its own network address, not from the public
                // mapping the directory named. That route now lives at the LAN address; handle this packet again as its own.
                for(auto &peer:peers)if(peer.expires>now && same(peer.remote,from)){
                    if(n==12 && !memcmp(b,"T6PUNCH\2",8)){
                        memcpy(b,"T6PACK!\2",8);emit(from,b,12);
                        ++peer.inbound;peer.heard=true;
                        fprintf(stderr,"[unc-host] inbound probe (guest on the same network)\n");
                    }else if(n==8 && !memcmp(b,"T6PUNCH\1",8)){++peer.inbound;peer.heard=true;}
                    else if(n>=6 && n<=1269 && b[0]==0x57 && b[1]==4 && send(peer.fd,b,n,MSG_DONTWAIT)==n){
                        fprintf(stderr,"[unc-host] first guest frame forwarded (guest on the same network)\n");
                        peer.forwarded=true;++peer.frames;
                    }
                    matched=true;break;
                }
            }
            if(!matched)stray(from,b,n,now);
        }
        unsigned connected=1;
        busy=false;
        for(auto &peer:peers){
            bool readable=ready==(&peer-peers.data())+1;
            if(readable && (!peer.forwarded || peer.expires<=now)){
                // Drop any late engine replies before the endpoint can be reused.
                for(int i=0;i<64 && recv(peer.fd,b,sizeof b,MSG_DONTWAIT)>=0;++i){}
            }
            if(peer.expires<=now)continue;
            // Browser probes need no engine polling until a game packet arrives.
            if(peer.forwarded)busy=true;
            for(int i=0;peer.forwarded && (ready==-1 || readable) && i<64;++i){
                ssize_t n=recv(peer.fd,b,sizeof(b),MSG_DONTWAIT);
                if(n<0)break;
                if(n<6 || n>1269 || b[0]!=0x57 || b[1]!=4)continue;
                emit(peer.remote,b,n);
                ++peer.replies;
                // Once connected, outbound retries alone cannot keep a departed player listed.
                if(!peer.playing){
                    if(!peer.replied)fprintf(stderr,"[unc-host] first game reply\n");
                    peer.replied=true;
                    if(lobby.phase!=HostPhase::Playing && peer.expires<now+30000)peer.expires=now+30000;
                    if(n>=24 && !memcmp(b+3,"\xff\xff\xff\xff" "connectResponse",19)){
                        peer.playing=true;peer.expires=now+30000;report("Guest connection accepted");
                    }
                }
            }
            if(peer.playing)++connected;
            else if(now>=peer.nextProbe){
                uint8_t probe[12]={'T','6','P','U','N','C','H',2};
                arc4random_buf(probe+8,4);
                memcpy(peer.nonces[peer.probes%16],probe+8,4);
                emit(peer.remote,probe,sizeof(probe));
                peer.nextProbe=now+(++peer.probes<12?100:1000);
            }
        }
        if(lobby.phase==HostPhase::Playing && lobby.players!=connected){
            lobby.players=connected;
            nextListingCheck=now;
        }
        if(listing.serverID()!=loggedId){
            // Why the directory listing came or went: a join request can only reach this host while it is listed.
            fprintf(stderr,"[unc-host] listing id %s -> %s (last directory word %s %llds ago, longest pause between steps %lldms)\n",
                    loggedId.empty()?"-":loggedId.c_str(),listing.serverID().empty()?"-":listing.serverID().c_str(),
                    lastDirWord.empty()?"-":lastDirWord.c_str(),(long long)(lastDirAt?(now-lastDirAt)/1000:-1),(long long)maxGap);
            loggedId=listing.serverID();maxGap=0;
        }
        // Socket readiness drives forwarding. The timer handles probes and heartbeats.
        if(now>=nextListingCheck){
            if(auto hb=listing.frame(lobby,now)){
                emit(directory,hb->data(),hb->size());
                auto info=publicInfo(*hb);
                if(info!=lastInfoLogged){lastInfoLogged=info;fprintf(stderr,"[unc-host] listing:%s\n",info.c_str());}
            }
            nextListingCheck=now+100;
        }
    }
    void stop(){
        if(auto bye=listing.withdraw())for(int i=0;i<2;++i)emit(directory,bye->data(),bye->size());
        for(auto &peer:peers){if(peer.fd>=0)close(peer.fd);endPeer(peer,lastStep,"host stopped");peer=Peer{};}
        if(game>=0)close(game);
        if(external>=0)close(external);
        external=game=-1;
    }
};
}
