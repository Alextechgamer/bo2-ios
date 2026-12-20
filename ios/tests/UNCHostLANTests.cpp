#include "win32_shim.h"
#include "../UNCHostLAN.h"
#include "../UNCJoin.h"
#include "../UNCAddress.h"
#include <arpa/inet.h>
#include <sys/socket.h>
#include <poll.h>
#include <unistd.h>
#include <cassert>
#include <array>
#include <string>
#include <vector>

uint8_t testMemory[65536]{};
extern "C" bool bo2_pluto_active(){return false;}
extern "C" void *pluto_original_send(State *,uint32_t,void *mem){return mem;}
extern "C" void *pluto_original_receive(State *s,uint32_t,void *mem){s->gpr.rax.dword=0;return mem;}
extern "C" void *bo2_unc_send(State *,uint32_t,void *);
extern "C" void *bo2_unc_receive(State *,uint32_t,void *);

struct Bound {
    int fd=socket(AF_INET,SOCK_DGRAM,0);
    sockaddr_in addr{};
    Bound(){
        addr.sin_family=AF_INET;
        addr.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
        assert(!bind(fd,reinterpret_cast<sockaddr*>(&addr),sizeof(addr)));
        socklen_t len=sizeof(addr);
        assert(!getsockname(fd,reinterpret_cast<sockaddr*>(&addr),&len));
        timeval timeout{1,0};
        assert(!setsockopt(fd,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof(timeout)));
    }
    ~Bound(){close(fd);}
    BO2UNCHostPeer peer()const{return {addr.sin_addr.s_addr,ntohs(addr.sin_port)};}
};

int main(){
    Bound host,one,two,stranger;
    BO2UNCHostPeer peers[]={one.peer(),two.peer()};
    assert(!bo2_unc_host_lan_start(host.fd,peers,0));
    assert(bo2_unc_host_lan_start(host.fd,peers,2));
    assert(!bo2_unc_host_crossplay_active());
    assert(bo2_unc_host_lan_active());
    State state{};
    auto receive=[&] {
        state.gpr.rsp.dword=100;
        win32_mem_write32(104,400);win32_mem_write32(108,500);
        win32_mem_write32(508,600);win32_mem_write32(516,256);
        bo2_unc_receive(&state,0,nullptr);
        return state.gpr.rax.dword;
    };
    std::array<unsigned char,6> frame{0x57,4,0x40,'a',0x9e,0xff};
    auto send=[&](Bound &sender){
        assert(sendto(sender.fd,frame.data(),frame.size(),0,reinterpret_cast<sockaddr*>(&host.addr),sizeof(host.addr))==6);
        pollfd readable{host.fd,POLLIN,0};
        assert(poll(&readable,1,1000)==1);
    };
    send(stranger);
    assert(receive()==0);
    for(Bound *client:{&one,&two}){
        send(*client);
        assert(receive()==1 && testMemory[600]=='a' && win32_mem_read32(520)==1);
        state.gpr.rsp.dword=100;
        memcpy(testMemory+104,testMemory+400,20);
        win32_mem_write32(124,900);
        win32_mem_write32(128,37);
        win32_mem_write32(132,0);
        assert(uncIncomingAddress(&state));
        uint8_t ip[4];uint16_t decoded;
        assert(bo2unc::parseNdir(testMemory+900,ip,decoded));
        assert(!memcmp(ip,&client->addr.sin_addr,4) && decoded==client->peer().port);
        win32_mem_write32(124,1000);
        win32_mem_write32(132,2048);
        assert(uncIncomingAddress(&state));
        assert(!memcmp(testMemory+900,testMemory+1000,37));
        assert(!memcmp(testMemory+2048,ip,4) && !memcmp(testMemory+2052,testMemory+404,2));
        assert(testMemory[2054]=='T' && testMemory[2055]=='6');
        win32_mem_write32(132,UINT32_MAX);
        assert(!uncIncomingAddress(&state));
        win32_mem_write32(132,2048);
        win32_mem_write32(128,36);
        assert(!uncIncomingAddress(&state));
        win32_mem_write32(128,37);
        win32_mem_write32(108,stranger.peer().port);
        assert(!uncIncomingAddress(&state));
        assert(win32_mem_read32(400)==client->peer().ip && win32_mem_read32(404)==client->peer().port);
        assert(win32_mem_read32(412)==0 && win32_mem_read32(544)==4);
        state.gpr.rsp.dword=100;
        win32_mem_write32(104,4);win32_mem_write32(108,1);win32_mem_write32(112,600);
        memcpy(testMemory+116,testMemory+400,20);
        bo2_unc_send(&state,0,nullptr);
        assert(state.gpr.rax.dword==1);
        unsigned char response[6]{};
        assert(recv(client->fd,response,6,0)==6 && response[2]==4 && response[3]=='a');
    }
    frame[4]^=1;
    send(one);
    assert(receive()==0);
    bo2_unc_host_lan_stop();
    assert(!bo2_unc_host_lan_active());
    assert(!bo2_unc_host_lan_open("127.0.0.1:0","127.0.0.1:1000"));
    assert(!bo2_unc_host_lan_open("0.0.0.0:4976","127.0.0.1:1000"));
    assert(!bo2_unc_host_lan_open("127.0.0.1:4976","127.0.0.1:1000,"));
    assert(!bo2_unc_host_lan_open("127.0.0.1:4976","192.0.2.1:1000"));
    uint16_t port;
    {Bound spare;port=spare.peer().port;}
    std::string endpoint="127.0.0.1:"+std::to_string(port);
    std::string clients="127.0.0.1:"+std::to_string(one.peer().port)+",127.0.0.1:"+std::to_string(two.peer().port);
    assert(bo2_unc_host_lan_open(endpoint.c_str(),clients.c_str()));
    bo2_unc_host_lan_stop();
    assert(bo2_unc_host_crossplay_start(host.fd,peers,2));
    assert(bo2_unc_host_crossplay_active());
    auto deliver=[&](const std::string &payload){
        std::vector<uint8_t> datagram{0x57,4,0x40};
        datagram.insert(datagram.end(),payload.begin(),payload.end());
        unsigned sum=0;
        for(size_t j=0;j<payload.size();++j){
            unsigned value=uint8_t(payload[j]);
            sum+=((j%2==0 && j+1<payload.size())?value<<8:value);
        }
        while(sum>>16)sum=(sum>>16)+(sum&65535);
        datagram.push_back(uint8_t(~sum));
        datagram.push_back(uint8_t((~sum)>>8));
        assert(sendto(one.fd,datagram.data(),datagram.size(),0,(sockaddr*)&host.addr,sizeof(host.addr))==ssize_t(datagram.size()));
        pollfd available{host.fd,POLLIN,0};
        assert(poll(&available,1,1000)==1);
        return receive();
    };
    std::string join="\xff\xff\xff\xff" "0joinParty";
    join.resize(15+27);
    auto fields=reinterpret_cast<uint8_t*>(&join[15]);
    bo2unc::putLe32(fields,bo2unc::kPartyNetcode);
    bo2unc::putLe32(fields+4,bo2unc::kHostNetFields);
    bo2unc::putLe32(fields+23,bo2unc::kPartyChangelist);
    assert(deliver(join)==1);
    assert(bo2unc::le32(testMemory+600+15+4)==bo2unc::kRetailNetFields);
    assert(bo2unc::le32(testMemory+600+15+23)==bo2unc::kPartyChangelist);
    bo2unc::putLe32(fields+4,123456);
    assert(deliver(join)==0);
    const std::string wireConnect="\xff\xff\xff\xff" "connect \"\\protocol\\2091\\netfieldchk\\71093125\\name\\Local\"";
    const std::string localConnect="\xff\xff\xff\xff" "connect \"\\protocol\\2091\\netfieldchk\\1437611153\\name\\Local\"";
    assert(deliver(wireConnect)==1 && win32_mem_read32(520)==localConnect.size());
    assert(!memcmp(testMemory+600,localConnect.data(),localConnect.size()));
    assert(deliver(localConnect)==1 && win32_mem_read32(520)==localConnect.size());
    const std::string localInfo="\xff\xff\xff\xff" "infoResponse\n\\protocol\\2091\\netfieldchk\\1437611153\\hostname\\Local";
    const std::string wireInfo="\xff\xff\xff\xff" "infoResponse\n\\protocol\\2091\\netfieldchk\\71093125\\hostname\\Local";
    memcpy(testMemory+600,localInfo.data(),localInfo.size());
    state.gpr.rsp.dword=100;
    win32_mem_write32(104,4);win32_mem_write32(108,uint32_t(localInfo.size()));win32_mem_write32(112,600);
    memcpy(testMemory+116,testMemory+400,20);
    bo2_unc_send(&state,0,nullptr);
    unsigned char wire[256]{};
    assert(recv(one.fd,wire,sizeof(wire),0)==ssize_t(wireInfo.size()+5));
    assert(!memcmp(wire+3,wireInfo.data(),wireInfo.size()));
    bo2_unc_host_lan_stop();
}
