# UNC multiplayer and server discovery

The launcher has a **UNC Servers** browser with Multiplayer/Zombies filters, population,
map, game type, host platform and lock indicators. It reads UNC's public HTTPS directory.
Refresh is manual or every 30 seconds while visible; leaving the browser or backgrounding
the app cancels its request. Failed refreshes retain the previous list with a stale warning.

**Browsing is implemented; native Multiplayer joining is experimental.** A Mac iOS
simulator has spawned and moved in a public Android-hosted UNC match. This does not
establish phone performance, every host platform, lobby transitions or relay support. Builds whose
Multiplayer runtime exports the UNC entry points offer experimental joining for non-full
Multiplayer matches, including private (PIN-protected) servers. Other builds remain browse-only. Zombies and modded matches are not supported yet. Steam and the existing private-server option remain separate launcher paths.
The browser does not use Steam credentials or tickets.

## Private (PIN) servers

A host can make its UNC server private by setting a 4-digit PIN. The directory then lists the server
with a lock (a lock mark in the list) and withholds its address; the directory only hands out the route
after it has checked the PIN. The PIN is checked only by the UNC directory, in its `join` request. The
game's own join does not check it again, so there is nothing PIN-related to do after the route is ready.

To join one: tap the locked row in the UNC list, choose a player name and enter the PIN in the secure
number field, then tap Join. Cancel returns to the list without sending anything. The same prompt and
join code serve a server that is in a match and one that is in its lobby (lobby joining is still
unproven on a device and stays behind its own build switch).

What the app does with a PIN, following the reference client:

- A PIN is exactly four digits (0-9). Anything else is rejected before it is sent.
- The directory's `join` carries the PIN as its last word, and only the `join` carries it. The app sends
  it at most twice for one attempt (a re-send after 3 seconds covers a lost packet; the reference client
  sends up to four times, one second apart).
- `badpin` (wrong PIN): the app asks again, over the running game, and starts a new request when you
  enter another PIN. It never retries a PIN by itself. A lost packet is re-sent once, no sooner than
  three seconds later, because the directory counts every PIN it receives.
- `pinlock` (too many wrong PINs): the join stops with the directory's message. Wait, then select the
  server again. The lock-out time is the directory's decision; the app does not know or enforce it.
- `locked` (a PIN is needed and none was sent, for example the server became private after the list was
  loaded): the app asks once for the PIN. A `locked` answer to a request that did carry a PIN stops the join.
- Cancelling the prompt that appears after a refusal ends the join and returns to the server list with
  that reason (see "Switching servers without restarting").
- All the other refusals still apply to a private server first: Zombies, mods, protocol mismatch, Project
  Kennel (k9), full servers, and a row that no longer matches the server's state.

The wrong-PIN prompt appears after the game has loaded, because the route request runs once the game is
up (nothing is sent to the game until a route is ready, so asking again is safe).

The PIN is never stored. It lives in memory only for the join in progress: not in files, user defaults or
the Keychain, and it is cleared once the request is sent, when the join ends, and when the game exits.
It is not written to the run log or the system log: the log lines on the join path name only the
step reached and, for a refusal, the directory's short code. Any text the directory sends back with a
refusal is shown to you with the PIN masked. Any refusal ends the request, so a refused PIN is never sent again.

Not done compared with the reference client: it remembers a PIN per server for the rest of the session
and re-sends it when rejoining a lobby after a match; this app asks again each time. The directory also
accepts a PIN on its `mod` request, which this app does not use because mod servers are refused.

## How the other ports connect

Offline inspection of the Android v2.3.0-beta client established a separate UDP indexer
protocol, `T6IX1`. The Switch 0.3.4 executable contains the same request formats and
indexer hostname; its complete behavior has not been independently traced.

The Android join path requests a route, polls the result, checks matchmaking/playlist
metadata and mod requirements, obtains the destination, and punches NAT for a direct
route. It then dispatches the game's `join` or `connect` path. Relay handling is separate.
The web directory contains neither those routes nor the full compatibility metadata.

The experimental native resolver obtains its own per-install player id (16 lowercase hex digits from
`SecRandomCopyBytes`, kept in the app's private defaults, never logged; see "Identity"), exchanges the
indexer's cookie, rechecks server metadata and requests a direct or relay route. It
performs a bounded, nonce-checked NAT punch exchange for direct routes and retains
the same UDP socket for the game transport. It does not reuse a Steam session.
The protocol parser checks bounds, sender, selected server ID and route metadata.
For playlist-backed matches, it fetches the advertised playlist revision and checks the
profile, map and game type before joining. Mod requirements remain unsupported.

**Relay fallback for match joins (written, not yet built or tried on a phone).** A player on the same
network as the host is given the host's public address by the directory, which is also the player's own public
address, and most home routers do not loop such traffic back (no NAT hairpin). The punch then goes
unanswered and the game's connect probes (`getchallenge`) never get a reply. Same-network hosts therefore usually
need the relay. (A shared public address does not always mean a shared network: carrier-grade NAT looks the same.)
A host on Wi-Fi or a wired network also lists its own network address as `laddr` (a private IPv4 address and the port of its game
socket; never on cellular, `BO2_UNC_LADDR=0` turns it off). The directory can hand that address to a guest with the same public
address; the host then moves the still-unanswered direct route to the private address the guest's first packet comes from. A route
that was already answered, a relay route and a player are never moved.
The reference client gives the direct way 8 seconds of probes and then asks the indexer once more with `relay`;
this app does the same from the transport (`ios/UNCRelay.h`, `ios/UNCTransport.cpp`):

- The watch applies to a direct match route whose NAT punch was not acknowledged. It starts at the first
  `getchallenge` the game sends. When at least 3 probes went out, 8 seconds passed and not one datagram has
  come from the host (any datagram ends the watch for good), the direct way has failed. Lobby joins and
  non-UNC play are never watched.
- Exactly one fallback is made per join. The transport holds all traffic and hands the app a duplicate of the
  route's UDP socket. The app repeats the whole route request on that same socket (cookie, listing, playlist,
  every gate again: mods, protocol, Kennel, state mismatch) but asking for `relay`, and sends the PIN again
  for a private server. A wrong PIN was already refused on the first request, so no fallback follows a PIN
  refusal; a good PIN costs no further attempt. The PIN is held in memory until the join, including its
  fallback, is finished and is never logged.
- `joinok ... relay` with address `0` is the indexer's own address; an explicit address is a regional relay.
  The returned port is kept. A direct `joinok` (a late duplicate of the first answer) is ignored, an address
  that cannot be a relay (unspecified, loopback, multicast, reserved) is refused, and nothing else can change
  the route: the transport accepts replies only from the one endpoint it sends to.
- The relay is a plain forwarder: the game's datagrams are sent unchanged (same framing and checksum, no relay
  token) to the relay endpoint, from the same socket. The game is not told: it keeps addressing the host, the
  transport swaps the wire endpoint, and the game's own connect retries carry on over the relay. Nothing is
  restarted and no second `connect` is issued.
- `norelay` ends the fallback with "A UNC relay slot could not be obtained for this server. Try another
  server, or ask its host to make it reachable (for example by forwarding its port)." The direct attempt keeps
  running until the game gives up. The match fallback rejects a route that has switched to a lobby.
- Log lines: `direct route got no reply, trying relay`, `relay route ready` (the route request),
  `relay route installed`, then `relay route answered` or `relay route got no reply either`.

**Lobby joins (written, not yet built or tried on a phone).** A host in its lobby is joined through the
translated client's own party join (joinParty, partyaccept, memberJoin, party state), not a connect
command. The runtime needs the Multiplayer hooks listed in the commit "Join a UNC lobby through the retail
party prober"; the packager only enables it when `bo2_unc_join_lobby` and `bo2_unc_lobby_poll` are exported.
Starting the match from the lobby is not handled yet. Project Kennel (gametype k9) is refused: a server whose
current game type is k9, whose playlist lists k9, that advertises the legacy party playlist without a
revision, or that names neither a playlist nor a game type cannot be joined, because the k9 game content is
not installed and a client cannot decline a single mode of a playlist. Every check fails closed: a server with
a playlist is refused unless that playlist was fetched and verified. This applies to match joins as well:
**a match on a playlist that lists k9 is also refused, until Kennel is integrated (that is intended).**
A directory row whose state (lobby or match) disagrees with the state the route reports is refused with
"The server changed state"; a match join on a playlist always repeats the playlist map and game type check (a match without a playlist has none to check); a lobby can use a relay endpoint returned by the initial lookup.
Live directory, playlist and route resolution have passed; this does not establish game compatibility.

A lobby join has a defined end (`ios/UNCLobby.h`): requested, started once by the guest, joining, established
once the host answers `partyaccept`, and ended on every outcome. A host that answers `partyJoinFailed`, a join
the guest never starts (30 s), a host that does not accept (30 s) and an established lobby whose host goes quiet
(30 s) end it with a reason the launcher shows; so does the user leaving. Ending closes the route, so UNC stops
being active (the UNC-gated hooks and the lobby-only hooks stop applying), and the session and game mode bits
the start flipped are put back on the guest UI thread. The only frontend disconnect the join ignores is the one
issued before the join request is out (while the route waits for the guest, and inside the guest's own start
calls): the frontend tears down what it had there. Any later disconnect is the user leaving the lobby and ends
the join. While a lobby join is in progress, game traffic goes only to the route's host (in its real port and in
the retail form with port 0x1370); datagrams to other internet addresses, such as members the host names, are
dropped and logged, and the host's replies are always stamped with the retail form of its address. The 30 s
limits and the rule about which disconnect to ignore have not been tried on a device.

The transport reproduces the retail three-byte routing header and two-byte checksum.
Socket tests cover ownership, framing, checksum rejection and fallback to the original
transport when UNC is inactive or the destination is unrelated. The native session
resolver compiles for the simulator and has obtained a live route on macOS.

Live tests have received `infoResponse`, `challengeResponse`, `connectResponse` and
`statresponse`; a server accepted the simulator's connection and stats. The live
Android-hosted test then reached class selection, spawned with a weapon and HUD, and
continued receiving server messages and rendering while movement input was exercised. The tested Android client
advertises `71093125`, while retail computes `1437611153`. Offline comparison found
matching current field tables and all 44 party fields. Emulating Android's checksum
routine twice over unchanged tables reproduced both values: its first call loses the
CRC seed while initializing the CRC table. The experimental adapter supports this
specific handshake compatibility case only when the directory expects it and the
game supplies the known retail checksum. Unknown schemas are rejected.

The next observed failure was map/config-string validation before any match fastfile
loaded. The experimental adapter now prepares map-layout client memory and delivers
the retail map-loading notification after stats acknowledgement, using validated map
and game-type metadata from the selected server. Map/config-string checks remain enabled.
Initial tests loaded a map but repeatedly restarted or froze in client scripts. Tracing
identified two direct-join setup failures: map initialization cleared the parsed server ID,
and loading deactivated the local-player slot. The adapter now preserves the already-parsed
ID only at the verified empty-configstring call site and prepares the in-game UI/player
slot while loading. Packet timing is refreshed only for an original, accepted, advancing
server message from the selected peer on the same connection. The Plutonium-specific
gamestate format and Lua bytecode replacement remain disabled for UNC.

The launcher checks that the selected map fastfile is present before joining and rechecks
the resolved map before handoff. This checks presence, not file integrity. For Multiplayer,
Nuketown installed status requires both existing Steam ownership of DLC 219091 and its
local map fastfile; local files alone never establish ownership.

NAT punching has been exercised against an Android host. A Switch host reached an active
world in an earlier build, but a playable Switch-hosted spawn has not been retested with
the final setup fixes. An iOS simulator joined an Android-hosted Multiplayer waiting room through
the relay after the direct route timed out. The game showed the host, another player and the
iOS client together before the match started. Zombies and round-to-lobby transitions still
need implementation or live verification. The Multiplayer disconnect hook now closes the
UNC socket and clears peer, pending-map and checksum state after retail disconnect cleanup.
It preserves only the initial console-connect reset before the first packet; later connects
require a fresh route. Guest exit also releases the route. Socket tests cover delayed old-host
packets, route reuse and fallback to the original transport after cleanup.
The launcher still starts one game runtime per process: switching between UNC servers no
longer needs a restart (below), but switching to Steam play or another mode does, and in-game
provider switching is not implemented.

## Validation

The standalone Foundation tests cover directory decoding, malformed/oversized responses,
numeric fields, duplicate IDs, streaming size enforcement and stale/cancelled callbacks.
On a Mac, from the repository root:

```sh
clang -Werror -fobjc-arc -framework Foundation -Iios \
  ios/UNCDirectory.m ios/tests/UNCDirectoryTests.m -o /tmp/bo2-unc-tests
/tmp/bo2-unc-tests

clang++ -std=c++17 -Wall -Wextra -Werror -Iios \
  ios/UNCProtocol.cpp ios/tests/UNCProtocolTests.cpp -o /tmp/bo2-unc-protocol-tests
/tmp/bo2-unc-protocol-tests

clang++ -std=c++17 -Wall -Wextra -Werror -Iios/tests/unc-transport-stub \
  ios/UNCTransport.cpp ios/tests/UNCTransportTests.cpp -o /tmp/bo2-unc-transport-tests
/tmp/bo2-unc-transport-tests

clang++ -std=c++17 -Wall -Wextra -Werror -Iios/tests/unc-transport-stub \
  ios/UNCTransport.cpp ios/tests/UNCTransportLobbyTests.cpp -o /tmp/bo2-unc-transport-lobby-tests
/tmp/bo2-unc-transport-lobby-tests

clang++ -std=c++17 -Wall -Wextra -Werror -Iios/tests/unc-transport-stub \
  ios/UNCTransport.cpp ios/tests/UNCTransportRelayTests.cpp -o /tmp/bo2-unc-transport-relay-tests
/tmp/bo2-unc-transport-relay-tests

clang++ -std=c++17 -Wall -Wextra -Werror -Iios \
  ios/tests/UNCRelayTests.cpp -o /tmp/bo2-unc-relay-tests
/tmp/bo2-unc-relay-tests

clang++ -std=c++17 -Wall -Wextra -Werror -Iios \
  ios/tests/UNCLobbyTests.cpp -o /tmp/bo2-unc-lobby-tests
/tmp/bo2-unc-lobby-tests

clang++ -std=c++17 -Wall -Wextra -Werror -Iios \
  ios/tests/UNCPunchTests.cpp -o /tmp/bo2-unc-punch-tests
/tmp/bo2-unc-punch-tests

clang++ -std=c++17 -fobjc-arc -Wall -Wextra -Werror -framework Foundation -framework Security -Iios \
  ios/UNCSession.mm ios/UNCProtocol.cpp ios/tests/UNCSessionTimeoutTests.mm \
  -o /tmp/bo2-unc-session-tests
/tmp/bo2-unc-session-tests
```

The match host (listing, route table, browser ping answer, same-router rule) has its own runner, which needs only the command line tools:
`sh ios/tests/run_unc_host_tests.sh`.

`ios/tests/UNCBrowserUITests.swift` is an XCTest UI test for a launcher host target. It
allows an empty or unavailable directory. It covers browser navigation, filters,
background/resume, dismissal/reopening, Steam play menus and the signed-out Game Files
path. These navigation checks do not establish a fresh Steam sign-in or live-match result.

Reference releases: [Android](https://github.com/SoldadoGhost/T6Requiem-APK/releases/tag/v2.3.0-beta),
[Switch](https://github.com/HDErick/BO2-Requiem-NX/releases/tag/0.3.4),
[UNC directory](https://unc-bo2.fun/).

## Switching servers without restarting

The first join of a launch starts the game; every later join runs inside the same process. One method
(`runUNCJoin:` in `ios/FullGame.m`) is the join sequence for both: resolve a route (asking for a PIN when the
server refuses one), start the transport route, queue the game's `connect`. Every join, cancel and the end of the
game raises a generation number, and each continuation of an older join (resolve, PIN prompt, relay watcher, lobby
poll, timers) checks it and does nothing, so a stale step cannot act on a newer join.

- **Servers control.** A small "Servers" button (top right) is shown only while the game's client connection
  state says it is at its menu: not while connecting, loading or in a match, and not while a join or search is
  running or the list is open. It opens the same server list. The player name cannot change in a running game (it
  is read once at launch), so the name field is shown locked.
- **Leaving.** From a match or a load the launcher queues the game's own `disconnect`, waits up to 20 s for the
  client state to be back at the menu (`UNCFlow.h`, `LeaveWatch`), stops the transport route (every start, map and
  format call refuses while a route is open), waits about 4 s for the frontend, and then joins. The 10 s launch delay
  and the menu key press belong to the first start only. A lobby the player sits in is left with the same
  `disconnect` (unverified on a device).
- **Joined or failed.** A match join has worked when the client state reaches active; it failed when the transport's
  route (`bo2_unc_active`) closes before that (the game's own disconnect closes it), the client never started
  connecting within 30 s, or took over 150 s to load on a runtime without route status (`JoinWatch`). The route, not the client state, is the failure
  signal because the frontend may pass through states that look like the menu during a healthy join; only a runtime
  without that export falls back to "back at the menu after progress". A failed or cancelled join (including cancelling the PIN prompt and Cancel on the notice) returns to
  the server list with the reason; nothing needs an app restart. A build whose runtime has no state word falls back
  to the earlier "connect queued" behaviour.
- **Connection state values.** The reference client names disconnected 0, challenging 5 and active 10; the
  runtime's hooks treat 6 to 9 as loading. The launcher takes 0 to 2 as "at the menu", 3 to 9 as connecting or loading and 10
  as in the match, and also counts the game as at its menu when the route is closed and the client is not in a match
  (so the Servers control does not depend on which value the menu idles at). These are unverified on a device: every
  transition is logged as `[unc-flow] client state A -> B` and `[unc-flow] route open/closed`.

## Find Match (Quick Join)

The server list has a **Find Match** button: choose a mode and the launcher picks a server. It never hosts; with no
suitable server it says "No open <mode> servers right now."

- **Modes.** Team Deathmatch (`tdm`), Free-for-All (`dm`) and Objective (`dom`, `hq`, `koth`, `sd`, `dem`, `ctf`,
  `conf`), as the reference client's Find Match groups them, plus one entry for any other plain game type present in
  the list. Party Modes (`gun`, `sas`, `shrp`, `oic`, `k9`) and Zombies are never offered or picked.
- **Rule** (`ios/UNCQuickJoin.h`, unit-tested). Multiplayer only; game type in the chosen mode; not private (locked),
  not full, not modded, and not refused by any gate a manual join has (Project Kennel / k9, a missing game type, a
  map that is not installed, a state the app cannot join); a row naming the party playlist is out. Running
  matches come before lobbies, the most players first (a game is going and there is still room); lobbies are tried
  only when lobby joining is enabled in the build.
- **Attempts.** At most 3 servers are tried in all, with a visible "Searching for <mode>... (try n of 3)" notice and
  Cancel. A server that refuses or fails (including one that needs a PIN or is modded in a way only the join can
  see) counts as an attempt and the next one is tried. A search never stops to ask for a PIN.
- The list data carries no playlist id or mod flag in most rows; the optional `mm` and `mod`/`modded` fields are used
  when present. Everything else is enforced when the route is resolved (the playlist and Kennel checks run again).

## Staying with the same server

When a match join is established the launcher watches for the client dropping to the menu. If every sign says the
match ended, it looks for the same server in the public list and rejoins it once, with a visible "Rejoining <name>...
waiting for its next match" notice and Cancel.

- **Decision** (`rejoinVerdict` in `ios/UNCFlow.h`, unit-tested). The end of the session is the route closing. Rejoin
  only when: the client really reached the match and was in it at least 20 s; the launcher did not end it (a switch,
  Cancel); the game's log shows no kick or timeout text; the session end came from a verified match-end caller and the transport
  heard the host within 4 s of the drop. The launcher permits up to three automatic rejoins per manual join.
- **Caller calibration.** Set `BO2UNCServerDrivenCallers` only for addresses confirmed to identify normal match
  ends on the current runtime. Compare the disconnect log for match end, kick and pause-menu leave before enabling
  an address. A caller shared with another kind of disconnect cannot identify a match end. Unknown callers and
  known leave callers suppress rejoin. A switch that observes the game's disconnect records its caller in
  `BO2UNCLeaveCallers`. Missing session log text also suppresses rejoin.
- **Wait.** After at least 10 s (the host needs time to return to its lobby), the public HTTPS list is read every 5 s for
  up to 60 s (never UDP joins: each PIN join counts at the indexer). The one attempt is made when the server is listed
  in a match (or a lobby, if lobby joining is enabled), not full and passing every gate. A server that vanishes, stays
  full, becomes unjoinable or does not start another match within 60 s ends the wait with the reason, back at the list.
  The indexer's row can lag the host by a heartbeat, so an attempt on a stale "match" row can fail: that is the one attempt.
- **Stops** at once on Cancel, on opening the list (Servers), on a kick or a refusal, or when the game ends.
- **PIN.** A private server's PIN is kept in memory for this stay only, never written to disk or logged. It is cleared when
  the player leaves, cancels, opens the list, is kicked, the rejoin is given up, or the app closes. The PIN is asked
  for again only if the server refuses it.
- **Unverified.** The disconnect reason strings of this game are not documented here. The launcher reads the end of the
  run log for `kick`/`banned`/`timeout` text, and the caller address is the only other discriminator. The first device
  test must capture the `[unc-game] session ended by a disconnect from 0x... (host ...)` and `[unc-flow] ...` lines
  for a match end, an in-game Leave, a console `disconnect` and a kick, so the caller table in `UNCFlow.h`
  (`CallerTable.serverDriven`) can be filled in.

## Identity

The indexer's `<uid>` is this install's player id: 16 lowercase hex digits drawn with `SecRandomCopyBytes`, stored under
`BO2UNCInstallID` in the app's private defaults, never derived from a device or account identifier and never logged.
A stored value that is not exactly 16 lowercase hex digits (the 32-digit id of earlier builds, or anything a launch
argument put there) is replaced by a new id on first use, and the old key is removed. If the system's generator fails there
is no id and the request is not made. The platform tag is `ios` (the list request ends `... <mode> <uid> ios`; the join
request has no platform field and the launcher sends no presence `hello`). The server list shows `ios` as iPhone.

Native build needs: Security.framework (for `SecRandomCopyBytes`) and, in the runtime, the exports
`bo2_unc_last_disconnect` (new), `bo2_unc_active`, `bo2_unc_stop`, `bo2_cmd_queue` and `bo2_g_base`; the launcher copes with `bo2_unc_active` or the state word being absent. The headers `UNCQuickJoin.h` and `UNCFlow.h` are staged with the app sources.
