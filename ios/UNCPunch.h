#pragma once
#include <arpa/inet.h>
#include <poll.h>
#include <sys/socket.h>
#include <chrono>
#include <cstring>
#include <cstdlib>
#include <algorithm>
#include <optional>

namespace bo2unc {
// Open the selected peer's NAT mapping using the same socket handed to the game.
// The directory deadline and cancellation remain authoritative; old/open hosts
// may omit this acknowledgement, so lack of an ack does not grant or deny entry.
template<class Cancelled>
bool punch(int fd,const sockaddr_in &peer,std::chrono::steady_clock::time_point deadline,Cancelled cancelled,
           std::optional<double> &rttMs) {
    using Clock=std::chrono::steady_clock;
    unsigned char request[12]={'T','6','P','U','N','C','H',2};
    arc4random_buf(request+8,4);
    auto start=Clock::now(),end=std::min(deadline,start+std::chrono::milliseconds(1200)),next=start;
    unsigned attempts=0;
    Clock::time_point firstSent;
    rttMs.reset();
    while(!cancelled() && Clock::now()<end) {
        auto now=Clock::now();
        if(now>=next && attempts<12) {
            if(attempts==0)firstSent=now;
            if(sendto(fd,request,sizeof request,0,reinterpret_cast<const sockaddr*>(&peer),sizeof peer)!=ssize_t(sizeof request))return false;
            ++attempts;next=Clock::now()+std::chrono::milliseconds(100);
        }
        auto wake=attempts<12?std::min(next,end):end;
        auto remaining=std::chrono::duration_cast<std::chrono::milliseconds>(wake-Clock::now()).count();
        if(remaining<=0)remaining=1;
        pollfd pending{fd,POLLIN,0};
        if(poll(&pending,1,int(remaining))<=0)continue;
        unsigned char bytes[13];sockaddr_in from{};socklen_t length=sizeof from;
        ssize_t size=recvfrom(fd,bytes,sizeof bytes,MSG_DONTWAIT,reinterpret_cast<sockaddr*>(&from),&length);
        if(cancelled())return false;
        if(size!=12 || from.sin_family!=AF_INET || from.sin_addr.s_addr!=peer.sin_addr.s_addr || from.sin_port!=peer.sin_port)continue;
        if(!memcmp(bytes,"T6PACK!\2",8) && !memcmp(bytes+8,request+8,4)) {
            // Retries repeat the nonce. An ACK can only be timed unambiguously before the first retry.
            if(attempts==1)rttMs=std::chrono::duration<double,std::milli>(Clock::now()-firstSent).count();
            return true;
        }
        if(!memcmp(bytes,"T6PUNCH\2",8)) {
            memcpy(bytes,"T6PACK!\2",8);
            sendto(fd,bytes,12,0,reinterpret_cast<const sockaddr*>(&peer),sizeof peer);
        }
    }
    return false;
}
}
