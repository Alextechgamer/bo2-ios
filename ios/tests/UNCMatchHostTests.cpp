#include "../UNCMatchHost.h"
#include "../UNCJoin.h"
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
    HostLobby lobby{"Alex's Lobby","mp_raid","tdm","mp","","0123456789abcdef",""};
    lobby.players=1;lobby.capacity=18;lobby.protocol=kPartyNetcode;lobby.checksum=kHostNetFields;
    assert(hostNameValid(std::string(31,'A')) && !hostNameValid(std::string(32,'A')));
    for(auto bad:{"", "line\nbreak", "delim\\map", "quoted\"", "end;", "\xc3\xa9"})
        assert(!hostNameValid(bad));
    assert(!hostNameValid(std::string("name\0rest",9)));
    assert(hostInfo(lobby)->find("\\pin\\")==std::string::npos);
    lobby.pin="01x3";
    assert(!hostInfo(lobby));
    lobby.pin="0123";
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
    assert(hb.find("\\hostname\\Alex's Lobby\\")!=hb.npos && hb.find("\\pin\\0123")!=hb.npos);
    assert(hb.find("\\protocol\\2091\\netfieldchk\\71093125\\")!=hb.npos);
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
    // A server browser's ping through an admitted route is answered with the same token (letters and digits as the relay sends
    // them, up to 23 characters); a stranger, a longer token and a malformed one get nothing.
    auto answers=[&](TestSocket &who){
        int count=0;pollfd q{who.fd,POLLIN,0};
        while(poll(&q,1,30)>0){char t[64];if(recv(who.fd,t,sizeof t,0)<=0)break;++count;}
        return count;
    };
    peer.write("T6IX1 ping a1B2c3D4e5F6g7H8i9");pump(300);
    assert(peer.read()=="T6IX1 pong a1B2c3D4e5F6g7H8i9");
    peer.write("T6IX1 ping abcdefghijklmnopqrstuvw");pump(301);
    assert(peer.read()=="T6IX1 pong abcdefghijklmnopqrstuvw");
    peer.write("T6IX1 ping abcdefghijklmnopqrstuvwx");pump(302);
    peer.write("T6IX1 ping bad token");pump(303);
    peer.write("T6IX1 ping ");pump(304);
    stranger.write("T6IX1 ping a1B2c3D4e5F6g7H8i9");pump(305);
    assert(answers(peer)==0 && answers(stranger)==0);
    // At most 50 answers a second; the budget comes back in the next second.
    for(int i=0;i<60;++i)peer.write("T6IX1 ping p"+std::to_string(i));
    pump(306);
    assert(answers(peer)==48);   // two of this second's 50 went out above
    peer.write("T6IX1 ping again");pump(1100);
    assert(peer.read()=="T6IX1 pong again");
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
    // A second guest gets an independent route. Neither guest can receive the other's reply.
    TestSocket second;
    second.host=directory.host;
    directory.write("T6IX1 punch 0 "+std::to_string(ntohs(second.addr.sin_port))+" cookie01");
    pump(3600);
    assert(std::string(host.takeNotice())=="Guest connecting via relay");
    assert(second.read().substr(0,8)=="T6PUNCH\2");
    second.write(frame);
    pump(3610);
    sockaddr_in secondClient{};
    socklen_t addressSize=sizeof(secondClient);
    assert(recvfrom(guest,b,sizeof(b),MSG_DONTWAIT,(sockaddr*)&secondClient,&addressSize)==6);
    assert(secondClient.sin_port!=client.sin_port);
    auto replyTo=[&](const sockaddr_in &target,const std::string &message){
        assert(sendto(guest,message.data(),message.size(),0,(const sockaddr*)&target,sizeof(target))==ssize_t(message.size()));
    };
    replyTo(secondClient,answer);
    pump(3620);
    assert(std::string(host.takeNotice())=="Guest connection accepted" && !host.takeNotice());
    assert(second.read()==answer && poll(&pending,1,10)==0);
    pump(4700);
    assert(directory.read().find("\\players\\3\\max\\18\\state\\match")!=std::string::npos);
    // The host retries to the first guest while only the second guest is still sending.
    directory.write("T6IX1 ok ABC123 10");
    second.write(frame);
    replyTo(client,frame);
    pump(24000);
    assert(peer.read()==frame);
    assert(recv(guest,b,sizeof(b),MSG_DONTWAIT)==6);
    assert(directory.read().find("\\players\\3\\max\\18")!=std::string::npos);
    pump(30500);
    assert(directory.read().find("\\players\\2\\max\\18")!=std::string::npos);
    peer.write(frame);
    pump(30600);
    assert(recv(guest,b,sizeof(b),MSG_DONTWAIT)<0);
    directory.write(punch+" cookie01");
    pump(30700);
    assert(peer.read().substr(0,8)=="T6PUNCH\2");
    peer.write(frame);
    pump(30710);
    assert(recv(guest,b,sizeof(b),MSG_DONTWAIT)==6);
    replyTo(client,answer);
    pump(30720);
    assert(peer.read()==answer);
    pump(31800);
    assert(directory.read().find("\\players\\3\\max\\18")!=std::string::npos);
    host.roster("mp_raid","tdm",1,HostPhase::Waiting);
    pump(33000);
    assert(directory.read().find("\\players\\1\\max\\18\\state\\lobby")!=std::string::npos);
    directory.write("T6IX1 ok ABC123 60");
    pump(34000);
    host.roster("mp_raid","tdm",1,HostPhase::Playing);
    pump(64000);
    assert(!host.hasRoutes());
    directory.write(punch+" cookie01");
    pump(65000);
    assert(!host.hasRoutes() && host.takeNotice());
    directory.write(punch+" cookie01");
    pump(84000);
    assert(std::string(host.takeNotice())=="Guest retrying connection");
    pump(86000);
    assert(!host.hasRoutes() && !host.takeNotice());
    pump(105000);
    assert(!host.hasRoutes() && std::string(host.takeNotice()).find("No guest traffic")==0);
    pollfd heartbeats{directory.fd,POLLIN,0};
    while(poll(&heartbeats,1,5)>0)directory.read();
    // A party member makes a round trip, then goes quiet for a 55 s map load.
    directory.write("T6IX1 ok ABC123 10");
    host.roster("mp_raid","tdm",2,HostPhase::Waiting);
    directory.write(punch+" cookie01");
    pump(106000);
    assert(directory.read().find("\\phase\\wait")!=std::string::npos);
    peer.write(frame);pump(106100);
    assert(recv(guest,b,sizeof b,MSG_DONTWAIT)==6);
    replyTo(client,frame);pump(106200);
    host.roster("mp_raid","tdm",2,HostPhase::Starting);
    pump(107200);
    assert(directory.read().find("\\phase\\start")!=std::string::npos);
    for(int t=117200;t<=157200;t+=10000){
        directory.write("T6IX1 ok ABC123 10");
        pump(t);
        assert(host.hasRoutes() && directory.read().find("\\phase\\start")!=std::string::npos);
    }
    host.roster("mp_raid","tdm",2,HostPhase::Playing);pump(162200);
    assert(directory.read().find("\\state\\match")!=std::string::npos);
    peer.write(frame);pump(162300);
    assert(recv(guest,b,sizeof b,MSG_DONTWAIT)==6);
    replyTo(client,answer);pump(163400);
    assert(directory.read().find("\\players\\2\\max\\18\\state\\match")!=std::string::npos);
    host.stop();
    assert(directory.read()=="T6IX1 bye cookie01" && directory.read()=="T6IX1 bye cookie01");
    close(guest);
}
