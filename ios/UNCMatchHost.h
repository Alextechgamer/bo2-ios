#pragma once
#include "UNCHost.h"
#include "UNCHostLAN.h"
#include <arpa/inet.h>
#include <unistd.h>
#include <array>
#include <cstring>
#include <cstdlib>

namespace bo2unc {
// Each admitted internet endpoint gets a separate, connected loopback socket.
// The engine's LAN transport never has a wildcard peer or a public listener.
class MatchHost {
    struct Peer {
        int fd=-1;
        sockaddr_in remote{};
        int64_t expires=0,nextProbe=0;
        unsigned probes=0;
        bool playing=false;
    };
    std::array<Peer,17> peers{};
    int external=-1, game=-1;
    sockaddr_in directory{},local{};
    HostListing listing;
    HostLobby lobby;
    bool refused=false;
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
            if(p.ec!=std::errc{} || p.ptr!=end || !port || port>65535)return;
            dest.sin_port=htons(port);
            if(f[1]=="0")dest.sin_addr=directory.sin_addr;
            else {
                if(inet_pton(AF_INET,f[1].c_str(),&dest.sin_addr)!=1)return;
                uint32_t a=ntohl(dest.sin_addr.s_addr);
                if(!(a>>24) || a>>24==127 || a>>24==10 || a>>20==0xac1 || a>>16==0xc0a8 ||
                   a>>16==0xa9fe || a>>22==0x191 || a>>24>=224)return;
            }
            if(same(dest,directory))return;
            Peer *slot=nullptr;
            for(auto &peer:peers){
                if(peer.expires>now && same(dest,peer.remote))return;
                if(!slot && peer.expires<=now)slot=&peer;
            }
            if(!slot)return;
            // Discard replies to the previous occupant before reusing its port.
            char discard[1400];
            while(recv(slot->fd,discard,sizeof(discard),MSG_DONTWAIT)>0){}
            *slot=Peer{slot->fd,dest,now+20000,now};
            return;
        }
        listing.reply(packet,now);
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
           settings.mode!="mp" || settings.phase!=HostPhase::Waiting ||
           settings.capacity!=peers.size()+1 || !hostInfo(settings))return false;
        directory=index;lobby=settings;refused=false;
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
        close(game);game=-1; // runtime duplicated the socket
        return true;
    }
    void roster(const std::string &map,const std::string &mode,unsigned count,HostPhase phase){
        if(!count || count>lobby.capacity || !hostToken(map,63) || map.rfind("mp_",0)!=0 ||
           !hostToken(mode,31) || mode=="k9" || mode=="K9")return;
        lobby.map=map;lobby.gametype=mode;lobby.players=count;lobby.phase=phase;
    }
    const std::string &id()const{return listing.serverID();}
    bool rejected()const{return refused || listing.closed();}
    void step(int64_t now){
        if(external<0 || listing.closed())return;
        uint8_t b[1401];
        for(unsigned i=0;i<96;++i){
            sockaddr_in from{};socklen_t len=sizeof(from);
            ssize_t n=recvfrom(external,b,sizeof(b),MSG_DONTWAIT,(sockaddr*)&from,&len);
            if(n<0)break;
            if(same(from,directory)){
                if(auto pkt=decode(std::string((char*)b,n)))control(*pkt,now);
                if(listing.closed())return;
                continue;
            }
            for(auto &peer:peers)if(peer.expires>now && same(peer.remote,from)){
                if(n==12 && !memcmp(b,"T6PUNCH\2",8)){
                    memcpy(b,"T6PACK!\2",8);emit(from,b,12);
                }else if(n>=6 && n<=1269 && b[0]==0x57 && b[1]==4 && (b[2]>>4)<=5 && (b[2]&15)<=5){
                    // The runtime checks the full checksum before the engine sees it.
                    send(peer.fd,b,n,MSG_DONTWAIT);
                }
                break;
            }
        }
        unsigned connected=1;
        for(auto &peer:peers)if(peer.expires>now){
            for(int i=0;i<64;++i){
                ssize_t n=recv(peer.fd,b,sizeof(b),MSG_DONTWAIT);
                if(n<0)break;
                if(n<6 || n>1269 || b[0]!=0x57 || b[1]!=4)continue;
                emit(peer.remote,b,n);
                if(n>=22 && !memcmp(b+3,"\xff\xff\xff\xff" "connectResponse",19))peer.playing=true;
                peer.expires=now+30000;
            }
            if(peer.playing)++connected;
            else if(now>=peer.nextProbe){
                uint8_t probe[12]={'T','6','P','U','N','C','H',2};
                arc4random_buf(probe+8,4);
                emit(peer.remote,probe,sizeof(probe));
                peer.nextProbe=now+(++peer.probes<12?100:1000);
            }
        }
        if(lobby.phase==HostPhase::Playing)lobby.players=connected;
        if(auto hb=listing.frame(lobby,now))emit(directory,hb->data(),hb->size());
    }
    void stop(){
        if(auto bye=listing.withdraw())for(int i=0;i<2;++i)emit(directory,bye->data(),bye->size());
        for(auto &peer:peers){if(peer.fd>=0)close(peer.fd);peer=Peer{};}
        if(game>=0)close(game);
        if(external>=0)close(external);
        external=game=-1;
    }
};
}
