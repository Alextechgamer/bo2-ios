# UNC server discovery

The launcher has a **UNC Servers** browser with Multiplayer/Zombies filters, population,
map, game type, host platform and lock indicators. It reads UNC's public HTTPS directory.
Refresh is manual or every 30 seconds while visible; leaving the browser or backgrounding
the app cancels its request. Failed refreshes retain the previous list with a stale warning.

**Browsing is implemented; joining and crossplay are not yet implemented.** No Join button
is offered. Steam and the existing private-server option remain separate launcher paths.
The browser does not use Steam credentials or tickets.

## How the other ports connect

Offline inspection of the Android v2.3.0-beta client established a separate UDP indexer
protocol, `T6IX1`. The Switch 0.3.4 executable contains the same request formats and
indexer hostname; its complete behavior has not been independently traced.

The Android join path requests a route, polls the result, checks matchmaking/playlist
metadata and mod requirements, obtains the destination, and punches NAT for a direct
route. It then dispatches the game's `join` or `connect` path. Relay handling is separate.
The web directory contains neither those routes nor the full compatibility metadata.

iOS still needs verified request correlation, identity handling, reply validation,
socket/relay integration and game protocol compatibility. A playable spawn with advancing
snapshots is the crossplay acceptance test. No platform pair has passed that test on iOS.

## Validation

The standalone Foundation tests cover directory decoding, malformed/oversized responses,
numeric fields, duplicate IDs, streaming size enforcement and stale/cancelled callbacks.
On a Mac, from the repository root:

```sh
clang -Werror -fobjc-arc -framework Foundation -Iios \
  ios/UNCDirectory.m ios/tests/UNCDirectoryTests.m -o /tmp/bo2-unc-tests
/tmp/bo2-unc-tests
```

`ios/tests/UNCBrowserUITests.swift` is an XCTest UI test for a launcher host target. It
requires the live directory to be available and populated. It covers listing, filters,
background/resume, dismissal/reopening, Steam play menus and the signed-out Game Files
path. These navigation checks do not establish a fresh Steam sign-in or live-match result.

Reference releases: [Android](https://github.com/SoldadoGhost/T6Requiem-APK/releases/tag/v2.3.0-beta),
[Switch](https://github.com/HDErick/BO2-Requiem-NX/releases/tag/0.3.4),
[UNC directory](https://unc-bo2.fun/).
