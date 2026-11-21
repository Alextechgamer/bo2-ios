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
// Project Kennel (gametype k9) needs content this client does not have. A server must be refused when its
// current gametype is k9, when its playlist (verified) can run k9, or when it advertises the legacy "party"
// playlist without a revision (the built-in party playlist includes k9). No source lets a client decline one
// mode of a playlist, so a playlist that lists k9 is refused entirely. Returns the reason to show.
std::optional<std::string> kennelRefusal(const Info &info,const Playlist *verified=nullptr);
std::optional<std::string> playlistRequest(const std::string &cookie,const std::string &nonce);
std::optional<std::string> listRequest(const std::string &cookie,const std::string &mode,const std::string &uid);
std::optional<std::string> joinRequest(const std::string &cookie,const std::string &id,bool relay,const std::string &uid,const std::string &pin="");
}
