// The direct route watchdog (UNCRelay.h): when the direct way has failed, and only then, once.
#include "UNCRelay.h"
#include <cassert>
#include <cstdio>
using namespace bo2unc;
int main() {
    // Defaults follow the reference client: 8 s of probes, at least three of them.
    {
        DirectWatch w;
        assert(w.quietMs==8000 && w.minSends>=3 && w.phase()==RelayPhase::Off);
        assert(!w.failed(100000) && !w.claim(100000) && !w.held());   // nothing armed, nothing to claim
        w.probeSent(0);assert(w.sends()==0);                            // probes only count while watching
    }
    // Counts and the time bound: both are needed, and the clock starts at the first probe.
    {
        DirectWatch w;assert(w.arm(false) && w.phase()==RelayPhase::Watching && !w.arm(false));
        assert(!w.failed(50000));                                      // armed, but no probe sent yet
        w.probeSent(1000);w.probeSent(3700);
        assert(!w.failed(20000));                                      // two probes only
        w.probeSent(6400);
        assert(!w.failed(8999));                                       // three probes, 7999 ms since the first
        assert(w.failed(9000) && !w.held());
        assert(w.claim(9000) && w.held() && w.phase()==RelayPhase::Claimed);
        assert(!w.claim(9100) && !w.failed(9100));                     // exactly one claim
        w.probeSent(9500);assert(w.sends()==3);                        // probes held back are not counted
    }
    // Time without probes is not failure.
    {
        DirectWatch w;w.arm(false);w.probeSent(0);w.probeSent(100);
        assert(!w.failed(1000000));
    }
    // Any datagram from the peer ends the watch for good, however many probes went out.
    {
        DirectWatch w;w.arm(false);w.probeSent(0);w.probeSent(3000);w.probeSent(6000);
        assert(w.datagram(7000)==RelayEvent::None && w.phase()==RelayPhase::Over);
        assert(!w.failed(100000) && !w.claim(100000));
        w.probeSent(8000);assert(w.sends()==3);
    }
    // An acknowledged punch is not watched.
    {
        DirectWatch w;assert(!w.arm(true) && w.phase()==RelayPhase::Over);
        w.probeSent(0);w.probeSent(1);w.probeSent(2);assert(!w.failed(100000) && !w.claim(100000));
    }
    // After the claim: ready installs the relay, the first datagram is the outcome, the watch then ends.
    {
        DirectWatch w;w.arm(false);for(int i=0;i<3;++i)w.probeSent(i*3000);
        assert(!w.relayReady(9000) && !w.relayFailed());               // not claimed yet
        assert(w.claim(9000) && w.relayReady(9500) && !w.held() && w.phase()==RelayPhase::Relayed);
        assert(!w.relayReady(9600) && !w.relayFailed() && !w.claim(20000));
        assert(w.tick(19499)==RelayEvent::None);
        assert(w.datagram(10000)==RelayEvent::RelayAnswered && w.phase()==RelayPhase::Over);
        assert(w.datagram(10001)==RelayEvent::None && w.tick(100000)==RelayEvent::None);
    }
    // A silent relay is reported once.
    {
        DirectWatch w;w.arm(false);for(int i=0;i<3;++i)w.probeSent(i*3000);
        assert(w.claim(9000) && w.relayReady(9000));
        assert(w.tick(18999)==RelayEvent::None);
        assert(w.tick(19000)==RelayEvent::RelayQuiet && w.tick(30000)==RelayEvent::None && w.phase()==RelayPhase::Over);
    }
    // A failed fallback is final: no second claim, the direct route carries on.
    {
        DirectWatch w;w.arm(false);for(int i=0;i<3;++i)w.probeSent(i*3000);
        assert(w.claim(9000) && w.relayFailed() && w.phase()==RelayPhase::Over && !w.held());
        assert(!w.claim(50000) && !w.relayReady(50000));
        w.reset();assert(w.phase()==RelayPhase::Off && w.sends()==0);
    }
    std::puts("UNC direct watch: PASS");
}
