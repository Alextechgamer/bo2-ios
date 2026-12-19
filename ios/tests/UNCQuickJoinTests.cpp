#include "UNCQuickJoin.h"
#include <cassert>
#include <cstdio>
using namespace bo2unc;
static QuickRow row(const char *id,const char *gametype,const char *state,int players,int max=12) {
    QuickRow r;r.id=id;r.hostname=std::string("host-")+id;r.mode="mp";r.mapname="mp_nuketown_2020";r.gametype=gametype;r.state=state;
    r.players=players;r.max=max;return r;
}
static std::vector<std::string> ids(const std::vector<QuickRow> &rows){std::vector<std::string> out;for(auto &r:rows)out.push_back(r.id);return out;}
int main(){
    const auto modes=builtInFindModes();
    assert(modes.size()==3 && modes[0].key=="tdm" && modes[1].key=="ffa" && modes[2].key=="objective");
    const FindMode &tdm=modes[0],&ffa=modes[1],&objective=modes[2];

    // Mode mapping: tdm, dm and the seven objective types; Party Modes never match anything.
    assert(gametypeInMode("tdm",tdm) && !gametypeInMode("dm",tdm) && gametypeInMode("DM",ffa));
    for(const char *g:{"dom","hq","koth","sd","dem","ctf","conf"})assert(gametypeInMode(g,objective) && !gametypeInMode(g,tdm));
    for(const char *g:{"gun","sas","shrp","oic","k9","K9"})for(const auto &m:modes)assert(!gametypeInMode(g,m));

    // Occupancy outranks state when lobby joining is enabled.
    {
        std::vector<QuickRow> rows={row("L1","tdm","lobby",9),row("M1","tdm","match",3),row("M2","tdm","match",8),row("M3","tdm","match",8),row("M4","tdm","match",11)};
        rows[3].hostname="aaa";   // M3 sorts before M2 on the name when the players tie
        assert(ids(quickJoinCandidates(rows,tdm,false))==(std::vector<std::string>{"M4","M3","M2","M1"}));
        assert(ids(quickJoinCandidates(rows,tdm,true))==(std::vector<std::string>{"M4","L1","M3","M2","M1"}));
        auto ffaLobby=row("F1","dm","lobby",15,18);
        ffaLobby.mm="ffa";
        rows.push_back(ffaLobby);
        assert(quickJoinCandidates(rows,{"popular","Multiplayer",{}},true).front().id=="F1");
        // A match with the most players that is FULL is out; the next one with room wins.
        rows[4].players=12;
        assert(quickJoinCandidates(rows,tdm,false).front().id=="M3");
    }
    // Exclusions, one at a time on an otherwise perfect row.
    {
        const QuickRow good=row("G1","tdm","match",5);
        assert(quickJoinCandidates({good},tdm,false).size()==1);
        auto bad=[&](auto change){QuickRow r=good;change(r);return quickJoinCandidates({r},tdm,true).empty();};
        assert(bad([](QuickRow &r){r.mode="zm";}));
        assert(bad([](QuickRow &r){r.locked=true;}));
        assert(bad([](QuickRow &r){r.modded=true;}));
        assert(bad([](QuickRow &r){r.players=r.max;}));
        assert(bad([](QuickRow &r){r.max=0;}));
        assert(bad([](QuickRow &r){r.refused=true;}));            // Kennel gate, map not installed, no game type...
        assert(bad([](QuickRow &r){r.gametype="dm";}));
        assert(bad([](QuickRow &r){r.gametype="k9";}));
        assert(bad([](QuickRow &r){r.gametype="";}));
        assert(bad([](QuickRow &r){r.state="loading";}));
        assert(bad([](QuickRow &r){r.mm="party";}));
        assert(bad([](QuickRow &r){r.mm="ffa";}));                // names another Find Match playlist
        assert(!bad([](QuickRow &r){r.mm="tdm";}));
        assert(!bad([](QuickRow &r){r.mm="nukejack";}));          // a custom playlist is left to the join's own checks
        // A lobby is only tried when lobby joining is enabled.
        QuickRow lobby=row("L9","tdm","lobby",4);
        assert(quickJoinCandidates({lobby},tdm,false).empty() && quickJoinCandidates({lobby},tdm,true).size()==1);
        assert(quickExclusion(lobby,tdm,false)=="lobby joining is off");
    }
    // Objective picks every objective type; Free-for-All only dm.
    {
        std::vector<QuickRow> rows={row("A","dom","match",6),row("B","sd","match",10),row("C","dm","match",12-1),row("D","tdm","match",7),row("E","koth","match",2)};
        assert(ids(quickJoinCandidates(rows,objective,false))==(std::vector<std::string>{"B","A","E"}));
        assert(ids(quickJoinCandidates(rows,ffa,false))==(std::vector<std::string>{"C"}));
    }
    // Extra plain modes found in the list are offered (not Party, not Zombies, not the ones already covered).
    {
        std::vector<QuickRow> rows={row("A","tdm","match",1),row("B","oneflag","match",1),row("C","gun","match",1),row("D","k9","match",1),
                                    row("E","hlnd","match",1),row("F","zclassic","match",1)};
        rows[5].mode="zm";
        const auto all=findModes(rows);
        assert(all.size()==6 && all[3].key=="gt:hlnd" && all[3].name=="Hardpoint Lockdown" && all[4].key=="gt:oneflag" && all[4].name=="One-Flag CTF");
        const auto &zombies=all.back();
        assert(zombies.key=="zombies");
        auto extra=rows.back();extra.id="G";extra.players=3;extra.gametype="zstandard";rows.push_back(extra);
        extra.id="H";extra.players=4;extra.state="lobby";rows.push_back(extra);
        assert(ids(quickJoinCandidates(rows,zombies,true))==(std::vector<std::string>{"G","F"}));
        for(const auto &m:all)assert(m.key!="gt:gun" && m.key!="gt:k9" && m.key!="gt:zclassic");
        assert(ids(quickJoinCandidates(rows,all[4],false))==(std::vector<std::string>{"B"}));
        assert(findModes({row("X","fancymode","match",1)})[3].name=="FANCYMODE");
    }
    // The attempt cap is 3 in all, however many candidates there are, and a cancel ends the walk at once.
    {
        std::vector<QuickRow> rows;for(int i=0;i<6;++i)rows.push_back(row(("S"+std::to_string(i)).c_str(),"tdm","match",6-i));
        QuickJoinRun run(quickJoinCandidates(rows,tdm,false));
        assert(run.candidates()==6 && !run.exhausted());
        assert(run.next()->id=="S0" && run.next()->id=="S1" && !run.exhausted() && run.next()->id=="S2");
        assert(run.exhausted() && !run.next() && !run.next() && run.attempts()==3);
        QuickJoinRun two(quickJoinCandidates({row("A","tdm","match",2),row("B","tdm","match",1)},tdm,false));
        assert(two.next() && two.next() && !two.next() && two.exhausted() && two.attempts()==2);
        QuickJoinRun cancelled(quickJoinCandidates(rows,tdm,false));
        assert(cancelled.next());cancelled.cancel();
        assert(!cancelled.next() && cancelled.cancelled() && !cancelled.exhausted() && cancelled.attempts()==1);
        QuickJoinRun none({});
        assert(!none.next() && none.exhausted());
    }
    assert(noServersMessage(tdm)=="No open Team Deathmatch servers right now.");
    assert(noServersMessage(objective)=="No open Objective servers right now.");
    assert(searchingMessage(ffa,2,3)=="Searching for Free-for-All... (try 2 of 3)");
    assert(gaveUpMessage(tdm,3).find("3 tries")!=std::string::npos);
    puts("UNC quick join: PASS");
}
