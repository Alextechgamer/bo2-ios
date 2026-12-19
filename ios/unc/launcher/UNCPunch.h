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
// What one punch() run heard, for the phone log. Counts and times only: no address, no port, no nonce.
struct PunchStats {
    unsigned sent=0;                  // probes sent
    unsigned fromPeer=0;              // datagrams from the peer's exact address and port, of any kind
    unsigned peerPunches=0;           //   of those: the peer's own punch (v1 or v2), i.e. its way to us is open
    unsigned peerOther=0;             //   of those: anything else except a punch (game data, a stale acknowledgement)
    unsigned sameAddressOtherPort=0;  // from the peer's address but another port: how a symmetric NAT shows itself
    unsigned otherAddress=0;          // from another address altogether
    int portDelta=0;                  // the first such other port minus the peer's port (0 = none seen)
    int firstPeerMs=-1;               // first probe to the first datagram from the peer, -1 = none
    int ackMs=-1;                     // first probe to the acknowledgement of our probe, -1 = none
    int windowMs=0;                   // how long punch() ran
};
// Open the selected peer's NAT mapping using the same socket handed to the game.
// The directory deadline and cancellation remain authoritative; old/open hosts
// may omit this acknowledgement, so lack of an ack does not grant or deny entry.
template<class Cancelled>
bool punch(int fd,const sockaddr_in &peer,std::chrono::steady_clock::time_point deadline,Cancelled cancelled,
           std::optional<double> &rttMs,PunchStats *stats=nullptr) {
    using Clock=std::chrono::steady_clock;
    unsigned char request[12]={'T','6','P','U','N','C','H',2};
    arc4random_buf(request+8,4);
    auto start=Clock::now(),end=std::min(deadline,start+std::chrono::milliseconds(1200)),next=start;
    unsigned attempts=0;
    Clock::time_point firstSent;
    rttMs.reset();
    if(stats)*stats=PunchStats{};
    struct Finish {PunchStats *s;Clock::time_point from;~Finish(){
        if(s)s->windowMs=int(std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now()-from).count());}} finish{stats,start};
    auto sinceFirst=[&]{return int(std::chrono::duration_cast<std::chrono::milliseconds>(Clock::now()-firstSent).count());};
    while(!cancelled() && Clock::now()<end) {
        auto now=Clock::now();
        if(now>=next && attempts<12) {
            if(attempts==0)firstSent=now;
            if(sendto(fd,request,sizeof request,0,reinterpret_cast<const sockaddr*>(&peer),sizeof peer)!=ssize_t(sizeof request))return false;
            ++attempts;next=Clock::now()+std::chrono::milliseconds(100);
            if(stats)stats->sent=attempts;
        }
        auto wake=attempts<12?std::min(next,end):end;
        auto remaining=std::chrono::duration_cast<std::chrono::milliseconds>(wake-Clock::now()).count();
        if(remaining<=0)remaining=1;
        pollfd pending{fd,POLLIN,0};
        if(poll(&pending,1,int(remaining))<=0)continue;
        unsigned char bytes[13];sockaddr_in from{};socklen_t length=sizeof from;
        ssize_t size=recvfrom(fd,bytes,sizeof bytes,MSG_DONTWAIT,reinterpret_cast<sockaddr*>(&from),&length);
        if(cancelled())return false;
        const bool sameAddress=size>0 && from.sin_family==AF_INET && from.sin_addr.s_addr==peer.sin_addr.s_addr;
        const bool exact=sameAddress && from.sin_port==peer.sin_port;
        if(stats && size>0) {
            const bool punchV2=size==12 && !memcmp(bytes,"T6PUNCH\2",8),punchV1=size==8 && !memcmp(bytes,"T6PUNCH\1",8);
            if(exact) {
                ++stats->fromPeer;
                if(stats->firstPeerMs<0)stats->firstPeerMs=sinceFirst();
                if(punchV1 || punchV2)++stats->peerPunches;
                else if(!(size==12 && !memcmp(bytes,"T6PACK!\2",8) && !memcmp(bytes+8,request+8,4)))++stats->peerOther;
            } else if(sameAddress) {
                if(!stats->sameAddressOtherPort++)
                    stats->portDelta=int(ntohs(from.sin_port))-int(ntohs(peer.sin_port));
            } else if(from.sin_family==AF_INET)++stats->otherAddress;
        }
        if(size!=12 || !exact)continue;
        if(!memcmp(bytes,"T6PACK!\2",8) && !memcmp(bytes+8,request+8,4)) {
            // Retries repeat the nonce. An ACK can only be timed unambiguously before the first retry.
            if(attempts==1)rttMs=std::chrono::duration<double,std::milli>(Clock::now()-firstSent).count();
            if(stats)stats->ackMs=sinceFirst();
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
