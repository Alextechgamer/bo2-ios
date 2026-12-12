#include "../UNCMatchHost.h"
#include <cassert>
#include <poll.h>
using namespace bo2unc;
static int guest;
static sockaddr_in client;
static bool attach(int fd,const BO2UNCHostPeer *peers,size_t count){
    assert(count==17);
    guest=dup(fd);
    client.sin_family=AF_INET;
    client.sin_addr.s_addr=peers[0].ip;client.sin_port=htons(peers[0].port);
    return guest>=0;
}
struct TestSocket {
    int fd=socket(AF_INET,SOCK_DGRAM,0);
    sockaddr_in addr{},host{};
    TestSocket(){
        addr.sin_family=AF_INET;addr.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
        assert(bind(fd,(sockaddr*)&addr,sizeof(addr))==0);
        socklen_t n=sizeof(addr);
        assert(!getsockname(fd,(sockaddr*)&addr,&n));
    }
    ~TestSocket(){close(fd);}
    std::string read(){
        pollfd p{fd,POLLIN,0};assert(poll(&p,1,500)==1);
        char b[1400];socklen_t n=sizeof(host);
        auto size=recvfrom(fd,b,sizeof(b),0,(sockaddr*)&host,&n);
        assert(size>0);return {b,size_t(size)};
    }
    void write(const std::string &s){
        assert(sendto(fd,s.data(),s.size(),0,(sockaddr*)&host,sizeof(host))==ssize_t(s.size()));
    }
};
int main(){
    TestSocket directory,peer,stranger;
    HostLobby lobby{"Test","mp_raid","tdm","mp","","0123456789abcdef",""};
    lobby.players=1;lobby.capacity=18;lobby.protocol=2091;lobby.checksum=1437611153;
    MatchHost host;
    // A loopback send can complete before the receiver's queue is readable.
    auto pump=[&](int64_t now){
        for(int i=0;i<10;++i){usleep(1000);host.step(now);}
    };
    lobby.phase=HostPhase::Playing;
    assert(!host.open(directory.addr,lobby,attach));
    lobby.phase=HostPhase::Waiting;
    assert(host.open(directory.addr,lobby,attach));
    host.step(0);
    auto hb=directory.read();
    assert(hb.find("T6IX1 hb - 1\n")==0 && hb.find("\\state\\lobby\\phase\\wait")!=hb.npos);
    peer.host=stranger.host=directory.host;
    directory.write("T6IX1 cookie cookie01");
    pump(50);
    assert(directory.read().find("T6IX1 hb cookie01 2\n")==0);
    directory.write("T6IX1 ok ABC123 10");
    pump(100);
    assert(host.id()=="ABC123");
    const std::string punch="T6IX1 punch 0 "+std::to_string(ntohs(peer.addr.sin_port));
    stranger.write(punch+" cookie01");
    directory.write(punch+" wrong");
    pump(110);
    pollfd pending{peer.fd,POLLIN,0};assert(poll(&pending,1,10)==0);
    directory.write(punch+" cookie01");
    pump(120);
    assert(peer.read().substr(0,8)=="T6PUNCH\2");
    peer.write("T6PUNCH\2ABCD");
    pump(150);
    assert(peer.read()=="T6PACK!\2ABCD");
    const std::string frame("\x57\x04\x40" "a\x9e\xff",6);
    stranger.write(frame);pump(160);
    char b[128];assert(recv(guest,b,sizeof(b),MSG_DONTWAIT)<0);
    peer.write(frame);pump(170);
    assert(recv(guest,b,sizeof(b),MSG_DONTWAIT)==6 && !memcmp(b,frame.data(),6));
    std::string answer="\x57\x04\x04\xff\xff\xff\xff" "connectResponseXX";
    assert(sendto(guest,answer.data(),answer.size(),0,(sockaddr*)&client,sizeof(client))==ssize_t(answer.size()));
    pump(200);
    assert(peer.read()==answer);
    // A transport handshake does not count as a party member.
    pump(1200);
    assert(poll(&pending,1,10)==0);
    host.roster("mp_raid","tdm",2,HostPhase::Starting);
    pump(1300);
    auto starting=directory.read();
    assert(starting.find("\\state\\lobby\\phase\\start")!=starting.npos);
    host.roster("mp_raid","tdm",1,HostPhase::Waiting);
    pump(2350);
    assert(directory.read().find("\\players\\1\\max\\18")!=std::string::npos);
    host.roster("mp_raid","tdm",2,HostPhase::Playing);
    pump(3500);
    assert(directory.read().find("\\players\\2\\max\\18")!=std::string::npos);
    host.stop();
    assert(directory.read()=="T6IX1 bye cookie01" && directory.read()=="T6IX1 bye cookie01");
    close(guest);
}
