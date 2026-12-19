#!/bin/bash
# setup.sh <work-folder> [stage ...]
#
# Builds your own iPhone app from your own Steam copy of Black Ops II, on an Apple silicon Mac.
# Run it again after a stop: each stage skips what is already there.
#
# Before the first run:
#   1. Install bo2-mac's "Black Ops II.app" (https://github.com/adrbn/bo2-mac) and let it find your game.
#      This script uses the translation tools inside that app.
#   2. Put your three unpacked executables in ~/.bo2-native/steam/, as bo2-mac's README describes.
#   3. Install Xcode, then: brew install xcodegen cmake
#
# Stages, in order (default: all of them):
#   check     tools, disk space, executables
#   source    bo2-mac v0.2.0-test.4 plus ios/runtime.patch, into <work>/conversion
#   deps      libvpx and the no-JIT Unicorn for iOS, plus Hksc for Multiplayer and Zombies
#   convert   translate the three executables (long)
#   fold      compile the translation with its helpers folded in, at -O2 (long)
#   link      one framework per mode, with the network transports below
#   package   the IPA
#
# Settings, as environment variables:
#   BO2MAC_APP   default "/Applications/Black Ops II.app"
#   BO2_INPUTS   default ~/.bo2-native/steam
#   MODES        default "sps mps zms" (Campaign, Multiplayer, Zombies). List fewer to build an app with only those;
#                only their executables are then needed.
#   JOBS         parallel compiles, default 3
#   RECEIPT      your SteamOwnership.plist from ios/steam_receipt.py; without it every mode needs a Steam sign-in (package)
#   BUNDLE_ID    your bundle identifier, for example com.example.bo2        (package)
#   TEAM         your Apple team. Leave unset for an unsigned IPA to sign with SideStore or a signing service.
#   GAME_ZIP     a ZIP of your game folder to put inside the app. Without it the app starts with no game files.
#   GAME_FILE_CATALOG  optional path to your GameFileCatalog.json (package)
#   MP_MATCH_RULES  optional path to your compiled Multiplayer match-rules script (package)
#   LIBRARY_ORIGIN  HTTPS origin of your private library installer (docs/PRIVATE-SERVERS.md), for use without GAME_ZIP
#   ONLINE       1 (default) links the Steam network transport into Multiplayer and Zombies; 0 leaves it out
#   PRIVATE_SERVER  1 (default) links the LAN-mode server transport into Zombies, and into Multiplayer
#                when PLUTO_LUA_ZIP is set; 0 leaves it out
#   SERVER_IP    private IPv4 address to preset in the Join menu and the USB fallback
#   NO_INTERP_LIFT   1 leaves the blocks the game runs through the interpreter untranslated (the pre-0.8.21 behaviour)   (link)
#   NO_NATIVE_REVERB 1 keeps the translated Sound Mix reverb instead of the native one                                    (link)
#   PLUTO_LUA_ZIP  your own capture of the nine r5369 Multiplayer interface scripts
#   UNC            1 enables UNC and live Steam switching in Multiplayer and Zombies (link, package)
#   UNC_ASSETS     optional directory with your own prepared UNC menu bytecode (package)
#   MP_NATIVE_AUDIO_DIR  directory with your own three native Multiplayer audio source files (link)
set -eu -o pipefail
[ $# -ge 1 ] || { sed -n '2,40p' "$0"; exit 2; }
mkdir -p "$1"; ROOT=$(cd "$1" && pwd); shift
case $ROOT in *[[:space:]:]*)
  echo "setup: the build folder '$ROOT' has a space or a colon in its path. The Unicorn build cannot work there" >&2
  echo "setup: (it fails with errors such as \"call to undeclared library function 'memalign'\"). Use a folder such as ~/bo2-build." >&2
  exit 1;;
esac
HERE=$(cd "$(dirname "$0")" && pwd)
STAGES=${*:-check source deps convert fold link package}
APP=${BO2MAC_APP:-/Applications/Black Ops II.app}
INPUTS=${BO2_INPUTS:-$HOME/.bo2-native/steam}
MODES=${MODES:-sps mps zms}
JOBS=${JOBS:-3}
UPSTREAM=218dc8040956c0ec033eed02fe39866b7967892a   # bo2-mac v0.2.0-test.4
VPX=v1.15.2
TCI=e3f075a62742913bb734a55a474aec65c9e5745e          # github.com/1rhino2/unicorn-tci
HKSC=afa5ace6b2d11891b094ca637ccc772b9ef4ea59         # github.com/Jake-NotTheMuss/hksc
LINK_REV=0.8.21-r4
ONLINE=${ONLINE:-1}
PRIVATE_SERVER=${PRIVATE_SERVER:-1}
# The link stage changes folder, so the scripts' path is made absolute here.
if [ -n "${PLUTO_LUA_ZIP:-}" ]; then
  [ -f "$PLUTO_LUA_ZIP" ] || { echo "setup: PLUTO_LUA_ZIP does not name a file" >&2; exit 1; }
  PLUTO_LUA_ZIP=$(cd "$(dirname "$PLUTO_LUA_ZIP")" && pwd)/$(basename "$PLUTO_LUA_ZIP")
  case $PLUTO_LUA_ZIP in *" "*) { echo "setup: PLUTO_LUA_ZIP must be a path without spaces" >&2; exit 1; };; esac
fi
if [ -n "${MP_NATIVE_AUDIO_DIR:-}" ]; then
  MP_NATIVE_AUDIO_DIR=$(cd "$MP_NATIVE_AUDIO_DIR" && pwd) || { echo "setup: MP_NATIVE_AUDIO_DIR does not name a folder" >&2; exit 1; }
fi
# Multiplayer's private-server link compiles nine interface scripts that only a capture from your own server provides.
mp_private() { [ "$PRIVATE_SERVER" = 1 ] && [ -n "${PLUTO_LUA_ZIP:-}" ]; }
builds_graphics_menu() {
  case " $MODES " in *" mps "*|*" zms "*) return 0;; *) return 1;; esac
}
[ -n "$MODES" ] || { echo "setup: MODES is empty" >&2; exit 1; }
for mode in $MODES; do
  case $mode in sps|mps|zms) ;; *) echo "setup: MODES may only hold sps, mps and zms (got '$mode')" >&2; exit 1;; esac
done
UNC=${UNC:-0}
if [ "$UNC" = 1 ]; then
  case " $MODES " in *" mps "*|*" zms "*) ;; *) echo "setup: UNC requires Multiplayer or Zombies" >&2; exit 1;; esac
  if [ "$PRIVATE_SERVER" != 1 ] || [ "$ONLINE" != 1 ]; then
    echo "setup: UNC requires PRIVATE_SERVER=1 and ONLINE=1" >&2
    exit 1
  fi
  case " $MODES " in
    *" mps "*) mp_private || { echo "setup: Multiplayer UNC requires PLUTO_LUA_ZIP" >&2; exit 1; } ;;
  esac
fi
exe_of() { case $1 in sps) echo t6sp;; mps) echo t6mp;; zms) echo t6zm;; esac; }
say() { echo "[$(date +%H:%M:%S)] $*"; }
die() { echo "setup: $*" >&2; exit 1; }

stage_check() {
  [ "$(uname -m)" = arm64 ] || die "an Apple silicon Mac is needed"
  for tool in git python3 xcodegen cmake make; do command -v $tool >/dev/null || die "$tool is not installed"; done
  xcrun --sdk iphoneos --show-sdk-path >/dev/null || die "Xcode with the iPhone SDK is not installed"
  [ -d "$APP/Contents/Resources/toolchain/llvm@17" ] || die "bo2-mac's tools were not found in $APP (set BO2MAC_APP)"
  # Missing, packed, damaged or wrong-version executables are found here, in seconds, not after an hour of setup.
  # shellcheck disable=SC2086
  python3 "$HERE/check_inputs.py" "$INPUTS" --modes $MODES || die "fix the executable problems above, then run this again"
  tools=$(cat "$APP/Contents/Resources/version" 2>/dev/null || true)
  case $tools in *"${UPSTREAM:0:7}"*) ;; *) say "warning: bo2-mac's tools are '$tools'; this setup was tested with ${UPSTREAM:0:7}";; esac
  free=$(df -g "$ROOT" | awk 'NR==2 {print $4}')
  [ "$free" -ge "${MIN_FREE_GB:-30}" ] || die "$ROOT has $free GB free; 30 is asked for (MIN_FREE_GB overrides)"
  say "check passed"
}

stage_source() {
  ln -sfn "$APP/Contents/Resources/toolchain" "$ROOT/tc"
  ln -sfn "$HERE" "$ROOT/ios"
  if [ ! -f "$ROOT/conversion/.ios-patched" ]; then
    rm -rf "$ROOT/conversion"
    git clone -q https://github.com/adrbn/bo2-mac "$ROOT/conversion"
    git -C "$ROOT/conversion" -c advice.detachedHead=false checkout -q $UPSTREAM
    git -C "$ROOT/conversion" apply -p1 "$HERE/runtime.patch"
    touch "$ROOT/conversion/.ios-patched"
  fi
  if [ ! -f "$ROOT/conversion/.ios-frame-timing" ]; then
    git -C "$ROOT/conversion" apply -p1 "$HERE/frame-timing.patch"
    touch "$ROOT/conversion/.ios-frame-timing"
  fi
  if [ ! -f "$ROOT/conversion/.ios-render-pump" ]; then
    git -C "$ROOT/conversion" apply -p1 "$HERE/render-pump.patch"
    touch "$ROOT/conversion/.ios-render-pump"
  fi
  if [ ! -f "$ROOT/conversion/.ios-controller-friction" ]; then
    git -C "$ROOT/conversion" apply -p1 "$HERE/controller-friction.patch"
    touch "$ROOT/conversion/.ios-controller-friction"
  fi
  if [ ! -f "$ROOT/conversion/.ios-frame-prep" ]; then
    git -C "$ROOT/conversion" apply -p1 "$HERE/frame-prep.patch"
    touch "$ROOT/conversion/.ios-frame-prep"
  fi
  # The 0.8.21 runtime changes come last, on top of the patches above (font fix, PulseEvent, rumble, frame cap, ...).
  if [ ! -f "$ROOT/conversion/.ios-release-0.8.21" ]; then
    git -C "$ROOT/conversion" apply -p1 "$HERE/release-0.8.21.patch"
    touch "$ROOT/conversion/.ios-release-0.8.21"
  fi
  if [ ! -f "$ROOT/conversion/.ios-dlc-zone-names" ]; then
    git -C "$ROOT/conversion" apply -p1 "$HERE/dlc-zone-names.patch"
    touch "$ROOT/conversion/.ios-dlc-zone-names"
  fi
  if [ ! -f "$ROOT/conversion/.ios-unc-switch" ]; then
    # The upstream Winsock table uses CRLF even in the macOS checkout.
    git -C "$ROOT/conversion" apply --ignore-space-change -p1 "$HERE/unc-switch.patch"
    touch "$ROOT/conversion/.ios-unc-switch"
  fi
  if [ ! -f "$ROOT/conversion/.ios-metal-state-cache" ]; then
    git -C "$ROOT/conversion" apply --ignore-space-change -p1 "$HERE/metal-state-cache.patch"
    touch "$ROOT/conversion/.ios-metal-state-cache"
  fi
  if [ ! -f "$ROOT/conversion/.ios-render-probe-overhead" ]; then
    git -C "$ROOT/conversion" apply --ignore-space-change -p1 "$HERE/render-probe-overhead.patch"
    touch "$ROOT/conversion/.ios-render-probe-overhead"
  fi
  say "source ready"
}

stage_deps() {
  mkdir -p "$ROOT/deps"; cd "$ROOT/deps"
  if [ ! -f vpx-ios/libvpx.a ]; then
    [ -d libvpx-src ] || git -c advice.detachedHead=false clone -q --depth 1 --branch $VPX https://github.com/webmproject/libvpx libvpx-src
    mkdir -p vpx-ios
    (cd vpx-ios && ../libvpx-src/configure --target=arm64-darwin-gcc --disable-examples --disable-tools \
        --disable-docs --disable-unit-tests --disable-vp8-encoder --disable-vp9-encoder >configure.log \
      && make -j"$JOBS" >build.log 2>&1) || die "libvpx did not build; see $ROOT/deps/vpx-ios/build.log"
  fi
  if [ ! -f tci-device/libunicorn.a ]; then
    if [ ! -d interpreter ]; then
      git clone -q https://github.com/1rhino2/unicorn-tci interpreter
      git -C interpreter -c advice.detachedHead=false checkout -q $TCI
    fi
    cmake -S interpreter/unicorn-engine-sys-tci -B tci-device -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_ARCHITECTURES=arm64 \
      -DCMAKE_OSX_DEPLOYMENT_TARGET=16.0 -DCMAKE_OSX_SYSROOT="$(xcrun --sdk iphoneos --show-sdk-path)" \
      -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF -DUNICORN_ARCH=x86 -DUNICORN_INTERPRETER=ON \
      -DUNICORN_LEGACY_STATIC_ARCHIVE=ON -DUNICORN_BUILD_TESTS=OFF -DUNICORN_INSTALL=OFF >tci.log 2>&1 \
      || die "Unicorn could not be configured; see $ROOT/deps/tci.log"
    [ -s tci-device/config-host.mak ] || { rm -rf tci-device; die "Unicorn's configure step failed (no config-host.mak); see $ROOT/deps/tci.log"; }
    cmake --build tci-device -j"$JOBS" >>tci.log 2>&1 || die "Unicorn did not build; see $ROOT/deps/tci.log"
  fi
  if builds_graphics_menu && [ ! -x hksc/src/hksc ]; then
    if [ ! -d hksc ]; then
      git clone -q https://github.com/Jake-NotTheMuss/hksc hksc
      git -C hksc -c advice.detachedHead=false checkout -q $HKSC
    fi
    (cd hksc && ./configure --game=t6 --multi-plat --release >configure.log 2>&1 && make -j"$JOBS" >build.log 2>&1) \
      || die "Hksc did not build; see $ROOT/deps/hksc/build.log"
  fi
  for lib in vpx-ios/libvpx.a tci-device/libunicorn.a; do
    xcrun lipo -archs "$lib" | grep -qx arm64 || die "$lib is not an arm64 library"
  done
  say "deps ready"
}

# A mode is converted once its lift wrote the unit list and the stub object.
converted() { [ -s "$ROOT/conversion/boot_cache/$1/ios-units.json" ] && [ -s "$ROOT/conversion/boot_cache/$1/stubs.ios.o" ]; }

stage_convert() {
  todo=""; for mode in $MODES; do converted "$mode" || todo="$todo $mode"; done
  if [ -n "$todo" ]; then
    say "converting$todo; progress is in $ROOT/conversion/boot_cache/<mode>/ios-lift.log"
    # bo2-mac's own clang finds no system headers on some Macs unless it is told where the macOS SDK is
    # ("unknown type name 'ldiv_t'" while compiling the interpose stubs).
    # shellcheck disable=SC2086
    SDKROOT="${SDKROOT:-$(xcrun --sdk macosx --show-sdk-path)}" python3 -u "$HERE/convert_modes.py" "$ROOT/conversion" "$ROOT/tc" "$INPUTS" --modes $todo --built $MODES --lift-only --jobs 2
  fi
  say "convert ready"
}

stage_fold() {
  for mode in $MODES; do
    converted "$mode" || die "$mode is not converted yet"
    # The folded objects go next to the unit list, where the link looks for them.
    FOLD_OUT="$ROOT/conversion/boot_cache/$mode" bash "$HERE/fold_modes.sh" "$ROOT" "$mode" "$JOBS" \
      || die "$mode: some slices did not compile; see the .FAILED files in $ROOT/conversion/boot_cache/$mode"
  done
  say "fold ready"
}

stage_link() {
  cd "$ROOT"
  ln -sfn "$HERE" "$ROOT/ios"
  for mode in $MODES; do
    local options=()
    if [ "$mode" != sps ]; then
      [ -x deps/hksc/src/hksc ] || die "Hksc is not built; run the deps stage"
      options+=(--hksc deps/hksc/src/hksc)
      [ "$ONLINE" = 1 ] && options+=(--online)
      if [ "$mode" = zms ] && [ "$PRIVATE_SERVER" = 1 ]; then options+=(--private-server); fi
      if [ "$mode" = mps ] && mp_private; then
        options+=(--private-server --lua-zip "$PLUTO_LUA_ZIP")
      fi
      [ "$UNC" != 1 ] || options+=(--unc)
    fi
    # A framework is kept only if it was linked with the same transports.
    [ -z "${NO_INTERP_LIFT:-}" ] || options+=(--no-interp-lift)
    [ -z "${NO_NATIVE_REVERB:-}" ] || options+=(--no-native-reverb)
    # (LINK_REV changes whenever the link itself changes, so a folder from an older release relinks.)
    local revision="$LINK_REV"
    if [ "$mode" = mps ] && [ -n "${MP_NATIVE_AUDIO_DIR:-}" ]; then
      local audio_dir="$MP_NATIVE_AUDIO_DIR"
      local audio_digest
      audio_digest=$(shasum -a 256 "$audio_dir/snd_lerp4_mix.c" "$audio_dir/snd_resample_stereo.c" \
        "$audio_dir/snd_resample_mono.c" | shasum -a 256 | cut -d ' ' -f 1) || die "check MP_NATIVE_AUDIO_DIR"
      revision="$revision-$audio_digest"
      options+=(--native-mp-audio "$audio_dir")
    fi
    options+=(--rev "$revision")
    local option_key
    printf -v option_key '%q ' "${options[@]}"
    if [ -s "device/$mode/$mode.framework/$mode" ] && [ -f "device/$mode/$mode.framework/Info.plist" ] &&
       [ "$(cat "device/$mode/link-options" 2>/dev/null)" = "$option_key" ]; then continue; fi
    say "linking $mode"
    rm -f "device/$mode/$mode.framework/Info.plist" "device/$mode/link-options"
    python3 -u "$HERE/link_mode.py" "$ROOT" "$mode" --vpx deps/vpx-ios/libvpx.a --unicorn deps/tci-device/libunicorn.a "${options[@]}" \
      >"link-$mode.log" 2>&1 || die "$mode did not link; see $ROOT/link-$mode.log"
    printf '%s\n' "$option_key" >"device/$mode/link-options"
  done
  if [ "$PRIVATE_SERVER" = 1 ] && ! mp_private; then
    case " $MODES " in *" mps "*) say "Multiplayer has no private-server transport: PLUTO_LUA_ZIP is not set";; esac
  fi
  say "link ready"
}

stage_package() {
  [ -n "${BUNDLE_ID:-}" ] || die "set BUNDLE_ID for the package stage"
  mkdir -p "$ROOT/out" "$ROOT/package-work"
  local options=()
  if [ -n "${TEAM:-}" ]; then options+=(--team "$TEAM"); else options+=(--unsigned); fi
  [ -n "${GAME_ZIP:-}" ] || options+=(--shell-only)
  [ -z "${LIBRARY_ORIGIN:-}" ] || options+=(--library-origin "$LIBRARY_ORIGIN")
  [ -z "${SERVER_IP:-}" ] || options+=(--private-server "$SERVER_IP")
  [ -z "${RECEIPT:-}" ] || options+=(--receipt "$RECEIPT")
  [ -z "${GAME_FILE_CATALOG:-}" ] || options+=(--game-file-catalog "$GAME_FILE_CATALOG")
  [ -z "${MP_MATCH_RULES:-}" ] || options+=(--mp-match-rules "$MP_MATCH_RULES")
  if [ "$UNC" = 1 ]; then
    if [ -z "${UNC_ASSETS:-}" ]; then
      UNC_ASSETS="$ROOT/unc-menus"
      python3 "$HERE/unc/prepare_menus.py" "$ROOT/deps/hksc/src/hksc" "$UNC_ASSETS" --modes $MODES
    fi
    options+=(--unc-assets "$UNC_ASSETS")
  fi
  # shellcheck disable=SC2086
  python3 "$HERE/package_game.py" "$ROOT" "${GAME_ZIP:-none}" "$ROOT/out/BlackOpsII.ipa" "$ROOT/package-work" \
    --bundle-id "$BUNDLE_ID" --modes $MODES "${options[@]}"
  say "IPA: $ROOT/out/BlackOpsII.ipa"
}

for stage in $STAGES; do
  case $stage in
    check|source|deps|convert|fold|link|package) "stage_$stage";;
    *) die "unknown stage: $stage";;
  esac
done
