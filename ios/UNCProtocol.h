#pragma once
#include <cstdint>
#include <map>
#include <optional>
#include <string>
#include <vector>
namespace bo2unc {
using Info=std::map<std::string,std::string>;
struct Packet {std::vector<std::string> fields;std::string body;};
struct Server {std::string id,address;Info info;};
struct Page {unsigned number,total,count;std::vector<Server> servers;};
struct Route {std::string id,ip;uint16_t port;bool lobby,relay;Info info;};
struct Playlist {std::string id;std::vector<std::string> modes,maps;};
std::optional<Packet> decode(const std::string &bytes);
std::optional<Page> page(const Packet &packet);
std::optional<Route> route(const Packet &packet,const std::string &expectedID,const std::string &indexerIP);
std::optional<Playlist> playlist(const Packet &packet,const std::string &nonce,const std::string &revision);
// Project Kennel (gametype k9) needs content this client does not have. Every check fails closed.
// kennelListingRefusal judges a directory row before any playlist is fetched: a k9 game type, the legacy "party"
// playlist without a revision (the built-in party playlist includes k9), or no playlist and no game type.
// kennelRefusal is the final decision, on the row's keys overlaid with the joinok's: a server with a playlist
// (mm) is refused unless the verified playlist for that id is given and lists no k9. No source lets a client
// decline one mode of a playlist, so a playlist that lists k9 is refused entirely. Returns the reason to show.
std::optional<std::string> kennelListingRefusal(const Info &row);
std::optional<std::string> kennelRefusal(const Info &info,const Playlist *verified);
// A running match must use a map and game type its verified playlist lists (a lobby's are whatever its host last picked).
std::optional<std::string> playlistMembershipRefusal(const Info &info,const Playlist &playlist);
// The directory row's state ("match" or "lobby") must agree with the joinok's lobby flag, and lobby joins need a direct route.
std::optional<std::string> routeRefusal(const std::string &rowState,const Route &route);
std::optional<std::string> playlistRequest(const std::string &cookie,const std::string &nonce);
std::optional<std::string> listRequest(const std::string &cookie,const std::string &mode,const std::string &uid);
std::optional<std::string> joinRequest(const std::string &cookie,const std::string &id,bool relay,const std::string &uid,const std::string &pin="");
}
