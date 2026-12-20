#include "UNCFlow.h"
#include <cassert>
#include <cstdio>
using namespace bo2unc;
int main(){
    // Client states.
    assert(clientPhase(0)==ClientPhase::Menu && clientPhase(2)==ClientPhase::Menu && clientPhase(3)==ClientPhase::Connecting);
    assert(clientPhase(5)==ClientPhase::Connecting && clientPhase(9)==ClientPhase::Connecting && clientPhase(10)==ClientPhase::Active);
    assert(clientPhase(UINT32_MAX)==ClientPhase::Unknown && clientPhase(11)==ClientPhase::Unknown);

    // JoinWatch: worked, ended early, never started, too slow, cancelled.
    {
        JoinWatch w;w.begin(0);
        assert(w.tick(ClientPhase::Menu,1000)==JoinOutcome::Waiting);     // the menu before the connect takes effect is normal
        assert(w.tick(ClientPhase::Connecting,2000)==JoinOutcome::Waiting);
        assert(w.tick(ClientPhase::Active,9000)==JoinOutcome::Established && !w.active());
        assert(w.tick(ClientPhase::Menu,9500)==JoinOutcome::Waiting);      // finished: no further answer
        // With the route state: a healthy join may pass through client states that look like "menu" (3, 4 and 0..2 as the
        // frontend loads) while the route stays open: that is not a failure. The route closing is.
        {
            JoinWatch healthy;healthy.begin(0);
            const ClientPhase path[]={ClientPhase::Menu,ClientPhase::Connecting,ClientPhase::Menu,ClientPhase::Connecting,ClientPhase::Menu};
            int64_t t=0;for(ClientPhase ph:path){t+=1000;assert(healthy.tick(ph,t,RouteState::Open)==JoinOutcome::Waiting);}
            assert(healthy.tick(ClientPhase::Connecting,200000,RouteState::Open)==JoinOutcome::Waiting);
            assert(healthy.tick(ClientPhase::Active,201000,RouteState::Open)==JoinOutcome::Established);
            JoinWatch dead;dead.begin(0);
            assert(dead.tick(ClientPhase::Connecting,500,RouteState::Open)==JoinOutcome::Waiting);
            assert(dead.tick(ClientPhase::Menu,3000,RouteState::Closed)==JoinOutcome::Failed && !dead.reason().empty());
            JoinWatch closedEarly;closedEarly.begin(0);   // the route closes before any state change
            assert(closedEarly.tick(ClientPhase::Menu,100,RouteState::Closed)==JoinOutcome::Failed);
            JoinWatch openForever;openForever.begin(0);   // route open, client never moves: the time cap decides
            assert(openForever.tick(ClientPhase::Menu,29999,RouteState::Open)==JoinOutcome::Waiting);
            assert(openForever.tick(ClientPhase::Menu,30000,RouteState::Open)==JoinOutcome::Failed);
        }
        // Without the route export only the client state can tell: back at the menu after progress is a failure.
        JoinWatch early;early.begin(0);
        early.tick(ClientPhase::Connecting,500);
        assert(early.tick(ClientPhase::Menu,3000)==JoinOutcome::Failed && !early.reason().empty());
        JoinWatch swallowed;swallowed.begin(100);
        assert(swallowed.tick(ClientPhase::Menu,29999)==JoinOutcome::Waiting);
        assert(swallowed.tick(ClientPhase::Menu,30100)==JoinOutcome::Failed);
        JoinWatch unknown;unknown.begin(0);                                // no state word: never "joined", ends by time
        assert(unknown.tick(ClientPhase::Unknown,10000)==JoinOutcome::Waiting && unknown.tick(ClientPhase::Unknown,30000)==JoinOutcome::Failed);
        JoinWatch slow;slow.begin(0);slow.tick(ClientPhase::Connecting,1000);
        assert(slow.tick(ClientPhase::Connecting,150999)==JoinOutcome::Waiting && slow.tick(ClientPhase::Connecting,151000)==JoinOutcome::Failed);
        JoinWatch cancelled;cancelled.begin(0);cancelled.cancel();
        assert(cancelled.tick(ClientPhase::Menu,99999)==JoinOutcome::Waiting && !cancelled.active());
    }
    // LeaveWatch.
    {
        LeaveWatch l;l.begin(1000);
        assert(l.tick(ClientPhase::Active,2000)==LeaveOutcome::Waiting && l.tick(ClientPhase::Connecting,5000)==LeaveOutcome::Waiting);
        assert(l.tick(ClientPhase::Menu,5500)==LeaveOutcome::AtMenu);
        assert(l.tick(ClientPhase::Unknown,20999)==LeaveOutcome::Waiting && l.tick(ClientPhase::Unknown,21000)==LeaveOutcome::TimedOut);
        assert(l.tick(ClientPhase::Active,21000)==LeaveOutcome::TimedOut);
        // A closed route (the game's disconnect closed it) counts as the menu after a short grace, whatever state value the
        // menu idles at; never while the client is still in the match, and not before the grace.
        LeaveWatch r;r.begin(1000);
        assert(r.tick(ClientPhase::Connecting,3999,RouteState::Closed)==LeaveOutcome::Waiting);
        assert(r.tick(ClientPhase::Connecting,4000,RouteState::Closed)==LeaveOutcome::AtMenu);
        assert(r.tick(ClientPhase::Unknown,4000,RouteState::Closed)==LeaveOutcome::AtMenu);
        assert(r.tick(ClientPhase::Active,5000,RouteState::Closed)==LeaveOutcome::Waiting);
        assert(r.tick(ClientPhase::Connecting,5000,RouteState::Open)==LeaveOutcome::Waiting);
    }
    // MatchWatch: a drop to the menu reports how long the match lasted, once.
    {
        MatchWatch m;m.begin(1000);
        assert(!m.tick(ClientPhase::Active,5000) && !m.tick(ClientPhase::Connecting,6000));   // a map change is not a drop
        auto d=m.tick(ClientPhase::Menu,61000);
        assert(d && *d==60000 && !m.watching() && !m.tick(ClientPhase::Menu,62000));
        MatchWatch off;assert(!off.tick(ClientPhase::Menu,1));
        // With the route state, the route closing is the end; a menu-like state while it is open (a map change) is not.
        MatchWatch routed;routed.begin(0);
        assert(!routed.tick(ClientPhase::Menu,5000,RouteState::Open) && routed.watching());
        auto ended=routed.tick(ClientPhase::Active,90000,RouteState::Closed);
        assert(ended && *ended==90000 && !routed.watching());
    }
    // Caller classification: unknown until the console leave has been learned, other callers still need explicit identification.
    {
        CallerTable t;
        assert(classifyCaller(t,0x1234)==DropOrigin::Unknown && classifyCaller(t,0)==DropOrigin::Unknown);
        t.consoleLeave.insert(0x1234);
        assert(classifyCaller(t,0x1234)==DropOrigin::ConsoleLeave && classifyCaller(t,0x5678)==DropOrigin::Unknown && classifyCaller(t,0)==DropOrigin::Unknown);
        CallerTable fixed;fixed.serverDriven.insert(0x9abc);
        assert(classifyCaller(fixed,0x9abc)==DropOrigin::Other && classifyCaller(fixed,0x1)==DropOrigin::Unknown);
    }
    // Reason text from the game's log.
    assert(classifyReasonText("EXE_PLAYERKICKED")==DropReason::Kicked && classifyReasonText("You were Kicked from the server")==DropReason::Kicked);
    assert(classifyReasonText("EXE_ERR_SERVER_TIMEOUT")==DropReason::TimedOut && classifyReasonText("Connection timed out")==DropReason::TimedOut);
    assert(classifyReasonText("EXE_DISCONNECTED")==DropReason::None && classifyReasonText("")==DropReason::None);
    assert(classifyReasonText("[LONGJMP-PILE] tid=0 [esp+0xc]=0245aa1e \"EXE_MATCHENDED\"\n")==DropReason::MatchEnded);
    assert(classifyReasonText("chat: EXE_MATCHENDED")==DropReason::None);
    const std::string ended="[OutputDebugString] Com_ERROR: EXE_MATCHENDED";
    assert(classifyReasonText(ended+"\r\n")==DropReason::MatchEnded);
    assert(classifyReasonText("chat: "+ended)!=DropReason::MatchEnded);
    assert(classifyReasonText(ended+"_OTHER")!=DropReason::MatchEnded);
    assert(classifyReasonText("[LONGJMP-PILE] tid=0 [esp+0xc]=0245aa1e \"EXE_MATCHENDED\"\n[OutputDebugString] Com_ERROR: EXE_DISCONNECTED")!=DropReason::MatchEnded);
    const std::string timeout="[OutputDebugString] Com_ERROR: EXE_ERR_SERVER_TIMEOUT";
    assert(classifyReasonText(timeout+"\r\n")==DropReason::ServerTimeout);
    assert(classifyReasonText("chat: "+timeout)!=DropReason::ServerTimeout);
    assert(classifyReasonText(timeout+"_OTHER")!=DropReason::ServerTimeout);
    assert(classifyReasonText(timeout+"\n[OutputDebugString] Com_ERROR: EXE_DISCONNECTED")!=DropReason::ServerTimeout);
    assert(classifyReasonText(timeout+"\nEXE_PLAYERKICKED")==DropReason::Kicked);

    // The rejoin decision: only a fully clean "the match ended" drop rejoins; anything unknown does not.
    {
        DropFacts ok;ok.reachedActive=true;ok.activeMs=300000;ok.origin=DropOrigin::Other;ok.hostHeard=true;ok.hostQuietMs=300;
        assert(rejoinVerdict(ok)==Verdict::Rejoin && mayRejoin(rejoinVerdict(ok)));
        auto with=[&](auto change){DropFacts f=ok;change(f);return rejoinVerdict(f);};
        assert(with([](DropFacts &f){f.deliberate=true;})==Verdict::Deliberate);
        assert(with([](DropFacts &f){f.reachedActive=false;})==Verdict::NeverJoined);
        assert(with([](DropFacts &f){f.reason=DropReason::Kicked;})==Verdict::Kicked);
        assert(with([](DropFacts &f){f.reason=DropReason::TimedOut;})==Verdict::HostLost);
        assert(with([](DropFacts &f){f.activeMs=19999;})==Verdict::TooShort);
        assert(with([](DropFacts &f){f.origin=DropOrigin::ConsoleLeave;})==Verdict::UserLeave);
        assert(with([](DropFacts &f){f.origin=DropOrigin::Unknown;})==Verdict::Unsure);
        assert(with([](DropFacts &f){f.origin=DropOrigin::Unknown;f.reason=DropReason::MatchEnded;})==Verdict::Rejoin);
        assert(with([](DropFacts &f){f.returnToLobby=true;})==Verdict::WaitForLobby);
        assert(with([](DropFacts &f){f.returnToLobby=true;f.reason=DropReason::MatchEnded;f.hostQuietMs=7500;})==Verdict::WaitForLobby);
        assert(with([](DropFacts &f){f.returnToLobby=true;f.reason=DropReason::MatchEnded;f.hostHeard=false;})==Verdict::Unsure);
        assert(with([](DropFacts &f){f.returnToLobby=true;f.reason=DropReason::MatchEnded;f.origin=DropOrigin::ConsoleLeave;})==Verdict::UserLeave);
        assert(with([](DropFacts &f){f.hostHeard=false;})==Verdict::Unsure);
        assert(with([](DropFacts &f){f.hostQuietMs=-1;})==Verdict::Unsure);
        assert(with([](DropFacts &f){f.hostQuietMs=4001;})==Verdict::HostLost);
        assert(with([](DropFacts &f){f.hostQuietMs=4000;})==Verdict::Rejoin);
        // A deliberate leave beats every other sign, a kick beats a good-looking drop.
        assert(with([](DropFacts &f){f.deliberate=true;f.reason=DropReason::Kicked;})==Verdict::Deliberate);
        assert(!mayRejoin(Verdict::Unsure) && !mayRejoin(Verdict::Kicked) && !mayRejoin(Verdict::Deliberate));
        DropFacts observed=ok;
        observed.activeMs=193000;observed.reason=classifyReasonText(timeout);
        observed.hostQuietMs=10000;observed.origin=DropOrigin::Unknown;
        assert(rejoinVerdict(observed)==Verdict::WaitForLobby && mayRejoin(rejoinVerdict(observed)));
        auto timeoutVerdict=[&](auto change){auto f=observed;change(f);return rejoinVerdict(f);};
        assert(timeoutVerdict([](auto &f){f.hostHeard=false;})==Verdict::HostLost);
        assert(timeoutVerdict([](auto &f){f.hostQuietMs=4000;})==Verdict::HostLost);
        assert(timeoutVerdict([](auto &f){f.activeMs=19999;})==Verdict::TooShort);
        assert(timeoutVerdict([](auto &f){f.origin=DropOrigin::ConsoleLeave;})==Verdict::UserLeave);
        assert(timeoutVerdict([](auto &f){f.deliberate=true;})==Verdict::Deliberate);
        assert(timeoutVerdict([](auto &f){f.reachedActive=false;})==Verdict::NeverJoined);
    }
    // RejoinPlan: nothing before the minimum wait, one attempt, bounded by the window, stops on cancel.
    {
        RejoinPlan p(1000);
        assert(!p.due(10999) && p.due(11000));
        ListSight match;match.listed=true;match.state="match";
        assert(p.onList(match,11000)==RejoinStep::Attempt && p.over());
        assert(p.onList(match,16000)==RejoinStep::GiveUp);                  // never a second attempt
        RejoinPlan q(0);
        ListSight gone;
        assert(q.onList(gone,10000)==RejoinStep::Wait && !q.due(14999) && q.due(15000));
        assert(q.onList(gone,15000)==RejoinStep::Wait);
        ListSight lobby;lobby.listed=true;lobby.state="lobby";
        assert(q.onList(lobby,20000)==RejoinStep::Wait);                    // a lobby waits while lobby joining is off...
        lobby.lobbiesAllowed=true;
        assert(q.onList(lobby,25000)==RejoinStep::Attempt);                 // ...and is joined when it is on
        RejoinPlan r(0);
        assert(r.onList(gone,59999)==RejoinStep::Wait);
        assert(r.onList(gone,60000)==RejoinStep::GiveUp && r.reason()=="The server is no longer listed.");
        RejoinPlan full(0);
        ListSight f;f.listed=true;f.state="match";f.full=true;
        assert(full.onList(f,10000)==RejoinStep::Wait && full.onList(f,60000)==RejoinStep::GiveUp && full.reason()=="The server stayed full.");
        RejoinPlan refused(0);
        ListSight k;k.listed=true;k.state="match";k.hardRefusal="Project Kennel";
        assert(refused.onList(k,10000)==RejoinStep::GiveUp && refused.reason().find("Project Kennel")!=std::string::npos);
        RejoinPlan down(0);
        assert(down.onListFailed(10000)==RejoinStep::Wait && down.onListFailed(60000)==RejoinStep::GiveUp);
        RejoinPlan stop(0);stop.cancel();
        assert(stop.over() && !stop.due(99999) && stop.onList(match,99999)==RejoinStep::GiveUp);
        RejoinPlan timeoutPlan(0,true);
        assert(timeoutPlan.onList(gone,10000)==RejoinStep::Wait);
        assert(timeoutPlan.onList(match,15000)==RejoinStep::Wait);
        lobby.full=true;
        assert(timeoutPlan.onList(lobby,20000)==RejoinStep::Wait);
        lobby.full=false;
        assert(timeoutPlan.onList(lobby,25000)==RejoinStep::Attempt && timeoutPlan.over());
        assert(timeoutPlan.onList(lobby,30000)==RejoinStep::GiveUp);
        RejoinPlan expired(0,true);
        assert(expired.onList(lobby,60001)==RejoinStep::GiveUp);
    }
    puts("UNC flow: PASS");
}
