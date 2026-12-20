// Host-side checks of the lobby join life cycle. Build: clang++ -std=c++17 -Wall -Wextra -Werror -Iios ios/tests/UNCLobbyTests.cpp
#include "UNCLobby.h"
#include <cassert>
#include <cstdio>
using namespace bo2unc;
static HostMessage classify(const char *text,size_t size){return classifyHostMessage(reinterpret_cast<const uint8_t*>(text),size);}
int main() {
    // Host messages: out-of-band, optional party id digit, exact command word.
    assert(classify("\xff\xff\xff\xff" "2partyaccept 1a2b 3",23)==HostMessage::Accept);
    assert(classify("\xff\xff\xff\xff" "partyaccept",15)==HostMessage::Accept);
    assert(classify("\xff\xff\xff\xff" "0partyJoinFailed 4",22)==HostMessage::Refuse);
    assert(classify("\xff\xff\xff\xff" "2partyacceptX",17)==HostMessage::Other);
    assert(classify("\xff\xff\xff\xff" "0ph",7)==HostMessage::Other);
    assert(classify("\xff\xff\xff" "2partyaccept",15)==HostMessage::Other);
    assert(classify("\x57\x04partyaccept",13)==HostMessage::Other && classify("",0)==HostMessage::Other);

    std::string why;
    LobbyJoin join;
    assert(!join.active() && !join.joining() && !join.begin() && !join.tick(1000000) && !join.disconnect() && !join.cancel());

    // The happy path: pending, one start, joining, accepted, established, user leaves.
    join.request(0);
    assert(join.active() && !join.joining() && join.phase()==LobbyPhase::Pending);
    assert(join.begin() && !join.begin());                 // the start is claimed once, before the guest calls
    assert(join.joining() && join.phase()==LobbyPhase::Starting);
    assert(!join.disconnect() && join.phase()==LobbyPhase::Starting);   // the guest's own start-up disconnect
    assert(!join.tick(100000));                              // no deadline while the guest is making its calls
    join.started(1000);
    assert(join.phase()==LobbyPhase::Joining && !join.hostMessage(HostMessage::Other,1100) && join.phase()==LobbyPhase::Joining);
    assert(!join.hostMessage(HostMessage::Accept,2000) && join.phase()==LobbyPhase::Established);
    assert(!join.tick(2000+kLobbySilenceMs-1));
    assert(!join.hostMessage(HostMessage::Other,30000) && !join.tick(30000+kLobbySilenceMs-1));   // heartbeats keep it alive
    assert(join.disconnect() && !join.active() && !join.joining());
    assert(join.take(why)==LobbyOutcome::Left && why.empty() && join.take(why)==LobbyOutcome::None);

    // Pending: swallowed disconnect, then the bounded wait ends with a reason.
    join.request(5000);
    assert(!join.disconnect() && join.phase()==LobbyPhase::Pending);
    assert(!join.tick(5000+kLobbyPendingMs-1));
    assert(join.tick(5000+kLobbyPendingMs) && !join.active());
    assert(join.take(why)==LobbyOutcome::Failed && why.find("did not start")!=std::string::npos);

    // Joining: the host never accepts.
    join.request(0);join.begin();join.started(100);
    assert(!join.tick(100+kLobbyJoinMs-1) && join.tick(100+kLobbyJoinMs));
    assert(join.take(why)==LobbyOutcome::Failed && why.find("did not accept")!=std::string::npos);

    // Joining: the host refuses.
    join.request(0);join.begin();join.started(100);
    assert(join.hostMessage(HostMessage::Refuse,200) && !join.active());
    assert(join.take(why)==LobbyOutcome::Failed && why.find("refused")!=std::string::npos);

    // Joining: the user leaves (a disconnect after the request is out).
    join.request(0);join.begin();join.started(100);
    assert(join.disconnect() && join.take(why)==LobbyOutcome::Left);

    // Established: the host goes quiet.
    join.request(0);join.begin();join.started(100);join.hostMessage(HostMessage::Accept,200);
    assert(!join.tick(200+kLobbySilenceMs-1) && join.tick(200+kLobbySilenceMs));
    assert(join.take(why)==LobbyOutcome::Failed && why.find("stopped responding")!=std::string::npos);

    // Cancelled (guest exit, new route) from every active phase; a message after the end changes nothing.
    for(int steps=0;steps<4;++steps) {
        join.request(0);
        if(steps>0)join.begin();
        if(steps>1)join.started(10);
        if(steps>2)join.hostMessage(HostMessage::Accept,20);
        assert(join.cancel() && !join.active() && join.take(why)==LobbyOutcome::Cancelled);
        assert(!join.hostMessage(HostMessage::Refuse,30) && !join.cancel() && join.take(why)==LobbyOutcome::None);
    }

    // A new request clears an old unread result.
    join.request(0);join.begin();join.started(0);join.disconnect();
    join.request(10);assert(join.outcome()==LobbyOutcome::None && join.phase()==LobbyPhase::Pending);

    // The per-frame start trigger: ready once the UI root was seen, or after the grace time of waiting for it.
    assert(!lobbyStartReady(false,0) && !lobbyStartReady(false,kLobbyUiGraceMs-1));
    assert(lobbyStartReady(false,kLobbyUiGraceMs) && lobbyStartReady(true,0) && lobbyStartReady(true,-1));
    assert(kLobbyUiGraceMs<kLobbyPendingMs);               // the fallback leaves room before the pending deadline

    // The pending clock: age counts from the first pending answer and starts over after a pending end.
    PendingClock clock;
    assert(!clock.seen() && clock.observe(false,5)==-1);
    assert(clock.observe(true,100)==0 && clock.seen() && clock.observe(true,350)==250);
    assert(clock.observe(false,400)==-1 && !clock.seen());
    assert(clock.observe(true,900)==0 && clock.observe(true,1900)==1000);

    // The throttle: the first line, then one per second, and a changed value at once (after a short gap).
    ThrottledLog gate;
    assert(gate.allow(0,7) && !gate.allow(10,7) && !gate.allow(999,7) && gate.allow(1000,7));
    assert(!gate.allow(1050,8) && gate.allow(1100,8));     // a change is held back 100 ms after the previous line
    assert(!gate.allow(1500,8) && !gate.allow(2099,8) && gate.allow(2100,8));
    ThrottledLog other;                                    // each place that logs has its own budget
    assert(other.allow(2100,8));
    int lines=0;ThrottledLog flicker;                     // a value that changes every 10 ms for 3 s: at most 10 lines a second
    for(int64_t ms=0;ms<3000;ms+=10)if(flicker.allow(ms,uint64_t(ms/10)%2))++lines;
    assert(lines<=31);
    puts("UNC lobby life cycle: PASS");
}
