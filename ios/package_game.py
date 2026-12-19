"""Build a personal all-mode IPA on a Mac with Xcode and XcodeGen.

By default the app is signed with your Xcode team and carries the game files.
--unsigned leaves signing to a tool such as SideStore or a signing service.
--shell-only leaves the game files out; they are then installed from the app.
The output volume needs space for the unpacked game, the app and the final ZIP.
"""
import argparse
from contextlib import nullcontext
from ipaddress import IPv4Address
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import tempfile
from zipfile import ZipFile, ZIP_DEFLATED
from runtime_catalog import write_catalog

ALL_MODES = ("sps", "mps", "zms")
EXECUTABLES = {"sps": "t6sp.exe", "mps": "t6mp.exe", "zms": "t6zm.exe"}
UNC_SOURCES = ("UNCDirectory.m", "UNCServerBrowser.m", "UNCSession.mm", "UNCProtocol.cpp")
UNC_EXPORTS = {
    "_bo2_unc_frontend_prepare", "_bo2_unc_start", "_bo2_unc_join_lobby", "_bo2_unc_host_crossplay_start",
    "_bo2_unc_relay_begin", "_bo2_steam_switch_request", "_bo2_steam_switch_result",
    "_bo2_steam_switch_pending", "_bo2_dw_route_native",
    "_bo2_cmd_queue", "_bo2_unc_set_netfield_checksum", "_ios_game_event",
}


def command(*args):
    subprocess.run([str(a) for a in args],check=True)


def package(root, game_zip, out, team, work, bundle_id, receipt, library_origin, lan_root, private_server,
            unsigned=False, shell_only=False, modes=ALL_MODES, game_file_catalog=None, mp_match_rules=None,
            unc_assets=None):
    MODES = tuple(mode for mode in ALL_MODES if mode in modes)
    if not MODES:
        raise ValueError("No game mode to package")
    if mp_match_rules and ("mps" not in MODES or not 0 < mp_match_rules.stat().st_size <= 1024 * 1024):
        raise ValueError("MP match rules require Multiplayer and a compiled script of at most 1 MiB")
    unc_chunks = {}
    unc_modes = tuple(mode for mode in MODES if unc_assets and mode in ("mps", "zms"))
    if unc_assets:
        if not unc_modes:
            raise ValueError("UNC assets require Multiplayer or Zombies")
        menu_names = {"mps": "mainmenu.luac", "zms": "mainmenu_zm.luac"}
        names = ["directory.luac", *(menu_names[mode] for mode in unc_modes)]
        if "mps" in unc_modes and (unc_assets/"optionssettings.luac").exists():
            names.append("optionssettings.luac")
        for name in names:
            path = unc_assets / name
            if not path.is_file() or path.stat().st_size > 1024 * 1024:
                raise ValueError(f"Missing or oversized UNC menu: {path}")
            chunk = path.read_bytes()
            if not chunk.startswith(bytes.fromhex("1b4c7561510d0104040404")):
                raise ValueError(f"Incompatible T6 bytecode: {path}")
            unc_chunks[name] = chunk
        if b"Q" * 65536 not in unc_chunks["directory.luac"]:
            raise ValueError("The UNC directory module is missing its reserved response space")
    root, out, work = root.resolve(), out.resolve(), work.resolve()
    src = Path(__file__).resolve().parent
    # Require the linked game binary and generated memory sections of every listed mode before packaging.
    mode_dirs = {mode: (lan_root if lan_root and mode in ("mps", "zms") else root/"device") / mode for mode in MODES}
    # A mode joins private servers when its link left the converted memory sections next to the framework.
    private = {mode: mode != "sps" and (bool(lan_root) or (mode_dirs[mode]/"pluto_pe_sections.bin").is_file()) for mode in MODES}
    for mode, mode_dir in mode_dirs.items():
        binary = mode_dir/(mode+".framework")/mode
        sections = root/"conversion/boot_cache"/mode/"pe_sections.bin"
        if not sections.is_file() or not binary.is_file():
            raise RuntimeError(f"Missing full {mode} framework or PE sections")
        exports = subprocess.check_output(["xcrun","nm","-gUj",str(binary)],text=True).splitlines()
        if not {"_bo2_ios_start","_bo2_ios_create_surface"} <= set(exports):
            raise ValueError(f"Incomplete {mode} runtime")
        if mode in unc_modes and not UNC_EXPORTS <= set(exports):
            raise ValueError(f"The {mode} framework was not linked with UNC and live Steam switching")
        if private[mode]:
            if not {"_bo2_pluto_start", "_bo2_cmd_queue", "_ios_game_event"} <= set(exports):
                raise ValueError(f"Missing private server entry points in {mode}")
            if not (mode_dir/"pluto_pe_sections.bin").is_file():
                raise ValueError(f"Missing private server sections for {mode}")
    settings=dict(PRODUCT_BUNDLE_IDENTIFIER=bundle_id,
                  GENERATE_INFOPLIST_FILE="YES",
                  INFOPLIST_KEY_UILaunchScreen_Generation="YES",INFOPLIST_KEY_UIRequiresFullScreen="YES",
                  INFOPLIST_KEY_UISupportedInterfaceOrientations="UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
                  CURRENT_PROJECT_VERSION="1",MARKETING_VERSION="0.8.21",IPHONEOS_DEPLOYMENT_TARGET="16.0",
                  SWIFT_VERSION="5.0",SWIFT_OBJC_BRIDGING_HEADER="SwiftBridge.h")
    settings.update(dict(CODE_SIGNING_ALLOWED="NO") if unsigned else
                    dict(DEVELOPMENT_TEAM=team,CODE_SIGN_STYLE="Automatic"))
    if unc_assets:
        settings.update(GCC_PREPROCESSOR_DEFINITIONS="$(inherited) BO2_WITH_UNC=1",
                        HEADER_SEARCH_PATHS="$(inherited) $(SRCROOT)", CLANG_CXX_LANGUAGE_STANDARD="c++17")
    file_sources = ("GameFileCheck", "GameFileCheckView", "GameFileImport", "GameFileSets")
    project=dict(name="BlackOpsII",targets={"BlackOpsII":dict(type="application",platform="iOS",
                 sources=["FullGame.m","TouchOverlay.m",*[name+".m" for name in file_sources],
                          "SteamServices",dict(path="SteamAuth",excludes=["COPYING","LICENSE-EXCEPTION.md","docs","UPSTREAM.md"])],
                 dependencies=[{"sdk":"AuthenticationServices.framework"},{"sdk":"AVFAudio.framework"},
                               {"sdk":"liblzma.tbd"},{"sdk":"libz.tbd"},
                               {"sdk":"CoreMotion.framework"},{"sdk":"GameController.framework"},
                               {"sdk":"UniformTypeIdentifiers.framework"}],settings={"base":settings})})
    if unc_assets:
        target = project["targets"]["BlackOpsII"]
        target["sources"].extend("unc/launcher/" + name for name in UNC_SOURCES)
        target["dependencies"].append({"sdk": "Security.framework"})
    out.parent.mkdir(parents=True,exist_ok=True)
    work.mkdir(parents=True,exist_ok=True)
    with (nullcontext() if shell_only else ZipFile(game_zip)) as game, tempfile.TemporaryDirectory(dir=work) as folder:
        stage=Path(folder)
        if game:
            names=set(game.namelist())
            required={EXECUTABLES[mode] for mode in MODES}
            if not required<=names or not any(n.startswith("zone/all/") for n in names):
                raise ValueError("Game archive is missing required mode or zone files")
            for name in names:
                if "\\" in name or Path(name).is_absolute() or ".." in Path(name).parts:
                    raise ValueError("Unsafe archive path")
            total=sum(f.file_size for f in game.infolist())
            if shutil.disk_usage(work).free < total+2*1024**3:
                raise RuntimeError("Insufficient space to stage the complete game on the selected volume")
        shutil.copyfile(src/"FullGame.m",stage/"FullGame.m")
        shutil.copyfile(src/"InstalledContent.h",stage/"InstalledContent.h")
        if unc_assets:
            shutil.copytree(src/"unc/launcher", stage/"unc/launcher")
            shutil.copytree(src/"unc/common", stage/"unc/common")
        for name in file_sources:
            for suffix in (".h", ".m"):
                shutil.copyfile(src/(name+suffix), stage/(name+suffix))
        shutil.copyfile(src/"SteamInstaller.h",stage/"SteamInstaller.h")
        for name in ("TouchOverlay.h","TouchOverlay.m","BO2FrameCap.h","BO2TouchSprint.h","RunLogs.h","RunMemory.h"):
            shutil.copyfile(src/name,stage/name)
        shutil.copyfile(src/"SteamSignInBridge.h",stage/"SteamSignInBridge.h")
        shutil.copyfile(src/"SteamRuntimeProvider.h",stage/"SteamRuntimeProvider.h")
        shutil.copyfile(src/"SwiftBridge.h",stage/"SwiftBridge.h")
        shutil.copytree(src/"SteamAuth",stage/"SteamAuth")
        shutil.copytree(src/"SteamServices",stage/"SteamServices")
        spec=stage/"project.json"
        spec.write_text(json.dumps(project))
        command("xcodegen","generate","--spec",spec)
        command("xcodebuild","-project",stage/"BlackOpsII.xcodeproj","-scheme","BlackOpsII",
                "-configuration","Release","-destination","generic/platform=iOS",
                *([] if unsigned else ["-allowProvisioningUpdates"]),"-derivedDataPath",stage/"Derived","build")
        app=stage/"Payload/BlackOpsII.app"
        app.parent.mkdir()
        shutil.move(str(stage/"Derived/Build/Products/Release-iphoneos/BlackOpsII.app"),app)
        # Use the exact identity/profile selected by Xcode, including personal-team signing.
        if not unsigned:
            details=subprocess.run(["codesign","-dvvv",str(app)],capture_output=True,text=True,check=True).stderr
            identity=next(line.partition("=")[2] for line in details.splitlines() if line.startswith("Authority=Apple Development:"))
            ent=stage/"entitlements.plist"
            ent.write_bytes(subprocess.check_output(["codesign","-d","--entitlements",":-",str(app)],stderr=subprocess.DEVNULL))
            plistlib.loads(ent.read_bytes())
        info_path=app/"Info.plist"
        info=plistlib.loads(info_path.read_bytes())
        # The session logs (Documents/Logs) show up in the Files app, so a player can send one in.
        info["UIFileSharingEnabled"] = True
        info["LSSupportsOpeningDocumentsInPlace"] = True
        info["NSLocalNetworkUsageDescription"] = "Connect to a private game server on your local network."
        # Without this an iPhone shows at most 60 frames a second, whatever the game's own limit is.
        info["CADisableMinimumFrameDurationOnPhone"] = True
        if private_server:
            info["BO2PrivateServer"] = str(private_server)
        if library_origin:
            info["GameLibraryOrigin"] = library_origin
        info.setdefault("CFBundleURLTypes",[]).append(dict(CFBundleURLName="Steam library callback",
                                                         CFBundleURLSchemes=["bo2library"]))
        if unc_assets:
            info["BO2UNCJoiningEnabled"] = True
            info["BO2UNCLobbyJoiningEnabled"] = True
            info["BO2UNCModes"] = list(unc_modes)
        info_path.write_bytes(plistlib.dumps(info))
        notices=app/"SteamAuthNotices"
        notices.mkdir()
        for name in ("COPYING","LICENSE-EXCEPTION.md","UPSTREAM.md"):
            shutil.copyfile(src/"SteamAuth"/name,notices/name)
        shutil.copyfile(src/"SteamServices/Content/ZSTD-LICENSE",notices/"ZSTD-LICENSE")
        shutil.copyfile(src/"CYPORT-LICENSE",notices/"CYPORT-LICENSE")
        # Without a receipt the app holds no account: every mode then starts on the signed-in Steam session.
        if receipt: shutil.copyfile(receipt, app/"SteamOwnership.plist")
        frameworks=app/"Frameworks"
        frameworks.mkdir(exist_ok=True)
        for mode in MODES:
            lib=frameworks/(mode+".framework")
            shutil.copytree(mode_dirs[mode]/lib.name,lib)
            if not unsigned: command("codesign","--force","--sign",identity,lib)
            dest=app/"Modes"/mode
            dest.mkdir(parents=True)
            shutil.copyfile(root/"conversion/boot_cache"/mode/"pe_sections.bin",dest/"pe_sections.bin")
            if private[mode]:
                shutil.copyfile(mode_dirs[mode]/"pluto_pe_sections.bin",dest/"pluto_pe_sections.bin")
        shaders = root/"BO2Shaders.metallib"
        if shaders.is_file():
            shutil.copyfile(shaders, app/shaders.name)
        if game: game.extractall(app/"Game")
        shutil.copyfile(game_file_catalog or src/"GameFileCatalog.json", app/"GameFileCatalog.json")
        if mp_match_rules: shutil.copyfile(mp_match_rules, app/"Modes/mps/match-rules.gsc")
        if unc_chunks:
            menu_folder = app/"UNC/ui"
            menu_folder.mkdir(parents=True)
            for name, chunk in unc_chunks.items():
                (menu_folder/name).write_bytes(chunk)
        write_catalog(app, root, MODES)
        if not unsigned:
            command("codesign","--force","--sign",identity,"--entitlements",ent,app)
            command("codesign","--verify","--deep","--strict",app)
        with tempfile.NamedTemporaryFile(dir=out.parent,delete=False) as f:
            tmp=Path(f.name)
        try:
            with ZipFile(tmp,"w",compression=ZIP_DEFLATED,compresslevel=1,allowZip64=True) as ipa:
                for file in sorted(app.rglob("*")):
                    if file.is_file():
                        ipa.write(file,file.relative_to(stage))
            with ZipFile(tmp) as ipa:
                bad=ipa.testzip()
                if bad: raise ValueError("IPA readback failed for "+bad)
            os.replace(tmp,out)
        finally:
            tmp.unlink(missing_ok=True)


if __name__=="__main__":
    p=argparse.ArgumentParser(description=__doc__)
    for name in ("root","game_zip","output","work"):
        p.add_argument(name,type=Path)
    p.add_argument("--team", help="Your Apple development team; required unless --unsigned")
    p.add_argument("--unsigned", action="store_true", help="Build without signing, for SideStore or a signing service")
    p.add_argument("--shell-only", action="store_true", help="Leave the game files out; game_zip is then ignored")
    p.add_argument("--bundle-id", required=True, help="Your registered app bundle identifier")
    p.add_argument("--receipt", type=Path, help="Your private Steam ownership plist; leave out for a build that holds no account")
    p.add_argument("--library-origin", help="HTTPS origin of your private installation service")
    p.add_argument("--lan-root", type=Path, help="Prebuilt LAN frameworks and sections in mps/ and zms/")
    p.add_argument("--modes", nargs="+", choices=ALL_MODES, default=list(ALL_MODES),
                   help="The modes to put in the app; each one listed must be linked")
    p.add_argument("--private-server", type=IPv4Address, help="Private IPv4 gateway preset for the Join menu and USB fallback")
    p.add_argument("--game-file-catalog", type=Path, help="Optional GameFileCatalog.json for checking your PC copy")
    p.add_argument("--mp-match-rules", type=Path, help="Your compiled Multiplayer match-rules script")
    p.add_argument("--unc-assets", type=Path, help="Directory with the compiled UNC menus")
    a=p.parse_args()
    if not a.unsigned and not a.team: p.error("--team is required unless --unsigned")
    package(a.root,a.game_zip,a.output,a.team,a.work,a.bundle_id,a.receipt,a.library_origin,a.lan_root,a.private_server,
            a.unsigned,a.shell_only,a.modes,a.game_file_catalog,a.mp_match_rules,a.unc_assets)
