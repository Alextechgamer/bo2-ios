// Join supervision for a UNC game that keeps running between servers: what the client's connection state means, when a
// started join has worked or failed, and whether a dropped session may be rejoined on its own. Pure logic with an
// injected clock (milliseconds), no UI and no network, so it is unit-tested off-device. The launcher feeds it the
// client connection state word it already reads (FullGame.m ClientState) and acts on the answers.
//
// Connection states: the reference client names CA_DISCONNECTED=0, CA_CHALLENGING=5, CA_ACTIVE=10, and the runtime's
// hooks treat 6..9 as connecting/loading. 1..2 are not connection states. 3..4 are connecting or intro states: they
// are only used here to say "not at the menu", which is the safe side. These values are unverified on a device; the
// launcher logs every transition so a log shows what a real session does.
#pragma once
#include <cstdint>
#include <optional>
#include <set>
#include <string>
namespace bo2unc {

enum class ClientPhase {Unknown,Menu,Connecting,Active};
// Whether the transport's route is open (bo2_unc_active). The route is closed by the game's own disconnect, so it says
// "the session ended" without depending on what the client state values 1 to 9 mean. Unknown: the runtime lacks the export.
enum class RouteState {Unknown,Open,Closed};
inline ClientPhase clientPhase(uint32_t state) {
    if(state==UINT32_MAX)return ClientPhase::Unknown;
    if(state<=2)return ClientPhase::Menu;
    if(state<=9)return ClientPhase::Connecting;
    return state==10?ClientPhase::Active:ClientPhase::Unknown;
}

// One started join (the connect command is queued): has it worked, or failed, and why?
// Active means joined. The route closing before that means the connection ended before the match started: the failure
// signal comes from the transport (the game's disconnect closes the route), not from the client state, because the
// frontend may pass through states that look like "menu" while a healthy join is still going. Only a runtime without
// the route export (route Unknown) falls back to the client state returning to the menu after progress. A game that
// never leaves the menu (the connect was swallowed before the frontend finished loading) or never finishes loading
// is a failure too, so a search can go on and a person is never left looking at a menu with no word.
enum class JoinOutcome {Waiting,Established,Failed};
class JoinWatch {
public:
    int64_t noProgressMs=30000,loadingMs=150000;
    void begin(int64_t now){begun_=now;progress_=false;reason_.clear();active_=true;}
    bool active() const {return active_;}
    void cancel(){active_=false;}
    JoinOutcome tick(ClientPhase phase,int64_t now,RouteState route=RouteState::Unknown) {
        if(!active_)return JoinOutcome::Waiting;
        if(phase==ClientPhase::Active){active_=false;return JoinOutcome::Established;}
        if(phase==ClientPhase::Connecting){if(!progress_){progress_=true;progressAt_=now;}}
        // The route was opened for this join (begin is called right after it): closed again means the session is over.
        if(route==RouteState::Closed)return fail("The server closed the connection before the match started.");
        if(route==RouteState::Unknown && phase==ClientPhase::Menu && progress_)return fail("The server closed the connection before the match started.");
        if(!progress_ && now-begun_>=noProgressMs)return fail("The game did not start connecting. Check that it is at its main menu and try again.");
        if(route==RouteState::Unknown && progress_ && now-progressAt_>=loadingMs)return fail("Loading the match took too long.");
        return JoinOutcome::Waiting;
    }
    const std::string &reason() const {return reason_;}
private:
    JoinOutcome fail(const char *why){active_=false;reason_=why;return JoinOutcome::Failed;}
    int64_t begun_=0,progressAt_=0;
    bool progress_=false,active_=false;
    std::string reason_;
};

// Leaving the current server first (the launcher queues the game's own disconnect): the wait for the client to be
// back at the menu is bounded. Unknown phase (no state word) never confirms a leave: the wait runs out instead.
enum class LeaveOutcome {Waiting,AtMenu,TimedOut};
class LeaveWatch {
public:
    int64_t limitMs=20000;
    void begin(int64_t now){begun_=now;}
    // A closed route (the game's disconnect closes it) with the client not in the match, for a short while, also counts as
    // back at the menu: that does not depend on which state value the menu idles at.
    int64_t routeGraceMs=3000;
    LeaveOutcome tick(ClientPhase phase,int64_t now,RouteState route=RouteState::Unknown) const {
        if(phase==ClientPhase::Menu)return LeaveOutcome::AtMenu;
        if(route==RouteState::Closed && phase!=ClientPhase::Active && now-begun_>=routeGraceMs)return LeaveOutcome::AtMenu;
        return now-begun_>=limitMs?LeaveOutcome::TimedOut:LeaveOutcome::Waiting;
    }
private:
    int64_t begun_=0;
};

// Watches an established match join for the client being dropped to the menu.
class MatchWatch {
public:
    void begin(int64_t now){activeSince_=now;watching_=true;}
    void stop(){watching_=false;}
    bool watching() const {return watching_;}
    // The milliseconds the session was in the match, once it has ended; nothing while it goes on. With the route state
    // the end is the route closing (a client state that looks like "menu" while the route is open, as during a map
    // change, is not an end); without it, the client state returning to the menu.
    std::optional<int64_t> tick(ClientPhase phase,int64_t now,RouteState route=RouteState::Unknown) {
        if(!watching_)return std::nullopt;
        const bool ended=route==RouteState::Unknown?phase==ClientPhase::Menu:route==RouteState::Closed;
        if(!ended)return std::nullopt;
        watching_=false;return now-activeSince_;
    }
private:
    int64_t activeSince_=0;
    bool watching_=false;
};

// ---- staying with the same server ---------------------------------------------------------------------------------
// Who called the game's disconnect, as far as the caller address says. The launcher learns the address the game's
// own disconnect command comes from. Only an explicitly identified match-end caller can trigger a rejoin.
enum class DropOrigin {Unknown,ConsoleLeave,Other};
struct CallerTable {
    std::set<uint32_t> consoleLeave;   // callers known to be a `disconnect` command (learned from a deliberate leave)
    std::set<uint32_t> serverDriven;   // callers known to be the game ending the session (empty until a device log names them)
};
inline DropOrigin classifyCaller(const CallerTable &table,uint32_t caller) {
    if(caller==0)return DropOrigin::Unknown;
    if(table.consoleLeave.count(caller))return DropOrigin::ConsoleLeave;
    if(table.serverDriven.count(caller))return DropOrigin::Other;
    return DropOrigin::Unknown;
}
// Reason text the game prints (the saved log) that says a kick or a timeout. Matched case-insensitively on substrings.
enum class DropReason {None,Kicked,TimedOut,MatchEnded,ServerTimeout};
inline DropReason classifyReasonText(std::string text) {
    for(char &c:text)if(c>='A' && c<='Z')c=char(c-'A'+'a');
    for(const char *kick:{"kick","banned","playerkicked"})if(text.find(kick)!=std::string::npos)return DropReason::Kicked;
    const std::string diagnosticPrefix="[outputdebugstring] com_error: ";
    const size_t diagnostic=text.rfind(diagnosticPrefix);
    const std::string frame="[longjmp-pile] tid=0 [esp+0xc]=";
    const size_t at=text.rfind(frame);
    const bool hasDiagnostic=diagnostic!=std::string::npos && (diagnostic==0 || text[diagnostic-1]=='\n');
    if(at!=std::string::npos && (!hasDiagnostic || at>diagnostic) && (at==0 || text[at-1]=='\n')) {
        const size_t address=at+frame.size();
        if(text.find_first_not_of("0123456789abcdef",address)==address+8) {
            if(text.compare(address+8,17," \"exe_matchended\"")==0)return DropReason::MatchEnded;
        }
    }
    if(hasDiagnostic) {
        const size_t start=diagnostic+diagnosticPrefix.size();
        const size_t end=text.find_first_of("\r\n",start);
        const std::string reason=text.substr(start,end==std::string::npos?end:end-start);
        if(reason=="exe_err_server_timeout")return DropReason::ServerTimeout;
        if(reason=="exe_matchended")return DropReason::MatchEnded;
    }
    if(text.find("timeout")!=std::string::npos || text.find("timed out")!=std::string::npos)return DropReason::TimedOut;
    return DropReason::None;
}

struct DropFacts {
    bool deliberate=false;         // the launcher issued the leave, or the player chose Servers, Cancel or another server
    bool reachedActive=false;      // the client was really in the match
    bool returnToLobby=false;      // MP host supports rejoining its waiting room
    int64_t activeMs=0;            // how long it was
    DropReason reason=DropReason::None;
    DropOrigin origin=DropOrigin::Unknown;
    bool hostHeard=false;          // the transport had heard the host's datagrams
    int64_t hostQuietMs=-1;        // ms between the host's last datagram and the disconnect (-1 unknown)
};
enum class Verdict {Rejoin,Deliberate,NeverJoined,TooShort,Kicked,HostLost,UserLeave,Unsure,WaitForLobby};
constexpr int64_t kMinMatchMs=20000,kHostLiveMs=4000;
// The verdict is Rejoin only when every sign says the match ended (not the player, not a kick, not a lost host).
// Anything unknown is Unsure, which does not rejoin.
inline Verdict rejoinVerdict(const DropFacts &f) {
    if(f.deliberate)return Verdict::Deliberate;
    if(!f.reachedActive)return Verdict::NeverJoined;
    if(f.reason==DropReason::Kicked)return Verdict::Kicked;
    if(f.origin==DropOrigin::ConsoleLeave)return Verdict::UserLeave;
    if(f.reason==DropReason::TimedOut)return Verdict::HostLost;
    // The host can stop its game socket before its waiting room appears in the directory.
    if(f.returnToLobby && f.reason==DropReason::MatchEnded)
        return f.hostHeard && f.hostQuietMs>=0 ? Verdict::WaitForLobby : Verdict::Unsure;
    if(f.reason==DropReason::ServerTimeout) {
        if(f.activeMs<kMinMatchMs)return Verdict::TooShort;
        return f.hostHeard && f.hostQuietMs>kHostLiveMs ? Verdict::WaitForLobby : Verdict::HostLost;
    }
    if(f.reason!=DropReason::MatchEnded && f.activeMs<kMinMatchMs)return Verdict::TooShort;
    if(f.origin!=DropOrigin::Other && f.reason!=DropReason::MatchEnded)return Verdict::Unsure;
    if(!f.hostHeard || f.hostQuietMs<0)return Verdict::Unsure;
    if(f.hostQuietMs>kHostLiveMs)return Verdict::HostLost;
    return f.returnToLobby ? Verdict::WaitForLobby : Verdict::Rejoin;
}
inline bool mayRejoin(Verdict v){return v==Verdict::Rejoin || v==Verdict::WaitForLobby;}

// The wait for the same server to be listed and joinable again after a match: one attempt per match end. It does not
// poll the indexer with join requests (each would be a PIN attempt): the launcher reads the public list (HTTPS) and
// reports what it sees; only the Attempt step makes a join, once.
struct ListSight {
    bool listed=false;
    std::string state;          // "match" or "lobby" as listed
    bool lobbiesAllowed=false;  // joining a lobby is enabled in this build
    bool full=false;            // listed but has no room (waits)
    std::string hardRefusal;    // listed but refused for good by the existing gates (Kennel, map not installed, mods...)
};
enum class RejoinStep {Wait,Attempt,GiveUp};
class RejoinPlan {
public:
    int64_t minWaitMs=10000,windowMs=60000,pollMs=5000;
    explicit RejoinPlan(int64_t now=0,bool lobbyOnly=false):start_(now),nextPoll_(now+minWaitMs),lobbyOnly_(lobbyOnly){}
    void cancel(){over_=true;}
    bool over() const {return over_;}
    // True when the launcher should read the list now.
    bool due(int64_t now) const {return !over_ && now>=nextPoll_;}
    int64_t deadline() const {return start_+windowMs;}
    RejoinStep onList(const ListSight &s,int64_t now) {
        if(over_)return RejoinStep::GiveUp;
        nextPoll_=now+pollMs;
        if(lobbyOnly_ && (now>=deadline() || !s.listed || s.state!="lobby"))
            return now>=deadline()?finish("The server did not return to an available lobby in time."):RejoinStep::Wait;
        if(s.listed && !s.hardRefusal.empty())return finish("The server can no longer be joined: "+s.hardRefusal);
        if(s.listed && !s.full && (s.state=="match" || (s.state=="lobby" && s.lobbiesAllowed))){over_=true;return RejoinStep::Attempt;}
        if(now>=deadline()) {
            return finish(s.listed?(s.full?"The server stayed full.":"The server did not start another match in time."):"The server is no longer listed.");
        }
        return RejoinStep::Wait;
    }
    // A list that could not be read counts as nothing seen: the wait goes on until the window ends.
    RejoinStep onListFailed(int64_t now) {
        if(over_)return RejoinStep::GiveUp;
        nextPoll_=now+pollMs;
        if(now>=deadline())return finish("The server list could not be read.");
        return RejoinStep::Wait;
    }
    const std::string &reason() const {return reason_;}
private:
    RejoinStep finish(std::string why){over_=true;reason_=std::move(why);return RejoinStep::GiveUp;}
    int64_t start_,nextPoll_;
    bool over_=false,lobbyOnly_=false;
    std::string reason_;
};
}
