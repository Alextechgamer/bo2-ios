// Quick Join ("Find Match"): choose a mode, get put into the first suitable open server. Pure logic, no UI, no
// network: the launcher hands in the directory rows (with the existing join refusals already applied to each) and
// walks the ordered candidates, at most kQuickJoinAttempts of them. It never hosts: with no candidate it says so.
#pragma once
#include <algorithm>
#include <cctype>
#include <cstddef>
#include <optional>
#include <set>
#include <string>
#include <vector>
namespace bo2unc {

// One directory row, reduced to what the choice needs. `refused` is set by the launcher from the join gates that
// already exist (BO2UNCJoinUnavailableReason: Zombies, k9 / Project Kennel, no game type, full, bad id; and the
// installed-map check), so Quick Join can never pass a server a manual join would refuse.
struct QuickRow {
    std::string id,hostname,mode,mapname,gametype,state,mm;   // mm: the playlist id when the row carries one
    int players=0,max=0;
    bool locked=false,modded=false,refused=false;
};

// A mode the player can ask for. gametypes are matched case-insensitively against the row's game type.
struct FindMode {
    std::string key,name;
    std::vector<std::string> gametypes;
};

namespace detail {
inline std::string lower(std::string text){for(char &c:text)c=char(std::tolower((unsigned char)c));return text;}
// Party Modes: never offered and never picked (the playlist includes Project Kennel, k9, which this app cannot run).
inline bool partyGametype(const std::string &gametype){
    static const std::set<std::string> party{"gun","sas","shrp","oic","k9"};
    return party.count(lower(gametype))>0;
}
inline bool zombiesGametype(const std::string &gametype){
    return lower(gametype).compare(0,2,"zm")==0 || lower(gametype)=="zclassic" || lower(gametype)=="zstandard";
}
inline const char *knownGametypeName(const std::string &gametype){
    static const struct {const char *key,*name;} names[]={
        {"oneflag","One-Flag CTF"},{"sab","Sabotage"},{"clean","Clean"},{"hlnd","Hardpoint Lockdown"}};
    for(const auto &n:names)if(lower(gametype)==n.key)return n.name;
    return nullptr;
}
}

// The playlists the reference client's Find Match offers (Party Modes left out on purpose).
inline std::vector<FindMode> builtInFindModes() {
    return {
        {"tdm","Team Deathmatch",{"tdm"}},
        {"ffa","Free-for-All",{"dm"}},
        {"objective","Objective",{"dom","hq","koth","sd","dem","ctf","conf"}},
    };
}

// The built-in modes, then one extra entry for every other plain (non-Party, non-Zombies) game type that is present in
// the list, so a mode the three above do not cover can still be chosen. Sorted by name; never Party Modes.
inline std::vector<FindMode> findModes(const std::vector<QuickRow> &rows) {
    std::vector<FindMode> modes=builtInFindModes();
    std::set<std::string> covered;
    for(const auto &m:modes)for(const auto &g:m.gametypes)covered.insert(g);
    std::set<std::string> extra;
    for(const auto &row:rows) {
        const std::string g=detail::lower(row.gametype);
        if(row.mode!="mp" || g.empty() || covered.count(g) || detail::partyGametype(g) || detail::zombiesGametype(g))continue;
        extra.insert(g);
    }
    for(const auto &g:extra) {
        const char *known=detail::knownGametypeName(g);
        std::string name=known?known:g;
        if(!known)for(char &c:name)c=char(std::toupper((unsigned char)c));
        modes.push_back({"gt:"+g,name,{g}});
    }
    modes.push_back({"zombies","Zombies",{}});
    return modes;
}

inline bool gametypeInMode(const std::string &gametype,const FindMode &mode) {
    const std::string g=detail::lower(gametype);
    if(mode.key=="zombies")return !g.empty() && !detail::partyGametype(g);
    if(mode.key=="popular")return !g.empty() && !detail::partyGametype(g) && !detail::zombiesGametype(g);
    return !detail::partyGametype(g) && std::find(mode.gametypes.begin(),mode.gametypes.end(),g)!=mode.gametypes.end();
}

// Why a row is out, or empty when it may be tried. Order of the checks does not matter for the result, only for the text.
inline std::string quickExclusion(const QuickRow &row,const FindMode &mode,bool allowLobbies) {
    const bool zombies=mode.key=="zombies";
    if(row.mode!=(zombies?"zm":"mp"))return "other game";
    if(zombies && row.state=="lobby")return "Zombies lobby";
    if(row.state!="match" && !(row.state=="lobby" && allowLobbies))return row.state=="lobby"?"lobby joining is off":"not joinable";
    if(!gametypeInMode(row.gametype,mode))return "other mode";
    // The party playlist is never offered, whatever game type a lobby last showed.
    if(detail::lower(row.mm)=="party")return "party playlist";
    // A row that names one of the three Find Match playlists has to name the chosen one (a lobby's game type is only
    // whatever its host last picked). Other playlist ids (custom ones) are decided by the join's own playlist checks.
    static const std::set<std::string> known{"tdm","ffa","objective"};
    if(mode.key!="popular" && !row.mm.empty() && known.count(detail::lower(row.mm)) && mode.key.compare(0,3,"gt:")!=0 && detail::lower(row.mm)!=mode.key)return "other playlist";
    if(row.locked)return "private";
    if(row.modded)return "modded";
    if(row.max<1 || row.players>=row.max)return "full";
    if(row.refused)return "refused";
    return "";
}

// Most players first. Break ties by match state, host name and ID.
inline std::vector<QuickRow> quickJoinCandidates(const std::vector<QuickRow> &rows,const FindMode &mode,bool allowLobbies) {
    std::vector<QuickRow> result;
    for(const auto &row:rows)if(quickExclusion(row,mode,allowLobbies).empty())result.push_back(row);
    std::stable_sort(result.begin(),result.end(),[](const QuickRow &a,const QuickRow &b){
        const bool am=a.state=="match",bm=b.state=="match";
        if(a.players!=b.players)return a.players>b.players;
        if(am!=bm)return am;
        if(a.hostname!=b.hostname)return a.hostname<b.hostname;
        return a.id<b.id;
    });
    return result;
}

constexpr size_t kQuickJoinAttempts=3;

// The walk over the candidates. next() hands out one server at a time and never more than `cap` in all; the launcher
// calls it for the first try and again after each failed one. cancel() ends it at once. A candidate is tried once.
class QuickJoinRun {
public:
    explicit QuickJoinRun(std::vector<QuickRow> candidates,size_t cap=kQuickJoinAttempts):candidates_(std::move(candidates)),cap_(cap){}
    std::optional<QuickRow> next() {
        if(cancelled_ || attempts_>=cap_ || attempts_>=candidates_.size())return std::nullopt;
        return candidates_[attempts_++];
    }
    void cancel(){cancelled_=true;}
    bool cancelled() const {return cancelled_;}
    size_t attempts() const {return attempts_;}
    size_t candidates() const {return candidates_.size();}
    bool exhausted() const {return !cancelled_ && (attempts_>=cap_ || attempts_>=candidates_.size());}
private:
    std::vector<QuickRow> candidates_;
    size_t cap_,attempts_=0;
    bool cancelled_=false;
};

inline std::string noServersMessage(const FindMode &mode){return "No open "+mode.name+" servers right now.";}
inline std::string searchingMessage(const FindMode &mode,size_t attempt,size_t cap){
    return "Searching for "+mode.name+"... (try "+std::to_string(attempt)+" of "+std::to_string(cap)+")";
}
inline std::string gaveUpMessage(const FindMode &mode,size_t attempts){
    return "No "+mode.name+" server accepted the join after "+std::to_string(attempts)+(attempts==1?" try":" tries")+". Try Find Match again later.";
}
}
