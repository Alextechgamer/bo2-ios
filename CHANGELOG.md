# Changelog

## Unreleased

- **Game Files** can open and check a copy of your Steam installation transferred from a PC. It repairs common folder nesting and capitalization problems and keeps the existing Steam download option.
- Multiplayer builds can apply the scorestreak match-rules fix when the builder supplies a compiled script. See [the installation guide](docs/INSTALL.md#multiplayer-scorestreak-rules).
- The Multiplayer build translates six more blocks that used the interpreter in the V8 iPhone profile.
- Owned Zombies DLC is recognized by its Zombies load-zone filename. Multiplayer load zones qualify for Multiplayer packs.
- Optional UNC crossplay adds the directory, stock-map hosting and joining, and live switching between UNC and Steam in Multiplayer and Zombies. See [the build instructions](docs/INSTALL.md#unc-crossplay-and-steam-switching).
- **Game Files** remembers the selected file set and shows per-mode readiness and per-pack DLC status. Saves stay with the player when sets change.
- Multiplayer and Zombies expose **Performance Mode** in the game's Graphics menu. The runtime also uses the test build's Metal state caches.
- Personal Multiplayer builds can include the three native audio routines from privately supplied source files.

## 0.8.21 (December 2026)

This release brings the build kit up to the fixes and improvements of the 0.8.x line that **can be built from your own
executables**. It does not ship an app: as always, each player builds their own from their own Steam copy.
What is left out, and why, is listed under [Not in the kit](#not-in-the-kit).

### What is new for players

- **Small text is readable again.** Small writing in menus and on the HUD (names, labels, lists) came out as garbage on the phone,
  because the game's text atlases were given a broken pyramid of smaller copies. They keep one size now.
- **Smoother Multiplayer, especially kill cams.** Workers that wait with a timeout are woken up properly. On a Mac this took a
  Multiplayer kill cam from 8 to 15 frames a second up to 50 to 55 (measured by bo2-mac's author). We have not measured it on a phone.
- **Fewer hiccups from the interpreter.** The game sometimes runs a stretch of code through a slow interpreter because the
  translation did not cover it. A phone log of one Multiplayer session counted up to 65,536 such entries from 18 places in the code. The build
  now translates the places seen in play ahead of time, from your own executable. In a simulator match the interpreter entries fell from 16,384 to almost none.
- **Native sound reverb.** The Sound Mix reverb of Multiplayer and Zombies runs as native code instead of translated code (its effect on the phone has not been measured).
- **DLC maps follow your Steam account.** If your account owns a map pack and its files are on the phone, the game offers its maps.
  **Game Files** now downloads the DLC your account owns together with the game, so the download is larger if you own DLC.
- **New touch controls.** A look stick as an alternative to swiping, gyro aim, auto sprint, controller rumble, optional phone rumble when no
  controller is connected, and the app version at the bottom of the settings panel.
- **Frame rate you choose, with automatic cooling.** Pick 30, 40, 60 or 120 frames a second. The app lowers it by itself when the phone
  gets hot (to 40, then 30) or Low Power Mode is on (30), and the game really stops producing frames above that limit instead of only
  hiding them.
- **Quieter, smaller logs.** The game's per-frame chatter is off unless you ask for it (`BO2_DIAG`), so the log of a session stays small.
- **One log per session.** Each time you open the app a log file is written to `Documents/Logs`, visible in the Files app (on iPhone:
  Files, On My iPhone, the app). Old logs are compressed and the folder is kept under a size limit. Passwords, tickets, tokens and account
  identifiers are not written. **Share FPS log** keeps working.
- **A thread-exit fix.** When one of the game's helper threads ended, it could end the game's scheduler with it. This is the suspected cause of the Zombies Town loading freeze reported earlier; it has not been confirmed fixed.
- **Building on GitHub is simpler.** A short guide ([docs/BUILD-ON-GITHUB.md](docs/BUILD-ON-GITHUB.md)), a first job that checks your
  game files in a few minutes and says in plain words what is wrong, and a default bundle identifier so you can press Run workflow
  and nothing else. The same check runs in `ios/setup.sh check` on a Mac.

### For people who build

- `ios/release-0.8.21.patch` is applied by `ios/setup.sh` after the earlier patches. A build folder from an older release re-links.
- `ios/interp_lift.py` and `ios/interp_vas_{mps,zms}.txt` translate the interpreted stretches ahead of time (code addresses only).
  `NO_INTERP_LIFT=1` leaves them to the interpreter.
- `NO_NATIVE_REVERB=1` keeps the translated reverb. `BO2_PULSE_INWAIT=0` (run time) restores the old wake-up behaviour,
  `BO2_A8MIPS=1` the old atlas mips, `BO2_DLC_INSTALLED_ONLY=1` the old DLC rule.
- `ios/check_inputs.py` checks the executables, `setup.sh check` runs it.

### Not in the kit

These are in the project's private 0.8.21 app and are **not** in this repository, because they cannot be rebuilt from your own
executables alone or are not ours to publish:

- UNC crossplay: hosting and joining matches with the community network (directory, relay, direct and LAN joins, the in-game lobby
  and server browser). Its menus and assets come from a third-party kit.
- The live switch between that network and Steam, and the screens built around it.
- The **Game Files** screen that checks, imports and repairs a copy of the files made on a PC.
- Scorestreak match rules (the fix needs script data that is derived from the game), custom maps and mods.
- Support for mods: this kit never contains mods. Where a mod project publishes downloads, follow its own page.

### Known issues

- **Zombies main menu freeze (rare).** In testing of the full app, the Zombies main menu occasionally stopped drawing and needed the
  app to be closed and opened again (2 of 21 starts in a setup with owned Zombies DLC and a 30 frames-a-second menu, none in 73 starts of the default setup). The cause is a race in
  the game's own start-up that is older than this release. This kit has not been tested for it.
- **Direct joins behind a router that cannot loop traffic back to its own network** ("hairpin" routers) were not tested. This applies to the full app's UNC joins, which are not part of this kit.
- **Campaign** has not been played with the 0.8.21 runtime; its runtime code compiles, and only Multiplayer and Zombies were built in full for this release's checks.
- Everything in the README's [Limits](README.md#limits) still applies.

### Credits

Four of the fixes are the work of **adrbn** and the other contributors to [bo2-mac](https://github.com/adrbn/bo2-mac): PulseEvent
wake-ups (`15287da`), the native reverb (`67c26bc`), DLC by Steam ownership (`2e4edd7`) and the ahead-of-time translation of interpreted
blocks (`a578881`, `e360a0f`). The address lists in `ios/interp_vas_*.txt` start from theirs. bo2-mac is GPL-3.0; see
[THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).

## Earlier

Build 2611151601 and before: see the commit history.
