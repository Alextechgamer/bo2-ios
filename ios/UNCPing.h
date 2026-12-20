// In-match latency measurement for a UNC route. Header only, standard C++ only (host-testable, like UNCRelay.h).
//
// The scoreboard ping is what the server sees, which mixes the network path with how late this client reads and
// answers. This separates them. All times are microseconds on one wall clock (the kernel's receive timestamp uses it):
//   rtt     a T6PUNCH probe to the peer and the kernel arrival time of its T6PACK: the network path alone
//   queue   kernel arrival of a host datagram until the game read it: time spent waiting in the socket
//   turn    a host datagram being read until the next datagram the game sent: the client's answer time
//   pollgap the longest pause between two reads by the game
//   hostgap the longest pause between two host datagrams arriving: an interrupted connection shows here
// One line is produced per window.
#pragma once
#include <algorithm>
#include <cstdint>
#include <cstdio>
namespace bo2unc {
class PingStats {
public:
    int64_t windowUs=5000000;
    void reset() {*this=PingStats();}
    // True when a probe is due: the caller sends T6PUNCH with nonce().
    bool probeDue(int64_t now) {
        if(probeSent_ && now-probeSent_<windowUs)return false;
        probeSent_=now;probeOpen_=true;++nonce_;++probes_;return true;
    }
    uint32_t nonce() const {return nonce_;}
    // A T6PACK arrived. Only the answer to the newest probe is timed.
    void probeReply(uint32_t nonce,int64_t arrival) {
        if(!probeOpen_ || nonce!=nonce_)return;
        probeOpen_=false;rttUs_=std::max<int64_t>(0,arrival-probeSent_);++replies_;
    }
    // The game asked for a datagram.
    void poll(int64_t now) {
        if(lastPoll_)pollGap_=std::max(pollGap_,now-lastPoll_);
        lastPoll_=now;
    }
    // A host datagram was handed to the game.
    void received(int64_t arrival,int64_t now) {
        const int64_t queue=std::max<int64_t>(0,now-arrival);
        ++received_;queueSum_+=queue;queueMax_=std::max(queueMax_,queue);
        if(lastArrival_)hostGap_=std::max(hostGap_,arrival-lastArrival_);
        lastArrival_=arrival;
        if(!unanswered_)unanswered_=now;
    }
    // The game sent a datagram.
    void sent(int64_t now) {
        ++sent_;
        if(!unanswered_)return;
        const int64_t turn=std::max<int64_t>(0,now-unanswered_);
        ++turns_;turnSum_+=turn;turnMax_=std::max(turnMax_,turn);unanswered_=0;
    }
    // Writes the window's line and starts the next window. False until a window has passed.
    bool report(int64_t now,char *out,size_t size) {
        if(!windowStart_){windowStart_=now;return false;}
        if(now-windowStart_<windowUs)return false;
        char rtt[32];
        if(replies_)snprintf(rtt,sizeof rtt,"%.1f",rttUs_/1000.);
        else snprintf(rtt,sizeof rtt,"none");
        snprintf(out,size,"[unc-ping] rtt=%s probes=%u/%u queue avg=%.1f max=%.1f turn avg=%.1f max=%.1f "
            "pollgap=%.1f hostgap=%.1f recv=%u sent=%u window=%.1fs",
            rtt,replies_,probes_,received_?queueSum_/1000./received_:0.,queueMax_/1000.,
            turns_?turnSum_/1000./turns_:0.,turnMax_/1000.,pollGap_/1000.,hostGap_/1000.,
            received_,sent_,(now-windowStart_)/1000000.);
        windowStart_=now;
        received_=sent_=turns_=replies_=probes_=0;
        queueSum_=queueMax_=turnSum_=turnMax_=pollGap_=hostGap_=0;
        return true;
    }
private:
    int64_t probeSent_=0,rttUs_=0,lastPoll_=0,lastArrival_=0,unanswered_=0,windowStart_=0;
    int64_t queueSum_=0,queueMax_=0,turnSum_=0,turnMax_=0,pollGap_=0,hostGap_=0;
    uint32_t nonce_=0,received_=0,sent_=0,turns_=0,replies_=0,probes_=0;
    bool probeOpen_=false;
};
}
