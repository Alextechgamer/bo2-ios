# UNC browser and crossplay integration

Status: proposed specification; design direction approved, implementation pending review.

## Outcome and constraints

Add a native UNC server browser and, once verified, joining compatible Multiplayer and Zombies sessions on other platforms. Success means a playable spawn with advancing snapshots, not merely fetching a directory or reaching a loading screen.

- Preserve existing Steam sign-in, ownership checks, tickets, downloads and official matchmaking.
- Preserve local play and the existing private-server path.
- Do not contact developers or post messages, issues or forum replies.
- Do not publish IPAs, downloaded client binaries, extracted game code, private responses or credentials. Implement original interoperability code rather than copying another port's implementation.
- Keep game data sourced from the user's own copy. No automatic mod downloads in the first integration.

## Evidence from other ports

The website uses HTTPS `/api/servers` and `/api/stats`. Observed directory fields are `id`, `hostname`, `mapname`, `gametype`, `mode`, `players`, `max`, `state`, `plat`, and `lock`. Addresses, ports and protocol compatibility fields are absent. The website refreshes every 30 seconds while visible. This API supports browsing but does not supply a verified join target.

Offline Android v2.3.0-beta analysis located UNC in `assets/guest/t6mp_guest.elf`. ARM64 disassembly establishes the call chain:

`NetDirect_StartIndexJoin` → `NetDirectIndex_RequestJoin` → `Ix_SendJoin` → `Ix_SendIndexer` → `Ix_Send` → `NetDirectSock_Send`.

The join request builder obtains a cookie, selects direct/relay, and formats a request using a server ID, identity-related field and optional PIN. A separate list request builder supplies version/checksum/mode and identity fields. Exact field semantics and reply validation are not yet fully reconstructed.

Android uses the indexer hostname `connect.unc-bo2.fun`; its address parser initializes the default port to 20800 (0x5140). The list and join builders use the `T6IX1` protocol marker. Switch 0.3.4's MP executable contains the same hostname and identical list/join format strings. This establishes a shared protocol family, not byte-for-byte equivalent client behavior or proven iOS compatibility. Switch's implementation has not yet been independently disassembled.

The Android client exposes polling, cancellation, direct-connection and relay-fallback paths. Its metadata includes game protocol and network-field checksum. Existing iOS private joining instead takes IPv4:port, probes `getinfo`, checks version/mode/active match, then uses Plutonium-specific settings/rules exchanges. That handshake must not be reused for UNC without evidence.

Research artifacts are retained outside this public repository. APK SHA256: `a434d2f6fe7c48ad57c5341689f797190cbb4edb6f8d0b3d86aa681db0e1f1b9`. Switch release archive SHA256: `d0fc651537213c9686876e2f9b1978e14c3c5638bf7ca2b181768670139910a1`.

## Architecture

### Native browser

Add a `UNC Servers` launcher action opening a separate UIKit controller. Display Multiplayer/Zombies filters, server name, map, population, host platform and a lock indicator. Show loading, empty, stale and failed-request states. Refresh manually and at most every 30 seconds while the browser is visible; stop requests on dismissal/backgrounding. HTTPS requests have a 10-second timeout, a 1 MiB response cap and a 1,000-record cap. Invalid records are rejected; strings are treated as data, not markup or game-console commands.

Use a dedicated directory client and typed record model. Retain unknown platform labels as unknown; do not impersonate Android or Switch. Display neither invented ping nor a compatibility badge derived only from the website fields. In the browser-only milestone, explain that joining is not available in this build and do not offer a functioning-looking Join button.

### UNC session and transport

Add a separate native session module with a serial queue owning socket state, retry timers and cancellation. Model states explicitly: idle, resolving, requesting, checking compatibility, opening direct route, opening relay route, joining lobby/match, connected, failed, cancelled. Determine actual packet formats and transitions from further offline analysis before implementing network requests.

Every request/reply must use verified correlation, sender and length checks. Cap retries and total join time; cancel closes sockets and invalidates outstanding callbacks. Reject malformed packets, incompatible versions/checksums and unsupported mod requirements. PINs stay in memory for the attempt and never enter logs. A stale directory row must cause a fresh lookup, not connection to a guessed address.

The session returns a validated route and mode to a game-runtime adapter. UDP socket ownership and any required socket reuse across NAT discovery and gameplay must be established from the client before implementing the handoff. Relay framing, keepalive, teardown and migration behavior must be verified, not assumed to be raw UDP forwarding.

### Steam isolation

Leave the SteamAuth and SteamServices modules and official `dw_online` transport unchanged. Browsing UNC must not initialize, replace or end a Steam game session. Introduce an explicit launch-route value for UNC rather than setting `_onlineRequested` or populating the existing Plutonium `_server` state. Route selection must occur before framework launch. UNC hooks must be inert on all other routes.

Keep the current one-running-game lifecycle: do not attempt to unload a live game framework to switch networks. Unsupported switches explain that a relaunch is required. Failed or cancelled browsing/join preparation must leave Steam available. UNC receives no Steam password, refresh token or app ticket by default; any identity requirements discovered later need a separate explicit design review.

## Integration points

- `ios/FullGame.m`: new browser entry and explicit route dispatch, retaining existing Steam callbacks and cleanup.
- New `ios/UNCServerBrowser.h/.m`: native UI and directory model/client.
- New `ios/UNCSession.h/.mm`: verified indexer protocol and route lifecycle.
- A new, isolated runtime patch/adapter for game-side UNC joins; its hook sites are selected only after packet and game-state analysis.
- `ios/package_game.py`, `ios/setup.sh`, and the source allowlist: include the new original sources and idempotent patch application.
- Installation/feature documentation: distinguish browse support from tested joining, and record tested modes/platform pairs.

## Alternatives considered

1. Embed the website: quickest directory, but does not provide an in-game join route or native interaction.
2. Add the directory to the Plutonium adapter: reuses UI but mixes incompatible handshakes and risks breaking existing joins.
3. Separate native browser and UNC transport: recommended; isolates Steam and permits staged protocol validation.

## Validation and release gates

1. Browser: synthetic directory fixtures covering malformed fields, oversized responses, empty lists, failures, dismissal and refresh races; verify rendering and navigation in the Mac simulator.
2. Protocol: complete the sender/receiver and relay analysis; independently validate serialization and reply handling against local controlled fixtures, including wrong sender/cookie, truncation, timeout, PIN failure and cancellation. No guessed public packets.
3. Game integration: controlled peer, correct mode/version/checksum, map load, advancing snapshots, movement and playable spawn. Check return/failure paths and assets/mod mismatch. Validate MP and Zombies separately.
4. Regression: Steam sign-in/session restoration, official launch preparation, library/download entry points, local play and existing private joins. A real Steam match remains a separate network-dependent check, reported honestly if unavailable.
5. Crossplay: only claim the platform/mode pairs actually tested. Simulator success does not establish phone performance or universal crossplay. No IPA release as part of this work.

## Remaining technical prerequisites

Request cookie generation/validation, identity registration requirements, reply framing, NAT socket handoff, relay encapsulation, compatibility values, lobby negotiation, and runtime hook sites are unresolved. These are explicit implementation gates, not placeholders to fill with guesses. The directory can be implemented independently; crossplay cannot be declared complete until these are resolved and a match is played.

## References

- https://unc-bo2.fun/
- https://unc-bo2.fun/app.js?v=connection-tabs-1
- https://github.com/SoldadoGhost/T6Requiem-APK/releases/tag/v2.3.0-beta
- https://github.com/HDErick/BO2-Requiem-NX/releases/tag/0.3.4
