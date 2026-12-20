// Tests for the \laddr\ listing key and the same-router route rule. Build: clang++ -std=c++17 -Wall -Wextra -Werror -Iios ios/tests/UNCLanTests.cpp ios/UNCProtocol.cpp
#include "../UNCMatchHost.h"
#include <cassert>
#include <poll.h>
using namespace bo2unc;
#define CHECK(x) do{ if(!(x)){fprintf(stderr,"FAILED line %d: %s\n",__LINE__,#x);exit(1);} }while(0)
static bool attach(int fd,const BO2UNCHostPeer *,size_t){return fd>=0;}
static uint32_t ip(unsigned a,unsigned b,unsigned c,unsigned d){return (a<<24)|(b<<16)|(c<<8)|d;}
static HostLobby lobby(){
    HostLobby l;l.name="T";l.map="mp_la";l.gametype="tdm";l.mode="mp";l.installID="0123456789abcdef";
    l.players=1;l.capacity=18;l.protocol=2091;l.checksum=71093125;return l;
}
int main(){
    // the key's value: private IPv4 and a port, nothing else
    CHECK(lanAddressValid("192.168.0.2:63710"));CHECK(lanAddressValid("10.0.0.5:1"));CHECK(lanAddressValid("172.16.0.1:65535"));CHECK(lanAddressValid("172.31.255.254:4976"));
    CHECK(!lanAddressValid("172.15.0.1:4976"));CHECK(!lanAddressValid("172.32.0.1:4976"));
    CHECK(!lanAddressValid("100.64.1.2:4976"));        // carrier-shared
    CHECK(!lanAddressValid("203.0.113.9:4976"));    // public
    CHECK(!lanAddressValid("127.0.0.1:4976"));CHECK(!lanAddressValid("169.254.1.1:4976"));
    CHECK(!lanAddressValid("192.168.1.1"));CHECK(!lanAddressValid("192.168.1.1:"));CHECK(!lanAddressValid("192.168.1.1:0"));CHECK(!lanAddressValid("192.168.1.1:65536"));
    CHECK(!lanAddressValid("192.168.1:80"));CHECK(!lanAddressValid("192.168.1.1.1:80"));CHECK(!lanAddressValid("192.168.1.256:80"));CHECK(!lanAddressValid(""));
    CHECK(!lanAddressValid("192.168.1.1:80\\showip\\1"));CHECK(!lanAddressValid(" 192.168.1.1:80"));CHECK(!lanAddressValid("192.168.001.1:80x"));
    // the listing: laddr is listed when valid, an invalid value makes the whole info refuse (never a half-formed row)
    HostLobby l=lobby();
    auto plain=hostInfo(l);CHECK(plain && plain->find("laddr")==std::string::npos);
    l.laddr="192.168.0.2:63710";
    auto with=hostInfo(l);CHECK(with && with->find("\\laddr\\192.168.0.2:63710")!=std::string::npos && with->find("\\showip\\0")!=std::string::npos);
    l.laddr="8.8.8.8:80";CHECK(!hostInfo(l));
    l.laddr="192.168.1.1:80\\hostname\\x";CHECK(!hostInfo(l));
    // the same-router rule: only a private source, only an unanswered direct route to a public address
    const uint32_t lan=ip(192,168,0,2),pub=ip(198,51,100,7);
    CHECK(lanRebindAllowed(lan,pub,false,false,false,false,true));
    CHECK(lanRebindAllowed(ip(10,1,2,3),pub,false,false,false,false,true));
    CHECK(!lanRebindAllowed(pub,pub,false,false,false,false,true));                 // a public source is an ordinary stray
    CHECK(!lanRebindAllowed(ip(100,64,1,1),pub,false,false,false,false,true));      // carrier-shared is not a LAN
    CHECK(!lanRebindAllowed(ip(127,0,0,1),pub,false,false,false,false,true));
    CHECK(!lanRebindAllowed(lan,pub,true,false,false,false,true));                  // a relay route never moves
    CHECK(!lanRebindAllowed(lan,pub,false,true,false,false,true));                  // already heard: its guest is somewhere else
    CHECK(!lanRebindAllowed(lan,pub,false,false,true,false,true));
    CHECK(!lanRebindAllowed(lan,pub,false,false,false,true,true));                  // a player is never moved
    CHECK(!lanRebindAllowed(lan,pub,false,false,false,false,false));                // expired
    CHECK(!lanRebindAllowed(lan,ip(192,168,0,3),false,false,false,false,true));   // already a LAN route
    CHECK(!lanRebindAllowed(lan,0,false,false,false,false,true));                   // free slot
    // a host whose way out is loopback (this test) has no LAN address: no laddr in its first heartbeat
    int dir=socket(AF_INET,SOCK_DGRAM,0);sockaddr_in da{};da.sin_family=AF_INET;da.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
    CHECK(!bind(dir,(sockaddr*)&da,sizeof(da)));socklen_t n=sizeof(da);CHECK(!getsockname(dir,(sockaddr*)&da,&n));
    MatchHost host;CHECK(host.open(da,lobby(),attach));
    host.step(1000);
    pollfd p{dir,POLLIN,0};CHECK(poll(&p,1,500)==1);
    char buf[1500];ssize_t got=recv(dir,buf,sizeof(buf),0);CHECK(got>0);
    std::string frame(buf,size_t(got));
    CHECK(frame.compare(0,9,"T6IX1 hb ")==0 && frame.find("laddr")==std::string::npos && frame.find("\\showip\\0")!=std::string::npos);
    host.stop();close(dir);
    puts("UNCLanTests PASS");
    return 0;
}
