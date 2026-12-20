# Changelog

## 0.8.24 (December 2026)

Like 0.8.23 it ships no app: each player builds their own from their own Steam copy. A build folder from 0.8.23 picks the
change up on the next `ios/setup.sh` run (Multiplayer and Zombies re-link).

- **DLC needs ownership only on official Steam online.** Offline, LOCAL, System Link and UNC servers unlock a DLC pack
  (Nuketown 2025 included) whenever its files are in the chosen game-file set, with no Steam sign-in or ownership receipt.
  Official Steam online still needs the pack on your account. A pack whose files are missing is never offered, in any mode.
- **Game Files** shows this on each pack's line.
- The ownership receipt is now only about starting without a Steam sign-in on the phone.

## 0.8.23 (December 2026)

Brings the launcher's game-file handling of the project's 0.8.22 and 0.8.23 releases into the kit (0.8.22 is folded in here; it had
no kit release of its own). Like 0.8.21 it ships no app: each player builds their own from their own Steam copy.

### What is new for players

- **One Game Files folder.** Everything lives in **Files > On My iPhone > BlackOpsII > GameFiles**. The in-app Steam download is the set
  `GameFiles/Steam`; a copy from a PC is any other folder there (a copy put straight into `GameFiles` moves once into `PC copy`).
  An older build's hidden download folder moves to `GameFiles/Steam` with one rename on first launch (no copy, no extra space).
- **Sets of game files, with a picker.** **Game Files > Game File Sets** lists every set with one line per mode and per DLC pack. With
  more than one usable set the app asks which to use and remembers the choice. A build that carries the files no longer always wins.
- **Saves are shared.** The game always runs from one folder in the app's own storage with the real `players` folder in it (saves,
  stats, settings); sets only supply the game files. Switching sets keeps your saves. Saves of the earlier import folder move over when
  the new folder has none.
- **Extra PC files are ignored.** Only the names the game reads are linked from a set (`zone`, `sound`, `video`, `mods`, `usermaps`, the
  localization lists, `codlogo.bmp`, the PC executables and DLLs); `Plugins`, `data`, `.ini` files and installers are never seen by the game.
- **A copy that is still running is left alone.** A set being copied into is shown as "still copying" and is not used or changed until it
  settles. A copy one folder too deep, or with the wrong letter case, is fixed by renaming inside the set.
- **DLC lines.** Each set shows one line per DLC pack: files here, owned, playable. A pack unlocks when you **own it and its files are
  there**. Outside a Steam session only Nuketown 2025 is offered. Zombies packs are recognised by `dlczmN_load_zm.ff` and the older
  name `dlcN_load_zm.ff` (see the next section).
- **Launcher chips.** **Sign in to Steam** and **Game Files** sit at the top right of the launcher.
- **Hosting a UNC match.** A server browser's ping is answered now (the host replies to `T6IX1 ping <token>` on a route it admitted, up to
  50 a second), so the listing shows a ping. A guest on the same router as the host used to be sent to the host's public address, which
  most home routers never loop back; the host now lists its own network address (`laddr`, never on cellular) and moves the guest's route
  to it.
- **STEAM in the game's menu always answers.** A tap while a host listing was still up, during a join or with a screen open used to do
  nothing. Now it shows why it cannot start, asks you to sign in, or asks to close the game and reconnect to Steam on the next opening.
  A listing left behind after you left the lobby is withdrawn first.

### For people who build

- New launcher sources: `ios/GameFileSets.{h,m}` (sets, status, DLC lines, choice, migration), `ios/GameFileCheck.{h,m}` (the file-list
  model they use) and `ios/GameFileCheckView.{h,m}` (the sets screen). `ios/GameFileImport.{h,m}` and `ios/InstalledContent.h` grew with
  them. `ios/package_game.py` builds and stages all of them and sets the app version to 0.8.23.
- `ios/tests/GameFileSetsTests.m` and `ios/tests/run_gamefilesets_tests.sh` test the sets on fake files in a temporary folder (macOS,
  Foundation only); the runner also builds `GameFileImportTests.m`.
- `ios/release-0.8.23.patch` (applied by `setup.sh` after `release-0.8.21.patch`) adds the runtime's DLC table,
  `runtime/win32/steam_dlc_table.h`: Multiplayer packs count on `dlcN_load_mp.ff`, Zombies packs on `dlczmN_load_zm.ff` or the older
  `dlcN_load_zm.ff`, each mode only on its own files. `ios/tests/steam_dlc_table_test.cpp` (run with
  `sh ios/tests/run_steam_dlc_table_test.sh <conversion folder>`) checks it against the launcher's pack table.
- **Performance** (`ios/release-0.8.23-hotspot.patch`, applied by `setup.sh` after `release-0.8.23.patch`): less work on the thread that
  issues draw calls. The lock around the game's graphics-device calls is an unfair lock instead of a mutex; small caches replace the repeated table lookups a
  draw made (buffers, constant buffers, input layouts, shader sets, texture views, blend/depth/raster states, shader binds, buffer maps);
  the 2 MB per-frame lighting volume is handed to the renderer without an extra copy; and the staging buffers of per-frame textures are
  reused instead of allocated each frame (`runtime/gfx/metal_backend.mm`). Results are meant to be identical. The caches are checked
  against the original lookups by `BO2_HS_VERIFY=1`, and `BO2_HS_OFF=<hex mask>` switches parts off in the same build (set it as an
  environment variable of the game process; the value is hex): 1 buffers, 2 constant buffers, 4 input layouts, 8 shader sets, 10 texture
  views, 20 shader binds, 40 the lighting-volume copy, 80 blend/depth/raster states, 100 buffer maps, 200 the lock, 400 the texture
  staging pool (the lock and the pool are chosen once at start); `1ff` turns off every cache but not the lock and the pool. `BO2_HS_AB=<n>` flips the caches on and off every n frames and logs the draw thread's CPU time per
  frame for each mode, so you can measure it on your own phone. We give no speed-up figure for the kit: none was measured on a build made from it.
- `ios/tests/UNCLanTests.cpp` and the ping cases of `ios/tests/UNCMatchHostTests.cpp` test the two host changes; `sh ios/tests/run_unc_host_tests.sh`
  (macOS, command line tools only) builds and runs them with `UNCHostTests.cpp`. `ios/UNCNetInfo.h` is new (address class and interface kind).
- `ios/interp_vas_mps.txt` lists six more code addresses that an iPhone Multiplayer match ran through the interpreter; they are translated
  ahead of time like the others (`NO_INTERP_LIFT=1` still leaves them out).
- `setup.sh` now links with release label 0.8.23 (it was 0.8.21), so a build folder from an older release re-links: the runtime is compiled again
  with the two release patches and the longer interpreter list. The convert and fold stages are not repeated.
- `BO2_RUNTIME_DLCZM_NAMES` (`ios/InstalledContent.h`, default 1) says whether the game's runtime also accepts `dlczmN_load_zm.ff`
  for Zombies packs. It is 1 because the runtime patch above adds that; build the launcher with `-DBO2_RUNTIME_DLCZM_NAMES=0` if you
  link game frameworks without the patch, so the screen and the game agree.
- The kit has no `GameFileCatalog.json` (a list of file names, sizes and checksums made from Steam's depot data), so a set is judged by
  the older rule: a `zone` folder with at least one non-empty `.ff` file. With such a list the screen would also name the missing files.

### Not in the kit

As for 0.8.21; the sets screen above lists, chooses and downloads, but the screen that checks files against a list of checksums and repairs a PC copy is still not in the kit. Of the project's 0.8.23 runtime changes, the DLC table and the draw-path performance work are in the kit (the two release patches
above); anything else it changed in bo2-mac's runtime is not part of this change. The STEAM switch inside the running game (signing out of the offline network and into Steam without closing it) needs runtime changes the kit does not carry; STEAM closes the game and connects on the next opening instead.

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
