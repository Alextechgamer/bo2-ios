#include "UNCProtocol.h"
#include "UNCJoin.h"
#include <algorithm>
#include <cstring>
#include <vector>
#include <cassert>
#include <cstdio>
using namespace bo2unc;
int main(){
    assert(listRequest("-","mp","own-id")=="T6IX1 list - * * mp own-id ios");
    assert(!listRequest("bad\ncookie","mp","own-id"));
    assert(joinRequest("cookie","ABC123",false,"own-id")=="T6IX1 join cookie ABC123 direct own-id");
    assert(joinRequest("cookie","ABC123",true,"own-id","1234")=="T6IX1 join cookie ABC123 relay own-id 1234");
    assert(joinRequest("cookie","ABC123",true,"own-id")=="T6IX1 join cookie ABC123 relay own-id");
    assert(!joinRequest("cookie","ABC123",true,"own-id","12a4") && !joinRequest("cookie","ABC123",true,"own-id","123"));
    // The relay fallback: joinok ... relay with address 0 is the indexer's address (and keeps its port), an explicit
    // address is its own endpoint; a direct joinok, a lobby, or a special-purpose address is no answer to a relay request.
    {
        auto zero=route(*decode("T6IX1 joinok ABC123 0 21500 match relay\n\\mm\\ffa\\mmrev\\f7ca7aef944f6a18"),"ABC123","192.0.2.1");
        assert(zero && zero->relay && !zero->lobby && zero->ip=="192.0.2.1" && zero->port==21500 && relayAnswer(*zero));
        auto explicitRelay=route(*decode("T6IX1 joinok ABC123 198.51.100.7 20801 match relay"),"ABC123","192.0.2.1");
        assert(explicitRelay && explicitRelay->relay && explicitRelay->ip=="198.51.100.7" && explicitRelay->port==20801 && relayAnswer(*explicitRelay));
        auto direct=route(*decode("T6IX1 joinok ABC123 0 28960 match direct"),"ABC123","192.0.2.1");
        assert(direct && !relayAnswer(*direct));
        auto lobbyRelay=route(*decode("T6IX1 joinok ABC123 0 28960 lobby relay"),"ABC123","192.0.2.1");
        assert(lobbyRelay && !relayAnswer(*lobbyRelay));
        for(const char *bad:{"127.0.0.1","224.0.0.1","255.255.255.255","240.1.2.3"}) {
            auto odd=route(*decode(std::string("T6IX1 joinok ABC123 ")+bad+" 20801 match relay"),"ABC123","192.0.2.1");
            assert(odd && !relayAnswer(*odd));
        }
        assert(!route(*decode("T6IX1 joinok ABC123 198.51.100.7 0 match relay"),"ABC123","192.0.2.1"));
        // norelay: a refusal that ends the request; the message names the cause and the way out, with no number.
        auto none=refusal("T6IX1 err norelay no relay slot available");
        assert(none && none->code=="norelay" && none->pin==PinRefusal::None);
        const std::string text=refusalMessage(*none,"1234");
        assert(text.find("relay slot could not be obtained")!=std::string::npos && text.find("another server")!=std::string::npos &&
               text.find("reachable")!=std::string::npos);
        assert(std::none_of(text.begin(),text.end(),[](unsigned char c){return c>='0' && c<='9';}));
    }
    assert(!joinRequest("cookie","too-long-id",false,"own-id"));
    // PINs: exactly four ASCII digits, in the request after the uid, or no PIN word at all.
    assert(pinValid("0000") && pinValid("1234") && pinValid("9876"));
    for(const char *bad:{"","1","123","12345","12a4","abcd"," 123","123 ","12 4","-123","+123","1.23","12\n4","\xd9\xa1\xd9\xa2"})assert(!pinValid(bad));
    assert(joinRequest("cookie","ABC123",false,"own-id","0042")=="T6IX1 join cookie ABC123 direct own-id 0042");
    assert(joinRequest("cookie","ABC123",false,"own-id","")=="T6IX1 join cookie ABC123 direct own-id");
    for(const char *bad:{"1","12345","abcd","12 4","12\n4","123x"})assert(!joinRequest("cookie","ABC123",false,"own-id",bad));
    // Refusals: the code and text survive however many words the text has (decode() would drop this packet).
    {
        auto wordy=std::string("T6IX1 err badpin Wrong PIN you have two more tries before this server locks you out for a while");
        assert(!decode(wordy));
        auto r=refusal(wordy);assert(r && r->code=="badpin" && r->pin==PinRefusal::Wrong);
        assert(r->text=="Wrong PIN you have two more tries before this server locks you out for a while");
        auto m=refusalMessage(*r,"1234");assert(m.find("Enter it again")!=m.npos && m.find("two more tries")!=m.npos);
        auto l=refusal("T6IX1 err locked This server needs a PIN");assert(l && l->code=="locked" && l->pin==PinRefusal::Required);
        assert(refusalMessage(*l).find("4-digit PIN")!=std::string::npos);
        auto k=refusal("T6IX1 err pinlock Too many wrong PINs, try again in 5 minutes");assert(k && k->code=="pinlock" && k->pin==PinRefusal::Locked);
        assert(refusalMessage(*k).find("Too many wrong PIN attempts")!=std::string::npos && refusalMessage(*k).find("5 minutes")!=std::string::npos);
        auto bare=refusal("T6IX1 err locked");assert(bare && bare->pin==PinRefusal::Required && bare->text.empty());
        for(const char *other:{"noserver","rate","norelay","full"}){
            auto o=refusal(std::string("T6IX1 err ")+other+" some text");assert(o && o->pin==PinRefusal::None && !refusalMessage(*o).empty());
        }
        // Text is capped, only its first line is kept, and a PIN that was sent never appears in the message.
        auto longText=refusal("T6IX1 err badpin "+std::string(300,'x'));assert(longText && longText->text.size()==96);
        auto lines=refusal("T6IX1 err rate slow down\nsecond line");assert(lines && lines->text=="slow down");
        auto echo=refusal("T6IX1 err badpin 4821 is wrong, not 4821");assert(echo);
        assert(refusalMessage(*echo,"4821").find("4821")==std::string::npos && refusalMessage(*echo,"4821").find("**** is wrong")!=std::string::npos);
        // Not refusals.
        assert(!refusal("") && !refusal("T6IX1 joinok ABC123 1.2.3.4 5 match direct") && !refusal("T6IX1 errbadpin x") && !refusal("T6IX1 er"));
        // Every "T6IX1 err" packet ends the request, however odd: a refusal that was ignored would be followed by a resend.
        for(const char *odd:{"T6IX1 err","T6IX1 err ","T6IX1 err bad!code x","T6IX1 err \tbadpin x","T6IX1 err badpin bad\x01text","T6IX1 err badpin Wrong PIN\r","T6IX1 err badpin Wrong \xe2\x80\x94 PIN\r\nmore"})
            assert(refusal(odd));
        assert(refusal("T6IX1 err")->code=="unknown" && refusal("T6IX1 err bad!code x")->code=="unknown" && refusal("T6IX1 err bad!code x")->pin==PinRefusal::None);
        assert(refusal("T6IX1 err badpin bad\x01text")->pin==PinRefusal::Wrong && refusal("T6IX1 err badpin bad\x01text")->text=="bad?text");
        assert(refusal("T6IX1 err badpin Wrong PIN\r")->pin==PinRefusal::Wrong && refusal("T6IX1 err badpin Wrong PIN\r")->text=="Wrong PIN");
        assert(refusal("T6IX1 err locked\r\n")->pin==PinRefusal::Required);
        {auto dash=refusal("T6IX1 err badpin Wrong \xe2\x80\x94 PIN");assert(dash && dash->pin==PinRefusal::Wrong && dash->text.find("\xe2")==std::string::npos && refusalMessage(*dash).find("Enter it again")!=std::string::npos);}
        // Codes are matched exactly: another spelling is just an unknown refusal, never a PIN prompt.
        assert(refusal("T6IX1 err Locked x"));
        assert(refusal("T6IX1 err Locked x")->pin==PinRefusal::None);
    }
    // A locked listing row carries no address ("-") and lock=1 in its info; it must still decode as a row.
    {
        auto pg=page(*decode("T6IX1 servers 1 1 1\nABC123 - \\lock\\1\\mode\\mp\\state\\lobby\\gametype\\tdm"));
        assert(pg && pg->servers.size()==1 && pg->servers[0].address=="-" && pg->servers[0].info.at("lock")=="1");
    }
    assert(!decode("T6IX1 "));assert(!decode(std::string(1401,'a')));
    assert(!decode(std::string("T6IX1 cookie a\0b",16)));
    assert(!decode("T6IX1 joinok  ABC123 0 1234 match direct"));
    auto reply=decode("T6IX1 joinok ABC123 0 28960 match direct\n\\mm\\mmrev\\");
    assert(reply);auto target=route(*reply,"ABC123","192.0.2.1");
    assert(target && target->ip=="192.0.2.1" && target->port==28960 && !target->relay && !target->lobby);
    assert(!route(*reply,"OTHER","192.0.2.1"));
    assert(!route(*decode("T6IX1 joinok ABC123 192.0.2.2 65536 match direct"),"ABC123","192.0.2.1"));
    assert(!route(*decode("T6IX1 joinok ABC123 192.0.2.2 28960 match direct\n\\mods\\mods\\1"),"ABC123","192.0.2.1"));
    assert(!route(*decode("T6IX1 joinok ABC123 192.0.2.2 28960 match direct\n\\mmrev\\1234"),"ABC123","192.0.2.1"));
    auto directory=decode("T6IX1 servers 1 1 1\nABC123 - \\hostname\\Test lobby\\protocol\\2091\\netfieldchk\\71093125\\mode\\mp\n");
    assert(directory);auto rows=page(*directory);
    assert(rows && rows->servers.size()==1 && rows->servers[0].info.at("hostname")=="Test lobby");
    assert(!page(*decode("T6IX1 servers 2 1 0\n")));
    assert(!page(*decode("T6IX1 servers 1 33 0\n")));
    assert(!page(*decode("T6IX1 servers 1 1 1\nABC123 - \\mode\\mp\\mode\\zm")));
    assert(page(*decode("T6IX1 servers 1 1 0\n")));
    assert(playlistRequest("cookie","nonce")=="T6IX1 playlists2 cookie nonce");
    assert(!playlistRequest("cookie","bad nonce"));
    auto profile=decode("T6IX1 playlist2 nonce f7ca7aef944f6a18 0 5\nffa\nFree For All\ndm\nmp_socotra,mp_la");
    assert(profile);
    auto parsed=playlist(*profile,"nonce","f7ca7aef944f6a18");
    assert(parsed && parsed->id=="ffa" && parsed->maps.size()==2 && parsed->modes[0]=="dm");
    assert(!playlist(*profile,"stale","f7ca7aef944f6a18"));
    assert(!playlist(*profile,"nonce","0000000000000000"));
    for(const char *body:{"ffa\nTitle\ndm,\nmp_la","ffa\nTitle\ndm\n../mp_la","ffa\nTitle\ndm\nmp_la,mp_la","ffa\nTitle\ndm\nmp_la\nextra"}) {
        auto invalid=*profile;invalid.body=body;assert(!playlist(invalid,"nonce","f7ca7aef944f6a18"));
    }
    // A lobby route is a plain route; the caller decides whether it is accepted.
    auto lobbyReply=decode("T6IX1 joinok ABC123 0 28960 lobby direct\n\\mm\\party\\mmrev\\f7ca7aef944f6a18");
    assert(lobbyReply);
    auto lobby=route(*lobbyReply,"ABC123","192.0.2.1");
    assert(lobby && lobby->lobby && lobby->port==28960 && lobby->info.at("mm")=="party");
    // Row state against route flag: both directions refuse, and a lobby never joins through a relay.
    auto matchRoute=route(*decode("T6IX1 joinok ABC123 0 28960 match direct"),"ABC123","192.0.2.1");
    auto relayLobby=route(*decode("T6IX1 joinok ABC123 0 28960 lobby relay"),"ABC123","192.0.2.1");
    assert(matchRoute && relayLobby);
    assert(!routeRefusal("lobby",*lobby) && !routeRefusal("match",*matchRoute));
    assert(routeRefusal("match",*lobby) && routeRefusal("lobby",*matchRoute) && routeRefusal("loading",*matchRoute));
    assert(routeRefusal("lobby",*relayLobby)->find("relay")!=std::string::npos);
    assert(routeRefusal("match",*lobby)->find("changed state")!=std::string::npos);
    // Match joins check the playlist's maps and modes, whatever state the row claimed.
    Playlist ffa{"ffa",{"dm"},{"mp_la"}};
    assert(!playlistMembershipRefusal({{"mapname","mp_la"},{"gametype","dm"}},ffa));
    assert(playlistMembershipRefusal({{"mapname","mp_socotra"},{"gametype","dm"}},ffa));
    assert(playlistMembershipRefusal({{"mapname","mp_la"},{"gametype","tdm"}},ffa));
    assert(playlistMembershipRefusal({{"mapname","mp_la"}},ffa) && playlistMembershipRefusal({},ffa));
    // Project Kennel gate, listing stage (before any playlist is fetched): current k9, legacy party playlist,
    // and a row that says nothing about either a playlist or a game type.
    assert(!kennelListingRefusal({{"gametype","tdm"}}));
    assert(kennelListingRefusal({{"gametype","k9"}}) && kennelListingRefusal({{"gametype","K9"}}));
    assert(!kennelListingRefusal({{"gametype","k99"}}) && !kennelListingRefusal({{"gametype","k"}}));
    assert(kennelListingRefusal({{"mm","party"},{"gametype","gun"}}));
    assert(kennelListingRefusal({{"mm","party"},{"mmrev",""},{"gametype","gun"}}));
    assert(!kennelListingRefusal({{"mm","party"},{"mmrev","f7ca7aef944f6a18"},{"gametype","gun"}}));
    assert(kennelListingRefusal({}) && kennelListingRefusal({{"gametype",""}}) && kennelListingRefusal({{"mm",""},{"mmrev",""}}));
    assert(!kennelListingRefusal({{"mm","ffa"},{"mmrev","f7ca7aef944f6a18"}})); // the playlist decides
    // Final decision: a server with a playlist is refused unless its verified playlist is given and lists no k9.
    Playlist partyModes{"party",{"gun","oic","sas","k9"},{"mp_la"}},soloModes{"ffa",{"dm"},{"mp_la"}};
    const Info partyInfo{{"mm","party"},{"mmrev","f7ca7aef944f6a18"},{"gametype","gun"}};
    const Info soloInfo{{"mm","ffa"},{"mmrev","f7ca7aef944f6a18"},{"gametype","dm"}};
    assert(kennelRefusal(partyInfo,nullptr) && kennelRefusal(soloInfo,nullptr));
    assert(kennelRefusal(partyInfo,&partyModes));
    assert(!kennelRefusal(soloInfo,&soloModes));
    assert(kennelRefusal(soloInfo,&partyModes));                 // not the playlist the server named
    assert(kennelRefusal({{"mm","ffa"},{"mmrev","f7ca7aef944f6a18"},{"gametype","k9"}},&soloModes));
    assert(kennelRefusal({{"mm","party"},{"gametype","gun"}},&soloModes)); // party without a revision
    assert(!kennelRefusal({{"gametype","tdm"}},nullptr) && kennelRefusal({{"gametype","k9"}},nullptr));
    assert(!kennelRefusal({{"mm",""},{"gametype","tdm"}},nullptr));
    assert(kennelRefusal({},nullptr) && kennelRefusal({{"mm",""},{"mmrev",""},{"gametype",""}},nullptr));
    assert(kennelRefusal({},&soloModes));
    // NDIR record, session info and guest netadr for 192.0.2.7:28960 (the party prober forces port 0x1370 = 4976 on a host).
    const uint8_t ip[4]={192,0,2,7};
    const uint8_t ndirExpected[11]={'N','D','I','R',1,192,0,2,7,0x20,0x71};
    uint8_t ndir[kNdirSize];buildNdir(ndir,ip,28960);
    assert(!memcmp(ndir,ndirExpected,sizeof ndirExpected) && !ndir[11] && !ndir[36]);
    uint8_t parsedIp[4]={};uint16_t parsedPort=0;
    assert(parseNdir(ndir,parsedIp,parsedPort) && !memcmp(parsedIp,ip,4) && parsedPort==28960);
    uint8_t bad[kNdirSize];
    memcpy(bad,ndir,sizeof bad);bad[4]=2;assert(!parseNdir(bad,parsedIp,parsedPort));
    memcpy(bad,ndir,sizeof bad);bad[9]=bad[10]=0;assert(!parseNdir(bad,parsedIp,parsedPort));
    memcpy(bad,ndir,sizeof bad);memset(bad+5,0,4);assert(!parseNdir(bad,parsedIp,parsedPort));
    uint8_t zero[kNdirSize]={};assert(!parseNdir(zero,parsedIp,parsedPort));
    const uint8_t infoExpected[8]={192,0,2,7,0x20,0x71,'T','6'};
    uint8_t info[kSessionInfoSize];buildSessionInfo(info,ip,28960);
    assert(!memcmp(info,infoExpected,sizeof infoExpected) && !memcmp(info+8,ndir,kNdirSize) && !info[0x2d] && !info[0x3c]);
    const uint8_t adrExpected[6]={192,0,2,7,0x70,0x13};
    uint8_t adr[kNetadrSize];buildNetadr(adr,ip,kPartyDirectPort);
    assert(!memcmp(adr,adrExpected,6) && le32(adr+8)==4 && le32(adr+12)==4 && adr[16]==0x57 && adr[17]==4);
    assert(adr[4]==0x70 && adr[5]==0x13);
    // Party join request: retail layout in, UNC host layout out.
    std::vector<uint8_t> body={0xff,0xff,0xff,0xff};
    for(char c:std::string("2joinParty"))body.push_back(uint8_t(c));
    body.push_back(0);
    assert(body.size()==15);
    for(uint32_t word:{kPartyNetcode,kRetailNetFields,0xbbbb0002u})for(int i=0;i<4;++i)body.push_back(uint8_t(word>>(8*i)));
    for(int i=0;i<8;++i)body.push_back(0);                      // Int64 the host discards
    body.push_back(0xff);body.push_back(0);body.push_back(0);   // mode byte, ping short
    for(int i=0;i<4;++i)body.push_back(0);                      // changelist the retail build writes (0 in the image)
    body.push_back(1);body.push_back(1);                        // sub-party count, used local clients
    auto original=body;
    assert(rewriteJoinParty(body.data(),body.size(),kRetailNetFields));
    assert(le32(&body[19])==kRetailNetFields && le32(&body[38])==kPartyChangelist && le32(&body[23])==0xbbbb0002u);
    assert(body[15]==original[15] && body[35]==0xff && body[42]==1);
    body=original;assert(rewriteJoinParty(body.data(),body.size(),kHostNetFields));
    assert(le32(&body[19])==kHostNetFields && le32(&body[38])==kPartyChangelist);
    body=original;assert(!rewriteJoinParty(body.data(),body.size(),123));
    body=original;putLe32(&body[19],71093125);assert(!rewriteJoinParty(body.data(),body.size(),kRetailNetFields));
    body=original;putLe32(&body[15],0x82a);assert(!rewriteJoinParty(body.data(),body.size(),kRetailNetFields));
    body=original;body[14]=1;assert(!rewriteJoinParty(body.data(),body.size(),kRetailNetFields));
    body=original;body[4]='9';assert(!rewriteJoinParty(body.data(),body.size(),kRetailNetFields));
    body=original;assert(!rewriteJoinParty(body.data(),26+15,kRetailNetFields));
    body=original;memcpy(&body[5],"connect  ",9);assert(!rewriteJoinParty(body.data(),body.size(),kRetailNetFields));
    assert(!rewriteJoinParty(body.data(),3,kRetailNetFields));
    // Identity: the platform tag is "ios" and the player id is exactly 16 lowercase hex digits.
    {
        const unsigned char bytes[8]={0x00,0x1f,0xa0,0xff,0x10,0x02,0xbc,0xde};
        const std::string id=installIdFromBytes(bytes);
        assert(id=="001fa0ff1002bcde" && installIdValid(id));
        const unsigned char zero[8]={0,0,0,0,0,0,0,0};
        assert(installIdFromBytes(zero)=="0000000000000000" && installIdValid(installIdFromBytes(zero)));
        // The old 32-hex UUID identity, uppercase, short, long, non-hex and empty are all not a valid id (a new one is made).
        for(const char *bad:{"0123456789abcdef0123456789abcdef","001FA0FF1002BCDE","001fa0ff1002bcd","001fa0ff1002bcdef","001fa0ff1002bcdg","","- 1fa0ff1002bcde"})
            assert(!installIdValid(bad));
        // It is accepted on the wire, and the request carries the platform tag ios in the list request (join has no platform field).
        assert(listRequest("-","mp",id)=="T6IX1 list - * * mp "+id+" ios");
        assert(listRequest("-","*",id)=="T6IX1 list - * * * "+id+" ios");
        assert(joinRequest("cookie","ABC123",false,id)=="T6IX1 join cookie ABC123 direct "+id);
        assert(joinRequest("cookie","ABC123",true,id,"4321")=="T6IX1 join cookie ABC123 relay "+id+" 4321");
        const std::string list=*listRequest("-","mp",id);
        assert(list.size()>=4 && list.substr(list.size()-4)==" ios");
    }
    puts("UNC wire codec: PASS");
}
