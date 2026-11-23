#include "UNCPunch.h"
#include <unistd.h>
#include <cassert>
#include <thread>
#include <cstdio>
int main() {
    int server=socket(AF_INET,SOCK_DGRAM,0),client=socket(AF_INET,SOCK_DGRAM,0);
    sockaddr_in peer{};peer.sin_family=AF_INET;peer.sin_addr.s_addr=htonl(INADDR_LOOPBACK);
    assert(!bind(server,reinterpret_cast<sockaddr*>(&peer),sizeof peer));
    socklen_t length=sizeof peer;assert(!getsockname(server,reinterpret_cast<sockaddr*>(&peer),&length));
    timeval timeout{2,0};setsockopt(server,SOL_SOCKET,SO_RCVTIMEO,&timeout,sizeof timeout);
    std::thread responder([&]{
        unsigned char packet[32];sockaddr_in from{};socklen_t n=sizeof from;
        assert(recvfrom(server,packet,sizeof packet,0,reinterpret_cast<sockaddr*>(&from),&n)==12);
        assert(!memcmp(packet,"T6PUNCH\2",8));
        unsigned char nonce[4];memcpy(nonce,packet+8,4);
        memcpy(packet,"T6PACK!\2",8);packet[8]^=1;
        for(int i=0;i<20;++i)sendto(server,packet,12,0,reinterpret_cast<sockaddr*>(&from),n);
        std::this_thread::sleep_for(std::chrono::milliseconds(150));
        assert(recvfrom(server,packet,sizeof packet,0,reinterpret_cast<sockaddr*>(&from),&n)==12);
        assert(!memcmp(packet,"T6PUNCH\2",8)); // wrong nonce did not finish the handshake
        assert(!memcmp(packet+8,nonce,4));
        memcpy(packet,"T6PACK!\2",8);sendto(server,packet,12,0,reinterpret_cast<sockaddr*>(&from),n);
    });
    using Clock=std::chrono::steady_clock;
    std::optional<double> rttMs;
    assert(bo2unc::punch(client,peer,Clock::now()+std::chrono::seconds(2),[]{return false;},rttMs));
    assert(!rttMs);
    responder.join();
    std::thread firstReply([&]{
        unsigned char packet[12];sockaddr_in from{};socklen_t n=sizeof from;
        assert(recvfrom(server,packet,sizeof packet,0,reinterpret_cast<sockaddr*>(&from),&n)==12);
        std::this_thread::sleep_for(std::chrono::milliseconds(5));
        memcpy(packet,"T6PACK!\2",8);sendto(server,packet,12,0,reinterpret_cast<sockaddr*>(&from),n);
    });
    assert(bo2unc::punch(client,peer,Clock::now()+std::chrono::seconds(2),[]{return false;},rttMs));
    assert(rttMs && *rttMs>=5);
    firstReply.join();
    assert(!bo2unc::punch(client,peer,Clock::now()+std::chrono::seconds(2),[]{return true;},rttMs));
    assert(!rttMs);
    auto start=Clock::now();
    assert(!bo2unc::punch(client,peer,start+std::chrono::milliseconds(35),[]{return false;},rttMs));
    assert(!rttMs);
    assert(Clock::now()-start<std::chrono::milliseconds(250));
    close(client);close(server);puts("UNC NAT nonce, cancellation and deadline: PASS");
}
