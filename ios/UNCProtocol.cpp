#include "UNCProtocol.h"
#include <arpa/inet.h>
#include <algorithm>
#include <charconv>
#include <string_view>
namespace bo2unc {
namespace {
bool word(const std::string &s,size_t max) {
    return !s.empty() && s.size()<=max && std::all_of(s.begin(),s.end(),[](unsigned char c){return (c>='a'&&c<='z') || (c>='A'&&c<='Z') || (c>='0'&&c<='9') || c=='-' || c=='_';});
}
std::optional<unsigned> number(const std::string &s,unsigned max) {
    if(s.empty())return {};unsigned n=0;
    auto r=std::from_chars(s.data(),s.data()+s.size(),n);
    if(r.ec!=std::errc() || r.ptr!=s.data()+s.size() || n>max)return {};return n;
}
std::optional<Info> info(const std::string &s) {
    Info result;if(s.empty())return result;if(s[0]!='\\')return {};
    size_t pos=1;
    while(pos<s.size()) {
        auto end=s.find('\\',pos);if(end==s.npos)return {};
        std::string key=s.substr(pos,end-pos);pos=end+1;end=s.find('\\',pos);
        std::string value=s.substr(pos,end==s.npos?s.size()-pos:end-pos);
        if(!word(key,64) || value.size()>447 || result.size()>=64 || !result.emplace(key,value).second)return {};
        if(end==s.npos)break;pos=end+1;
    }
    return result;
}
bool ipv4(const std::string &s){in_addr address{};return inet_pton(AF_INET,s.c_str(),&address)==1 && address.s_addr!=0;}
bool revision(const std::string &s) {
    return s.size()==16 && std::all_of(s.begin(),s.end(),[](unsigned char c){return (c>='0'&&c<='9') || (c>='a'&&c<='f');});
}
}
std::optional<std::string> playlistRequest(const std::string &cookie,const std::string &nonce) {
    if(!word(cookie,23) || !word(nonce,23))return {};
    return "T6IX1 playlists2 "+cookie+" "+nonce;
}
std::optional<Playlist> playlist(const Packet &p,const std::string &nonce,const std::string &expectedRevision) {
    if(!word(nonce,23) || !revision(expectedRevision) || p.fields.size()!=5 || p.fields[0]!="playlist2" ||
       p.fields[1]!=nonce || p.fields[2]!=expectedRevision)return {};
    auto index=number(p.fields[3],31),count=number(p.fields[4],32);
    if(!index || !count || !*count || *index>=*count)return {};
    std::vector<std::string> lines;size_t pos=0;
    while(pos<p.body.size()) {
        auto end=p.body.find('\n',pos);lines.push_back(p.body.substr(pos,end==p.body.npos?p.body.size()-pos:end-pos));
        if(lines.size()>4)return {};if(end==p.body.npos)break;pos=end+1;
    }
    if(lines.size()!=4 || !word(lines[0],15) || lines[1].empty() || lines[1].size()>128)return {};
    auto csv=[](const std::string &text,size_t maxItem,size_t maxCount)->std::optional<std::vector<std::string>> {
        std::vector<std::string> result;size_t pos=0;
        do {
            auto end=text.find(',',pos);auto item=text.substr(pos,end==text.npos?text.size()-pos:end-pos);
            if(!word(item,maxItem) || result.size()>=maxCount || std::find(result.begin(),result.end(),item)!=result.end())return {};
            result.push_back(item);if(end==text.npos)break;pos=end+1;
        }while(pos<=text.size());
        return result;
    };
    auto modes=csv(lines[2],31,32),maps=csv(lines[3],63,64);
    if(!modes || !maps)return {};
    return Playlist{lines[0],std::move(*modes),std::move(*maps)};
}
namespace {
const char kennelReason[]="This lobby can run Project Kennel (k9), which needs game content this app does not have yet.";
std::string field(const Info &info,const char *key){auto it=info.find(key);return it==info.end()?std::string():it->second;}
bool isK9(const std::string &text){return text.size()==2 && (text[0]=='k' || text[0]=='K') && text[1]=='9';}
// Refusals every stage shares. The directory row is checked before a playlist is fetched, the joinok after.
std::optional<std::string> commonKennelRefusal(const Info &info) {
    const std::string mm=field(info,"mm"),gametype=field(info,"gametype");
    if(isK9(gametype))return std::string(kennelReason);
    // The built-in "party" playlist includes k9; only a revision names the playlist the host really runs.
    if(mm=="party" && field(info,"mmrev").empty())return std::string(kennelReason);
    // Without a playlist the game type is all there is to go on.
    if(mm.empty() && gametype.empty())
        return std::string("This server did not report its game type, so the app cannot tell whether it needs Project Kennel content.");
    return {};
}
}
std::optional<std::string> kennelListingRefusal(const Info &row) {return commonKennelRefusal(row);}
std::optional<std::string> kennelRefusal(const Info &info,const Playlist *verified) {
    if(auto refusal=commonKennelRefusal(info))return refusal;
    const std::string mm=field(info,"mm");
    if(mm.empty())return {};
    // A playlist that was not verified cannot be trusted to leave k9 out.
    if(!verified || verified->id!=mm || std::any_of(verified->modes.begin(),verified->modes.end(),isK9))
        return std::string(kennelReason);
    return {};
}
std::optional<std::string> playlistMembershipRefusal(const Info &info,const Playlist &playlist) {
    if(std::find(playlist.maps.begin(),playlist.maps.end(),field(info,"mapname"))==playlist.maps.end() ||
       std::find(playlist.modes.begin(),playlist.modes.end(),field(info,"gametype"))==playlist.modes.end())
        return std::string("The server's map or game type does not match its UNC playlist. Refresh and retry.");
    return {};
}
std::optional<std::string> routeRefusal(const std::string &rowState,const Route &route) {
    if((rowState=="lobby")!=route.lobby || (rowState!="lobby" && rowState!="match"))
        return std::string("The server changed state. Refresh the list and retry.");
    if(route.lobby && route.relay)return std::string("Joining a lobby through a relay is not supported yet.");
    return {};
}
bool relayAnswer(const Route &route) {
    in_addr address{};
    if(!route.relay || route.lobby || !route.port || inet_pton(AF_INET,route.ip.c_str(),&address)!=1)return false;
    const uint32_t ip=ntohl(address.s_addr);
    return (ip>>24)!=0 && (ip>>24)!=127 && (ip>>24)<224;
}
std::optional<Packet> decode(const std::string &bytes) {
    if(bytes.size()<7 || bytes.size()>1400 || bytes.compare(0,6,"T6IX1 ") ||
       std::any_of(bytes.begin(),bytes.end(),[](unsigned char c){return c<32 && c!='\n';}))return {};
    auto newline=bytes.find('\n');std::string header=bytes.substr(6,newline==bytes.npos?bytes.size()-6:newline-6);
    Packet result;size_t pos=0;
    while(pos<header.size()) {
        auto end=header.find(' ',pos);auto token=header.substr(pos,end==header.npos?header.size()-pos:end-pos);
        if(token.empty() || result.fields.size()>=8 || std::any_of(token.begin(),token.end(),[](unsigned char c){return c>126;}))return {};
        result.fields.push_back(token);if(end==header.npos)break;pos=end+1;if(pos==header.size())return {};
    }
    if(result.fields.empty())return {};
    if(newline!=bytes.npos)result.body=bytes.substr(newline+1);
    return result;
}
std::optional<Page> page(const Packet &p) {
    if(p.fields.size()!=4 || p.fields[0]!="servers")return {};
    auto n=number(p.fields[1],32),total=number(p.fields[2],32),count=number(p.fields[3],256);
    if(!n || !total || !count || !*n || !*total || *n>*total)return {};
    Page result{*n,*total,*count,{}};size_t pos=0;
    while(pos<p.body.size()) {
        auto end=p.body.find('\n',pos);std::string line=p.body.substr(pos,end==p.body.npos?p.body.size()-pos:end-pos);
        if(line.empty())return {};
        auto first=line.find(' '),second=first==line.npos?line.npos:line.find(' ',first+1);
        if(second==line.npos)return {};
        Server server{line.substr(0,first),line.substr(first+1,second-first-1),{}};
        auto fields=info(line.substr(second+1));
        if(!word(server.id,7) || !fields || server.address.empty() || server.address.size()>21)return {};
        server.info=std::move(*fields);result.servers.push_back(std::move(server));
        if(result.servers.size()>result.count)return {};
        if(end==p.body.npos)break;pos=end+1;
    }
    return result;
}
std::optional<Route> route(const Packet &p,const std::string &expectedID,const std::string &indexerIP) {
    if(p.fields.size()!=6 || p.fields[0]!="joinok" || p.fields[1]!=expectedID || !word(expectedID,7))return {};
    const auto ip=p.fields[2]=="0"?indexerIP:p.fields[2];auto port=number(p.fields[3],65535);
    if(!ipv4(ip) || !port || !*port || (p.fields[4]!="match" && p.fields[4]!="lobby") ||
       (p.fields[5]!="direct" && p.fields[5]!="relay"))return {};
    auto metadata=info(p.body);if(!metadata)return {};
    if(metadata->count("mods") && (*metadata)["mods"]!="0" && (*metadata)["mods"]!="1")return {};
    if((*metadata)["mm"].size()>15 || (*metadata)["mmrev"].size()>16 ||
       ((*metadata)["mm"].empty() && !(*metadata)["mmrev"].empty()))return {};
    return Route{expectedID,ip,static_cast<uint16_t>(*port),p.fields[4]=="lobby",p.fields[5]=="relay",std::move(*metadata)};
}
std::optional<std::string> listRequest(const std::string &cookie,const std::string &mode,const std::string &uid) {
    if(!word(cookie,23) || !word(uid,35) || (mode!="mp" && mode!="zm" && mode!="*"))return {};
    return "T6IX1 list "+cookie+" * * "+mode+" "+uid+" ios";
}
std::optional<std::string> joinRequest(const std::string &cookie,const std::string &id,bool relay,const std::string &uid,const std::string &pin) {
    if(!word(cookie,23) || !word(id,7) || !word(uid,35) || (!pin.empty() && !pinValid(pin)))return {};
    std::string request="T6IX1 join "+cookie+" "+id+(relay?" relay ":" direct ")+uid+(pin.empty()?"":" "+pin);
    if(request.size()>94)return {};return request;
}
bool pinValid(const std::string &pin) {
    return pin.size()==4 && std::all_of(pin.begin(),pin.end(),[](unsigned char c){return c>='0' && c<='9';});
}
bool installIdValid(const std::string &id) {
    return id.size()==16 && std::all_of(id.begin(),id.end(),[](unsigned char c){return (c>='0'&&c<='9') || (c>='a'&&c<='f');});
}
std::string installIdFromBytes(const unsigned char (&bytes)[8]) {
    static const char digits[]="0123456789abcdef";
    std::string id;id.reserve(16);
    for(unsigned char b:bytes){id.push_back(digits[b>>4]);id.push_back(digits[b&15]);}
    return id;
}
std::optional<Refusal> refusal(const std::string &bytes) {
    // Every packet that starts "T6IX1 err" is a refusal and ends the request, however odd its text: a refusal that
    // were ignored would leave the join (and its PIN) to be sent again. Odd bytes are replaced, an odd code is "unknown".
    static const std::string prefix="T6IX1 err";
    if(bytes.size()<prefix.size() || bytes.size()>1401 || bytes.compare(0,prefix.size(),prefix) ||
       (bytes.size()>prefix.size() && bytes[prefix.size()]!=' ' && bytes[prefix.size()]!='\r' && bytes[prefix.size()]!='\n'))return {};
    auto end=bytes.find('\n',prefix.size());
    std::string line=bytes.substr(prefix.size(),end==bytes.npos?bytes.npos:end-prefix.size());
    for(char &c:line)if(static_cast<unsigned char>(c)<32 || static_cast<unsigned char>(c)>126)c=c=='\r'?' ':'?';
    while(!line.empty() && line.front()==' ')line.erase(0,1);
    auto space=line.find(' ');
    Refusal result{line.substr(0,space),space==line.npos?std::string():line.substr(space+1),PinRefusal::None};
    if(!word(result.code,12))result.code="unknown";
    while(!result.text.empty() && result.text.front()==' ')result.text.erase(0,1);
    while(!result.text.empty() && result.text.back()==' ')result.text.pop_back();
    if(result.text.size()>96)result.text.resize(96);
    result.pin=result.code=="locked"?PinRefusal::Required:result.code=="badpin"?PinRefusal::Wrong:
        result.code=="pinlock"?PinRefusal::Locked:PinRefusal::None;
    return result;
}
std::string refusalMessage(const Refusal &refusal,const std::string &sentPin) {
    std::string text=refusal.text;
    if(pinValid(sentPin))for(size_t at=text.find(sentPin);at!=text.npos;at=text.find(sentPin,at+4))text.replace(at,4,"****");
    const std::string detail=text.empty()?std::string():" The server says: "+text;
    if(refusal.code=="locked")return "This server is private. Enter its 4-digit PIN.";
    if(refusal.code=="badpin")return "That PIN was not accepted. Enter it again."+detail;
    if(refusal.code=="pinlock")return "Too many wrong PIN attempts for this server, so it is not accepting joins from you for now. Wait, then try again with the right PIN."+detail;
    if(refusal.code=="noserver")return "That server is no longer listed. Refresh the list and pick another.";
    if(refusal.code=="rate")return "UNC is limiting join requests. Wait a few seconds, then try again.";
    if(refusal.code=="norelay")return "A UNC relay slot could not be obtained for this server. Try another server, or ask its host to make it reachable (for example by forwarding its port).";
    return "UNC refused the route request. The server may be full, unavailable or require a different client."+detail;
}
}
