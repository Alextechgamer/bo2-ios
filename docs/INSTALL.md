# Install and play

This guide is for someone setting the port up on their own iPhone. It covers what you need, how to build and install the app, and how to play.

## Quick start

No Mac? Skip to [Without a Mac](#without-a-mac): GitHub's Macs can run this build for you.

This is the shortest path: an app without the game files inside, which downloads them from Steam on the phone. Every command is run in Terminal on the Mac. The sections after this one explain each part and the other options.

**1. Install the build tools.** Install Xcode from the App Store and open it once so it installs the iPhone platform. Install [Homebrew](https://brew.sh), then:

```sh
brew install xcodegen cmake python@3.12
```

**2. Install bo2-mac's app, version `v0.2.0-test.4`.** Follow [bo2-mac's README](https://github.com/adrbn/bo2-mac#install) so that `Black Ops II.app` is in `/Applications`. This build uses the translation tools inside that app. Check that they are there:

```sh
ls "/Applications/Black Ops II.app/Contents/Resources/toolchain/llvm@17"
```

**3. Put your three unpacked executables in place.** The build reads these three files, made from your own Steam copy:

```
~/.bo2-native/steam/t6sp.exe.unpacked.exe
~/.bo2-native/steam/t6mp.exe.unpacked.exe
~/.bo2-native/steam/t6zm.exe.unpacked.exe
```

These are not the files in your Steam folder. Steam wraps `t6sp.exe`, `t6mp.exe` and `t6zm.exe` in its copy protection, and the build refuses them as they are. It needs unpacked copies made from your own install. Each mode has its own executable, and Steam installs each mode separately from your library.

**Only want some modes?** Supply only their executables and put `MODES` in front of the commands in steps 5 and 6. `MODES="mps zms"` builds an app with Multiplayer and Zombies only; `sps` is Campaign. The build is shorter, and the app shows only those modes and downloads only their game files. A Multiplayer-and-Zombies build made this way on a Mac took 47 minutes and produced an app holding just those two; that app has not been run on the test phone, and the GitHub workflow has not been run with fewer than three executables.

[bo2-mac's README](https://github.com/adrbn/bo2-mac#install) says what they are. Neither project provides a tool to make them. Each file is checked by SHA-256, so a wrong file is refused straight away. Never share them.

**4. Get this repository.**

```sh
git clone https://github.com/Alextechgamer/bo2-ios.git
```

```sh
cd bo2-ios
```

**5. Check that everything is in place.** `~/bo2-ios-build` is the folder the build works in; any folder on a disk with 30 GB free will do. The check takes a few seconds and names the first thing that is missing.

```sh
ios/setup.sh ~/bo2-ios-build check
```

**6. Build.** Replace `com.yourname.bo2` with a bundle identifier of your own.

```sh
BUNDLE_ID=com.yourname.bo2 ios/setup.sh ~/bo2-ios-build
```

This translates the game, compiles it and packages the app. It is a long build: plan for an hour or more, and leave the Mac awake and plugged in. If it stops, run the same command again and it carries on from where it was. When it ends it prints:

```
IPA: /Users/<you>/bo2-ios-build/out/BlackOpsII.ipa
```

**7. Sign and install the IPA.** The IPA from step 6 is unsigned. Either:

- sign and install it with SideStore or a signing service, or
- build it signed with your own Apple team instead, by adding `TEAM=<your team id>` in front of the command in step 6 (the team id is in Xcode → Settings → Accounts, or on your Apple Developer membership page), then drag the IPA onto your phone in Xcode → Window → Devices and Simulators.

A free Apple ID works, but the app stops opening after 7 days and must be installed again.

**8. On the phone.** Open the app, tap **Sign in to Steam**, then tap **Game Files** and let it download your game (well over 10 GB; stay on Wi-Fi and power). When it says **Game files installed**, pick a mode.

Read [Before you play online](#before-you-play-online) first.

### If the build stops

The setup prints one line starting with `setup:` that says what went wrong.

| Message | What to do |
|---|---|
| `xcodegen is not installed`, `cmake is not installed` | Run the `brew install` line in step 1. |
| `Xcode with the iPhone SDK is not installed` | Open Xcode once and let it install the iOS platform, then run `sudo xcode-select -s /Applications/Xcode.app`. |
| `bo2-mac's tools were not found` | Step 2. If the app is somewhere else, add `BO2MAC_APP="/path/to/Black Ops II.app"` in front of the command. |
| `t6sp.exe.unpacked.exe is missing` (or `t6mp`, `t6zm`) | Step 3. If they are in another folder, add `BO2_INPUTS=/path/to/folder` in front of the command. To build without that mode, set `MODES` as step 3 describes. |
| `has N GB free; 30 is asked for` | Free some space, or use a work folder on another disk. |
| `libvpx did not build`, `Unicorn did not build`, `did not link` | The message names a log file. Open it; the last lines say why. |
| `some slices did not compile` | Run the same command again. If it repeats, the `.FAILED` files in the folder it names hold the compiler's messages. |
| `set BUNDLE_ID for the package stage` | Add `BUNDLE_ID=com.yourname.bo2` in front of the command. |

## Without a Mac

**Run once, and played.** On November 15, 2026 a full build finished on GitHub's Mac (macOS 26, Xcode 26, 3 cores, 7 GB of memory) in 84 minutes: 39 to translate the three modes, 40 to compile them, and under 3 to link and package. It used about 11 GB of disk. The IPA was signed with a signing service and installed on the test phone over an existing copy; **Game Files** checked the installed files and a public Multiplayer match was played (owner's report). Campaign and Zombies from this build have not been reported on. One run on one account is the whole record so far.

GitHub rents out Apple silicon Macs by the minute for automated builds. The workflow in [.github/workflows/build-ipa.yml](../.github/workflows/build-ipa.yml) runs the quick start's build on one of them and hands you the unsigned IPA, which you then sign and install from Windows or Linux.

The short version of everything below is [BUILD-ON-GITHUB.md](BUILD-ON-GITHUB.md). Know these three things before you start:

- **It must be a private repository.** In a public repository, and a fork of this one is always public, other people can download what a build produces. That would publish an app containing your game's code. The workflow refuses to build in a public repository.
- **One build fits in GitHub's free allowance; several may not.** GitHub gives a free personal account about $12 of build time a month for private repositories, and its Macs cost about $0.06 a minute. The build above took 84 minutes, about $5, so two builds a month are free if you use the allowance for nothing else. Past the free amount GitHub stops the build unless you have set a spending limit and a payment method.
- **Your three executables go onto GitHub's servers**, in your own private repository. Delete them afterwards.

Steps:

1. On GitHub, choose **+** → **Import repository**, give it `https://github.com/Alextechgamer/bo2-ios` as the source, and set the new repository to **Private**. Do not use Fork.
2. In your private repository, open **Releases** → **Draft a new release**. Type `inputs` as the tag, attach your unpacked executables (`t6sp.exe.unpacked.exe`, `t6mp.exe.unpacked.exe`, `t6zm.exe.unpacked.exe`) and publish it. The files straight from your Steam folder will not work; see step 3 of the quick start. With all three you get the full game. With fewer, the workflow builds an app with only those modes. The release is only visible to you because the repository is private.
3. Open **Actions** → **Build IPA** → **Run workflow**. The bundle identifier has a default; enter one of your own if you want. A first job (a few minutes, on a cheap machine) checks the bundle identifier and your uploaded files and stops with a plain-language message if a file is missing, still wrapped in Steam's protection, renamed, zipped, damaged or from a different game version; only then does the Mac build start. To test the machine first without any game files, tick **preflight**; that takes a few minutes.
4. When the run finishes, download **BlackOpsII-unsigned** from the run's page. It is kept for one day.
5. Delete the `inputs` release and the downloaded artifact from the repository.
6. Sign and install the IPA with SideStore, Sideloadly or a signing service, then carry on from step 8 of the quick start.

If a build fails, the run's page says which stage stopped, and a **build-logs** download holds the detailed logs. A job is cut off after six hours.

## What you need

| Item | Notes |
|---|---|
| A Steam account that owns Black Ops II | Campaign is app 202970, Multiplayer 202990, Zombies 212910. |
| Your own copy of the game files | Downloaded inside the app from Steam with your account (**Game Files**), or installed through Steam on a PC and zipped with the game files at the archive root. |
| An Apple silicon Mac with Xcode, XcodeGen, CMake and Python 3.11 or later | The game's code is translated and the app is built on the Mac. Allow about 30 GB of free disk. |
| [bo2-mac](https://github.com/adrbn/bo2-mac)'s `Black Ops II.app` | It carries the translation tools this build uses. |
| Your three unpacked executables in `~/.bo2-native/steam/` | bo2-mac's README explains what they are. They are checked by SHA-256. Never share them. |
| A way to sign the app | Your own Apple team in Xcode, or SideStore or a signing service for the unsigned IPA. A free Apple ID works, but the app then expires after 7 days. |
| An iPhone on iOS 16 or later | Tested on an iPhone 17 Pro Max only. The game data needs several gigabytes free. |

There is no ready-made IPA and there cannot be one: the app contains the game's code, translated from your own copy, and an IPA signed for one person's devices does not install on another's.

## Build and install

This is the fuller version of the quick start, with the optional ownership receipt. Here `$PRIVATE` is a private folder of your own outside this repository, `$WORK` is the build folder (`~/bo2-ios-build` in the quick start) and `$DEVICE_ID` is your phone's identifier from `xcrun devicectl list devices`.

1. Optional. With the owning Steam account signed in to Steam on the Mac, create the ownership receipt. It lets local modes start without a Steam sign-in on the phone:

   ```sh
   python3 ios/steam_receipt.py "$PRIVATE/SteamOwnership.plist"
   ```

2. Run the setup. It translates the three executables, builds a framework for each mode and packages the app. It is a long build (Zombies alone took about 20 minutes on the test Mac); if it stops, run the same command again and it carries on.

   ```sh
   RECEIPT="$PRIVATE/SteamOwnership.plist" BUNDLE_ID=com.example.bo2 ios/setup.sh "$WORK"
   ```

   - **Signed with Xcode:** add `TEAM=<your team id>`. The IPA installs on devices registered to that team.
   - **Unsigned:** leave `TEAM` out, then sign `$WORK/out/BlackOpsII.ipa` with SideStore or a signing service.
   - **Game files inside the app:** add `GAME_ZIP=<zip of your game folder>`. The IPA is then about 16 GB, too large for most signing tools.
   - **No receipt:** leave `RECEIPT` out and skip step 1. The app then holds no account, and every mode, local play included, starts on the Steam account signed in on the phone. This is the quick start's build; it was run on the test phone on November 11, 2026, signed with a signing service.
   - **Online play:** the Steam network transport is linked into Multiplayer and Zombies by default, and the launcher offers online play for both. `ONLINE=0` leaves it out.
   - **Private servers:** linked into Zombies by default. Multiplayer also needs `PLUTO_LUA_ZIP=<zip>`, your own capture of the nine interface scripts an r5369 server sends; without it Multiplayer is built without the private-server transport and the setup says so. `PRIVATE_SERVER=0` leaves it out of both.
   - **Game files downloaded afterwards:** without `GAME_ZIP` the app starts with no game files and says so. Sign in to Steam in the app and tap **Game Files**; see [Download the game files](#download-the-game-files). The private library installer in [PRIVATE-SERVERS.md](PRIVATE-SERVERS.md) is still there: pass its address as `LIBRARY_ORIGIN=<https origin>` and **Game Files** offers both.

   - **Faster or safer variants** (0.8.21): `NO_INTERP_LIFT=1` skips the ahead-of-time translation of the code stretches the game would interpret (link time; it adds well under a minute per mode); `NO_NATIVE_REVERB=1` keeps the translated sound reverb.
   - The `check` stage now reads your executables and says in plain words if one is missing, packed, renamed or from another game version (`ios/check_inputs.py`).

   To run one stage at a time, name it: `ios/setup.sh "$WORK" check`, then `source`, `deps`, `convert`, `fold`, `link`, `package`.

3. Install a signed IPA from Xcode (Window → Devices and Simulators → drag the IPA onto the phone), or with:

   ```sh
   xcrun devicectl device install app --device "$DEVICE_ID" "$WORK/out/BlackOpsII.ipa"
   ```

4. On the phone, trust the developer profile under Settings → General → VPN & Device Management, then open the app.

### What the setup does not build yet

- **Multiplayer on private servers, unless you supply the scripts.** That link compiles nine interface scripts captured from an r5369 server. They are not in this repository and the setup checks the ones you supply by hash. Without them **Join Private Server** does not work for Multiplayer. Zombies needs nothing extra.
- **A build with `ONLINE=0`** stops with "Game networking requires an active Steam session." when **Play Online with Steam** is picked.
- **A mode built without the private-server transport** reports that its `pluto_pe_sections.bin` file is missing when a private server is joined in that mode.
- **Multiplayer with online play but no private-server transport**, the default without the scripts, is a combination that has not been played on a phone. The tested phone build had both.
- **Precompiled shaders.** The app compiles shaders as they are first used.
- **Play for downloaded games in the Steam library screen** needs private evidence that each unpacked executable was made from the Steam one: a `runtime-provenance.json` record in the work folder, the original executables in `mac-game/` and the unpacked ones in `inputs/`. This repository cannot produce that record, and the GitHub build does not have it. Without it the screen reports "Downloaded-game compatibility has not been verified"; the mode cards on the first screen still play. The `check` stage names what is missing, and `REQUIRE_PROVENANCE=1` makes it stop there.
- **Signing by someone else changes the frameworks.** After SideStore or a signing service re-signs the app, the Steam library screen reports "Runtime files do not match this build". The mode cards on the first screen do not use that check.

### How far this has been checked

On one Apple silicon Mac mini with Xcode 26, November 11, 2026:

- `check`, `source`, `deps`, `link` and `package` ran for all three modes and produced an unsigned IPA without the game files.
- `link` ran three ways: Multiplayer with online only, Multiplayer with online and private servers, and Zombies with both. The Multiplayer and Zombies frameworks export the same entry points as the build that was played online and on private servers on the test phone, apart from that build's older touch-control classes, and their private-server memory images are identical to that build's.
- `convert` and `fold` ran from nothing for Zombies only: about 10 minutes to translate and 9 minutes to compile. Campaign and Multiplayer reused a translation made earlier with the same tools.
- The three frameworks were started in the iPhone simulator: Zombies and Multiplayer reached their main menus and Campaign played its opening video.
- The launcher with the Steam download compiled for the phone and the simulator and was packaged. In the simulator, without a signed-in account, **Game Files** answered "Sign in to Steam first".

- The tools were bo2-mac's app at `218dc80`, the same commit the setup pins the source to. The finished build folder was about 10 GB; the peak during the build was not measured.

Not checked: the Steam download itself (no manifest or file has been fetched with it yet; the download code is iDeck's, adapted to this app's folders, and iDeck's offline test of it has not been ported), Zombies online with Steam, an online session or a private-server join with frameworks linked by the setup, the Hksc download and build in `deps` (the link used a copy built earlier from the same commit), the signed (`TEAM`) and `GAME_ZIP` paths of the packager since they were changed, a full run for all three modes from nothing, a run on a second Mac, the unsigned IPA after SideStore or a signing service has signed it, and the result on a phone.

Since then, on the test phone (owner's report, November 11, 2026): the unsigned IPA without a receipt was signed with a signing service and installed, Steam sign-in worked, **Game Files** downloaded the game, and online Multiplayer was played. This supersedes the entries above for the Steam download, the re-signed unsigned IPA and the result on a phone.

**Release 0.8.21 (December 16, 2026), on an Apple silicon Mac with Xcode 26.0.1 that was busy with other work:** a fresh build folder, `MODES="mps zms"` (Multiplayer and Zombies; **Campaign was not built**, only its runtime code was compiled), all stages from `check` to `package` through `ios/setup.sh`, unsigned. Translating both modes took about 22 minutes, compiling them about 31, linking about 1.5 and packaging about 1. The ahead-of-time translation joined 36 of 36 Multiplayer and 22 of 22 Zombies addresses; both frameworks carry the native reverb redirect and export the frame-cap function; the unsigned IPA is 197 MB without game files. The launcher in that IPA was relabelled for the iOS simulator and opened once: the mode cards appear, version 0.8.21, and it wrote its first session log to `Documents/Logs`. The GitHub workflow's preflight run (source and libraries, no game files) passed on GitHub's Mac. **Not checked:** playing any mode (no game files were put in the app), a build of all three modes, the signed paths, the Steam download with DLC, anything on a phone, and the `check` job with a real `inputs` release in a private repository (its steps were run on a PC with a stand-in for the GitHub command).

Installing over an existing copy keeps its game data and saves. Deleting the app removes them.

## First launch

1. Tap **Sign in to Steam** at the top right. Use your Steam account name and password, or the QR code with the Steam app. Approve the Steam Guard prompt.
2. The button changes to **Steam · Signed in**. The session is stored in the app's own Keychain entry on this phone. Tap it again to sign out.
3. Pick a mode:
   - **Campaign** and **Zombies** start locally.
   - **Multiplayer** asks for **Play Online with Steam** or **Play Local**.
   - **Join Private Server** connects to a LAN-mode server by address. See [PRIVATE-SERVERS.md](PRIVATE-SERVERS.md) for hosting one.

## Game files

All game files live in **one visible folder**: **Files > On My iPhone > BlackOpsII > GameFiles** (the app's `Documents/GameFiles`). Each **set** of game files is one folder inside it. The app creates the folder when it first opens.

- **Steam** is the set the in-app download fills.
- Any other folder you put there (for example `PC copy`) is a set of its own. If you copy a Black Ops II installation straight into `GameFiles` (so that `zone` sits directly in it), the app moves it once into `GameFiles/PC copy`.
- A build made with `GAME_ZIP` carries one more set, **Built into the app**.

When more than one set can run the mode you choose, a screen opens and you pick one; the app remembers it. Tap **Game Files > Game File Sets** at any time to see every set with one line per mode (complete, or what is missing), one line per DLC pack, and to change the choice. Saves and settings stay the same whichever set you use: the game always runs from one folder in the app's own storage, with the saves in it, and only links to the few names it needs from the chosen set. Anything else in a set (`Plugins`, `data`, `.ini` files, installers) is ignored, so extra PC files do no harm.

### Download the game files

If the app was built without `GAME_ZIP`, it has no game files yet.

1. Sign in to Steam (above).
2. Tap **Game Files > Download from Steam** (on the sets screen, **Download in the App** does the same). The app asks Steam for the Campaign, Multiplayer and Zombies files your account owns and downloads them from Steam's content servers into `GameFiles/Steam`: the base game in English, plus the DLC your account owns (the Windows installer files are skipped). Allow well over 10 GB, more with DLC; the size has not been measured. The line under the cards shows the mode, the percentage and the speed.
3. Keep the app open and the phone on Wi-Fi and power. Tapping **Game Files** again pauses; so does leaving the app. Tap it once more to carry on: finished parts are kept and checked, not downloaded again.
4. When it says **Game files and owned DLC installed**, pick a mode.

Steam only hands the files to an account that owns the game. Nothing is downloaded from anywhere else, and the files are stored as Steam delivers them. Tapping **Game Files** on an app that already has downloaded files asks first, then checks them against Steam and replaces any file that differs. The check works on a copy: the installed files stay as they are until every part has been checked, and only then does the checked copy take their place. A paused or failed check leaves them untouched. On the iPhone's file system the copy shares storage with the installed files, so it needs space only for the parts that are downloaded again. An older build kept the download in a hidden folder; the first launch of this one moves it to `GameFiles/Steam` with one rename (nothing is copied, so no extra space is needed). If that rename fails, the old folder stays in use as a set called **Steam download (old place)**.

### Copy files from a PC

1. In **Files > On My iPhone > BlackOpsII > GameFiles**, make a folder for the set (any name except `Steam`) and copy the extracted contents of your own Black Ops II installation into it. Finder or Apple Devices file sharing can also copy them into the app's Documents folder. Extract ZIP archives first; do not leave an extra parent folder around the contents (a copy one folder too deep, or with the wrong letter case, is fixed by renaming inside the set; nothing is overwritten or deleted).
2. Keep `zone` directly inside the set's folder, alongside the rest of the installation, and keep subfolders and names as they are.
3. Tap **Game Files > Game File Sets**. A set is listed as soon as the folder exists; while a copy is still running its line says so and the app does not use it yet. Tap the set to use it, or pick a mode and let the screen start the game by itself when the files are complete.

The app checks that the files each mode needs are there and not empty. It does not compare checksums. Copy everything the mode needs, including the maps and the language. Importing files does not replace the signed game frameworks built into the app. Do not modify a set while playing. Deleting the app also removes its game files and saves.

### DLC maps

The sets screen shows one line per DLC pack for each set. **Steam ownership is checked only on official Steam online** (Demonware matchmaking). In every other mode — offline, LOCAL, System Link and UNC servers — a pack is available whenever its files are present in the chosen set. The file check stays everywhere: a pack whose files are missing is never offered, in any mode. The ownership receipt is only about starting the game without a Steam sign-in, not about DLC offline. Multiplayer packs count on their `dlcN_load_mp.ff` file, Nuketown 2025 (219091) on `mp_nuketown_2020.ff`, and Zombies packs on `dlczmN_load_zm.ff` or the older name `dlcN_load_zm.ff` (the runtime patch `ios/release-0.8.23.patch` adds this rule; see the [changelog](../CHANGELOG.md#0823-december-2026)).

## Controls

The game starts in **Menu**, where a tap is a mouse click. When a Multiplayer or Zombies match starts, the on-screen controls appear by themselves. The small button at the top left switches between **Menu** and **Controls** by hand; Campaign always needs that.

| Control | Action |
|---|---|
| Left side of the screen | Move stick, appears under the thumb. Push fully forward to sprint (or hold it there with **Auto sprint**). |
| Right side of the screen | Swipe to look, or use the look stick if you chose it. |
| FIRE, ADS | Shoot and aim. A swipe that starts on either keeps turning the view. |
| JUMP, CROUCH, RELOAD, SWAP, KNIFE, FRAG, TAC | As labelled. RELOAD is also Use. |
| II, SCORE | Pause menu and scoreboard. |
| Arrows | Scorestreaks, and moving through in-match menus. JUMP confirms. |
| Gear | Look method and speed, **Gyro aim**, **FPS target** (30, 40, 60, 120), **Auto sprint**, **Phone rumble**, ADS **Hold** or **Tap**, **Edit layout**, **Reset layout**. |

The frame-rate target is a ceiling: the app lowers it by itself to 40 when the phone is warm and to 30 when it is hot or Low Power Mode is on, and the line under it says which limit applies. **Swipe** look is the default: the view follows your finger the way it follows a mouse. **Stick** turns at a speed set by how fast you swipe. With ADS set to **Tap**, one tap aims and the next stops. **Edit layout** lets you drag any pad anywhere and resize the selected one with the slider; tap **Done** to save. A hardware controller works at the same time as the touch controls.

## If something goes wrong

- **No sound:** raise the volume and check the ring switch. The app asks iOS to play through the silent switch; this has not been confirmed on a phone yet.
- **The app closes during a match:** reopen it. The first screen says so, and the log of that session is kept (0.8.21: one file per session in the app's `Logs` folder, visible in the Files app under On My iPhone; the newest is also linked as `last-run.log` in Caches). Send the newest one when you ask for help; it holds no password, ticket or account identifier. Older builds kept only `last-run.log` and `previous-run.log` in Caches, which Xcode's Devices window → the app → Download Container shows.
- **"Game networking requires an active Steam session":** sign in again, then retry.
- **The app will not open after a week:** the signing profile expired. Rebuild and install over the top.

## Before you play online

This is an unofficial client using your real Steam account on the official servers. It cannot run Steam's anti-cheat modules; if the service asks for one, the app stops the session rather than answering. Whether using it puts an account at risk is unknown. Use it with that in mind.

Public matches are peer to peer, exactly as on PC. Other players in a match can see your IP address; a VPN hides it. The game's network code dates from 2012 and has publicly reported security holes that were never fixed, and this app runs that code unchanged. iOS confines the app to its own sandbox, so a successful attack could reach what the app holds, including your Steam sign-in, but not the rest of the phone. Attacks written for the Windows game should not work unchanged on the translated code. None of this has been tested, so do not treat the app as safe against a hostile player.
