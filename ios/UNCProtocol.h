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
// The answer to the one relay fallback request: only a joinok that says relay, with an endpoint a relay can really be
// at (the indexer's own address, which route() fills in for address 0, or an explicit one), answers it. A direct
// joinok (a late duplicate of the first request on the shared socket) and a joinok for a special-purpose address
// (unspecified, loopback, multicast or reserved) do not.
bool relayAnswer(const Route &route);
std::optional<std::string> playlistRequest(const std::string &cookie,const std::string &nonce);
std::optional<std::string> listRequest(const std::string &cookie,const std::string &mode,const std::string &uid);
// pin is "" (none) or a valid PIN (see pinValid); anything else is rejected, so a malformed PIN is never sent.
std::optional<std::string> joinRequest(const std::string &cookie,const std::string &id,bool relay,const std::string &uid,const std::string &pin="");
// A private server's PIN is exactly four ASCII digits (the indexer's own rule; nothing else is accepted on the wire).
bool pinValid(const std::string &pin);
// The install player id sent as <uid>: exactly 16 lowercase hex digits (8 random bytes, as the reference client's
// MakeUid writes them). It names this install only; it is never derived from a device or account identifier.
bool installIdValid(const std::string &id);
// The id for 8 random bytes. The caller draws them from the system's secure generator (SecRandomCopyBytes).
std::string installIdFromBytes(const unsigned char (&bytes)[8]);
// The indexer's refusal "T6IX1 err <code> <text>". decode() caps a packet at 8 header words, and the text is free
// words, so a refusal is parsed from the raw bytes: only the code and the first line of text are kept (printable
// ASCII, at most 96 characters). Returns nothing when the bytes are not a refusal.
enum class PinRefusal {None,Required,Wrong,Locked};   // locked / badpin / pinlock
struct Refusal {std::string code,text;PinRefusal pin;};
std::optional<Refusal> refusal(const std::string &bytes);
// What to tell the player. Never contains the PIN: any occurrence of the PIN that was sent is masked in the server's text.
std::string refusalMessage(const Refusal &refusal,const std::string &sentPin="");
}
