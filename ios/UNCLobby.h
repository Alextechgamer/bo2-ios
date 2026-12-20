// The life of a UNC lobby join, as pure state: time is passed in, nothing here touches a socket or the guest.
// Header only, standard C++ only: it is included by the guest-side transport and by the host-side tests.
//
//   Pending     the route exists, the guest has not started the party join yet
//   Starting    the guest is making its start calls (they run synchronously on the guest UI thread)
//   Joining     the join request is out; waiting for the host's accept
//   Established the host accepted; the party is live while the host keeps talking
//   Off         never requested, or ended (see outcome()/reason())
// Every end goes through finish(): join failed or refused, timed out, host lost, user left, cancelled.
#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <string>
namespace bo2unc {
enum class LobbyPhase {Off,Pending,Starting,Joining,Established,Playing};
enum class LobbyOutcome {None,Failed,Left,Cancelled};
enum class HostMessage {Other,Accept,Refuse,StartMatch};
// Untested guesses: the retail party code retries a join for roughly ten seconds, and a lobby host talks to its
// members (heartbeats) far more often than every thirty seconds.
constexpr int64_t kLobbyPendingMs=30000;   // the guest never started the join
constexpr int64_t kLobbyJoinMs=30000;      // from the start until the host accepts
constexpr int64_t kLobbySilenceMs=30000;   // an established lobby whose host went quiet

// Classifies a datagram payload from the host: ff ff ff ff, an optional party id digit, then the command word.
inline HostMessage classifyHostMessage(const uint8_t *payload,size_t size) {
    if(size<5 || std::memcmp(payload,"\xff\xff\xff\xff",4))return HostMessage::Other;
    size_t begin=4;
    if(payload[begin]>='0' && payload[begin]<='9')++begin;
    size_t end=begin;
    while(end<size && payload[end]>32 && payload[end]<127)++end;
    const std::string command(reinterpret_cast<const char*>(payload)+begin,end-begin);
    if(command=="partyaccept")return HostMessage::Accept;
    if(command=="go" && end<size)return HostMessage::StartMatch;
    if(command=="partyJoinFailed")return HostMessage::Refuse;
    return HostMessage::Other;
}

// How long a start that is waiting for the frontend's UI root may wait before the per-frame trigger takes it
// over: the root test is a readiness guess of ours (the retail join start checks nothing), so it must not be
// able to hold the join for its whole deadline.
constexpr int64_t kLobbyUiGraceMs=10000;

// Where a pending start may run from the per-frame trigger: once the UI dispatch has seen the frontend's root,
// or after the grace time of waiting for it.
inline bool lobbyStartReady(bool uiRootSeen,int64_t pendingAgeMs,int64_t graceMs=kLobbyUiGraceMs) {
    return uiRootSeen || pendingAgeMs>=graceMs;
}

// How long a start has been pending, as the guest sees it (it only learns of the request by asking).
class PendingClock {
public:
    // Call with the current answer each time the guest asks. Returns the pending age in milliseconds, or -1.
    int64_t observe(bool pending,int64_t now) {
        if(!pending){first_=-1;return -1;}
        if(first_<0)first_=now;
        return now-first_;
    }
    bool seen() const {return first_>=0;}
private:
    int64_t first_=-1;
};

// A log line that is allowed once a second, and also when the values it reports change (a change is held back
// for a tenth of a second after the previous line, so values that flicker cannot flood the log). Time is passed
// in; the caller prints. One instance per place that logs; keys should be small states, not counters.
class ThrottledLog {
public:
    bool allow(int64_t now,uint64_t key,int64_t intervalMs=1000,int64_t changeGapMs=100) {
        if(!used_ || now-last_>=intervalMs || (key!=key_ && now-last_>=changeGapMs)){used_=true;key_=key;last_=now;return true;}
        return false;
    }
private:
    bool used_=false;
    uint64_t key_=0;
    int64_t last_=0;
};

class LobbyJoin {
public:
    int64_t pendingMs=kLobbyPendingMs,joinMs=kLobbyJoinMs,silenceMs=kLobbySilenceMs;
    LobbyPhase phase() const {return phase_;}
    // A join was requested and has not ended.
    bool active() const {return phase_!=LobbyPhase::Off;}
    // The party hooks apply: the guest is starting the join, joining, or in the party.
    bool joining() const {return phase_==LobbyPhase::Starting || phase_==LobbyPhase::Joining || phase_==LobbyPhase::Established || phase_==LobbyPhase::Playing;}
    LobbyOutcome outcome() const {return outcome_;}
    const std::string &reason() const {return reason_;}
    // Consumes the end of a finished join.
    LobbyOutcome take(std::string &reasonOut) {
        LobbyOutcome result=outcome_;reasonOut=reason_;outcome_=LobbyOutcome::None;reason_.clear();return result;
    }

    void request(int64_t now) {phase_=LobbyPhase::Pending;since_=now;goAt_=-1;outcome_=LobbyOutcome::None;reason_.clear();}
    // Claims the start for the guest: true exactly once per request, before its calls begin, so a nested
    // dispatch during them cannot start the join again.
    bool begin() {
        if(phase_!=LobbyPhase::Pending)return false;
        phase_=LobbyPhase::Starting;return true;
    }
    void started(int64_t now) {
        if(phase_!=LobbyPhase::Starting)return;
        phase_=LobbyPhase::Joining;since_=now;
    }
    // A valid datagram from the host. Returns true if it ended the join.
    bool hostMessage(HostMessage message,int64_t now) {
        if(phase_==LobbyPhase::Joining) {
            if(message==HostMessage::Refuse)
                return finish(LobbyOutcome::Failed,"The lobby host refused the join (full, locked or incompatible).");
            if(message==HostMessage::Accept){phase_=LobbyPhase::Established;since_=now;}
        } else if(phase_==LobbyPhase::Established){
            since_=now;
            if(message==HostMessage::StartMatch)goAt_=now;
        }
        return false;
    }
    // The retail party-to-game connection resets local client zero after the host sends "go".
    bool enterMatch(uint32_t caller,int64_t now) {
        if(phase_!=LobbyPhase::Established || caller!=0x5526a5 || goAt_<0 || now-goAt_>5000)return false;
        phase_=LobbyPhase::Playing;return true;
    }
    // The guest's CL_Disconnect for local client zero. Before the join request is out (Pending, and the
    // guest's own start calls in Starting) the frontend tears down whatever it had and the route is kept;
    // afterwards the user has left the lobby (or the game ended the join): it ends. Returns true if it ended.
    bool disconnect() {
        if(phase_!=LobbyPhase::Joining && phase_!=LobbyPhase::Established)return false;
        return finish(LobbyOutcome::Left,"");
    }
    // Deadlines. Returns true if one ended the join.
    bool tick(int64_t now) {
        switch(phase_) {
        case LobbyPhase::Pending:
            if(now-since_>=pendingMs)return finish(LobbyOutcome::Failed,"The game did not start the lobby join in time.");
            break;
        case LobbyPhase::Joining:
            if(now-since_>=joinMs)return finish(LobbyOutcome::Failed,"The lobby host did not accept the join in time.");
            break;
        case LobbyPhase::Established:
            if(now-since_>=silenceMs)return finish(LobbyOutcome::Failed,"The lobby host stopped responding.");
            break;
        default:break;
        }
        return false;
    }
    // The app or the game ended the session (guest exit, a new route). Returns true if a join was active.
    bool cancel() {
        if(phase_==LobbyPhase::Off)return false;
        return finish(LobbyOutcome::Cancelled,"");
    }
private:
    bool finish(LobbyOutcome outcome,const char *reason) {
        phase_=LobbyPhase::Off;outcome_=outcome;reason_=reason;return true;
    }
    LobbyPhase phase_=LobbyPhase::Off;
    LobbyOutcome outcome_=LobbyOutcome::None;
    std::string reason_;
    int64_t since_=0;
    int64_t goAt_=-1;
};
}
