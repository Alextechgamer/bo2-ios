// The direct route's watchdog for a UNC match join. Header only, standard C++ only (host-testable, like UNCLobby.h).
//
// A direct route can be dead on arrival: a joiner on the host's own network gets the host's public address, and a
// router without NAT loopback never delivers it. The game then sends "getchallenge" until its own 30 s timeout. The
// reference client gives the direct way 8 s of probes (NETDIRECT_QUERY_TRIES_INDEX x 1 s) and then asks the indexer
// once more, for a relay. This watchdog decides the same thing from what the transport sees: the first
// "getchallenge" starts the clock, and when at least minSends of them went out, quietMs passed and not one datagram
// came back from the peer, the direct way has failed. It then hands out the one fallback, and afterwards only
// reports whether the relay answered.
//
// Life: Off -> Watching (armed) -> Claimed (the fallback is being resolved) -> Relayed (traffic goes to the relay)
// -> Over. Any datagram from the direct peer while Watching proves the direct way and ends the watch for good.
#pragma once
#include <cstdint>
namespace bo2unc {
enum class RelayPhase {Off,Watching,Claimed,Relayed,Over};
enum class RelayEvent {None,RelayAnswered,RelayQuiet};
class DirectWatch {
public:
    int64_t quietMs=8000;     // from the first probe to the verdict; the reference's 8 probes at one second
    unsigned minSends=3;      // at least this many probes went out (the game retries about every 2.7 s)
    int64_t relayQuietMs=10000;   // after the redirect: how long the relay may stay silent before it is logged
    RelayPhase phase() const {return phase_;}
    // Arms the watch for a freshly installed match route. A punch the host acknowledged proves the host can
    // hear this side, so that route is not watched. Does nothing unless Off.
    bool arm(bool punchAcknowledged) {
        if(phase_!=RelayPhase::Off)return false;
        if(punchAcknowledged){phase_=RelayPhase::Over;return false;}
        phase_=RelayPhase::Watching;sends_=0;first_=0;return true;
    }
    // A "getchallenge" went to the direct peer.
    void probeSent(int64_t now) {
        if(phase_!=RelayPhase::Watching)return;
        if(!sends_)first_=now;
        ++sends_;
    }
    // Any datagram arrived from the peer the traffic currently goes to.
    RelayEvent datagram(int64_t) {
        if(phase_==RelayPhase::Watching)phase_=RelayPhase::Over;
        else if(phase_==RelayPhase::Relayed){phase_=RelayPhase::Over;return RelayEvent::RelayAnswered;}
        return RelayEvent::None;
    }
    // True when the direct way has failed (no side effect).
    bool failed(int64_t now) const {
        return phase_==RelayPhase::Watching && sends_>=minSends && now-first_>=quietMs;
    }
    // Takes the fallback: true exactly once, and only when the direct way has failed. Traffic is held until
    // relayReady or relayFailed.
    bool claim(int64_t now) {
        if(!failed(now))return false;
        phase_=RelayPhase::Claimed;return true;
    }
    bool held() const {return phase_==RelayPhase::Claimed;}
    // The relay endpoint is installed (only valid for a claimed fallback).
    bool relayReady(int64_t now) {
        if(phase_!=RelayPhase::Claimed)return false;
        phase_=RelayPhase::Relayed;relayedAt_=now;return true;
    }
    // The fallback could not be resolved: the direct route carries on alone, and there is no second try.
    bool relayFailed() {
        if(phase_!=RelayPhase::Claimed)return false;
        phase_=RelayPhase::Over;return true;
    }
    // Reports once that the relay stayed silent.
    RelayEvent tick(int64_t now) {
        if(phase_==RelayPhase::Relayed && now-relayedAt_>=relayQuietMs){phase_=RelayPhase::Over;return RelayEvent::RelayQuiet;}
        return RelayEvent::None;
    }
    void reset(){phase_=RelayPhase::Off;sends_=0;first_=0;relayedAt_=0;}
    unsigned sends() const {return sends_;}
private:
    RelayPhase phase_=RelayPhase::Off;
    unsigned sends_=0;
    int64_t first_=0,relayedAt_=0;
};
}
