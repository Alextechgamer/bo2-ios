"""Build a personal all-mode IPA on a Mac with Xcode and XcodeGen.

By default the app is signed with your Xcode team and carries the game files.
--unsigned leaves signing to a tool such as SideStore or a signing service.
--shell-only leaves the game files out; they are then installed from the app.
The output volume needs space for the unpacked game, the app and the final ZIP.
"""
import argparse
import hashlib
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
from runtime_catalog import LIMITATION, write_catalog

ALL_MODES = ("sps", "mps", "zms")
EXECUTABLES = {"sps": "t6sp.exe", "mps": "t6mp.exe", "zms": "t6zm.exe"}


def command(*args):
    subprocess.run([str(a) for a in args],check=True)

def add_iphone_icon(app, info, source):
    for scale in (2, 3):
        size = 60 * scale
        command("sips", "-s", "format", "png", "-z", size, size, source,
                "--out", app / f"AppIcon60x60@{scale}x.png")
    info["CFBundleIcons"] = {"CFBundlePrimaryIcon": {"CFBundleIconFiles": ["AppIcon60x60"]}}


def stage_hijacked_assets(source, app):
    data = source.read_bytes()
    if hashlib.sha256(data).hexdigest() != "367d46967bb48699cd5bc00c8439a6707ec1fbeb90a2ef9e87358dffc6e22391":
        raise ValueError("Unexpected Hijacked asset package")
    (app / "HijackedAssets.bin").write_bytes(data)


def package(root, game_zip, out, team, work, bundle_id, receipt, library_origin, lan_root, private_server,
            unsigned=False, shell_only=False, modes=ALL_MODES, unc_resources=None, app_icon=None,
            hijacked_iwd=None, gsc_compiler=None, hijacked_zone=None, hijacked_assets=None):
    MODES = tuple(mode for mode in ALL_MODES if mode in modes)
    if not MODES:
        raise ValueError("No game mode to package")
    if hijacked_assets and not hijacked_iwd:
        raise ValueError("Hijacked assets require the custom map inputs")
    if any((hijacked_iwd, gsc_compiler, hijacked_zone)) and (
            not all((hijacked_iwd, gsc_compiler, hijacked_zone)) or "zms" not in MODES):
        raise ValueError("Hijacked scripts require the IWD, decoded main zone, T6 compiler and Zombies mode")
    root, out, work = root.resolve(), out.resolve(), work.resolve()
    src = Path(__file__).resolve().parent
    # Require the linked game binary and generated memory sections of every listed mode before packaging.
    mode_dirs = {mode: (lan_root if lan_root and mode in ("mps", "zms") else root/"device") / mode for mode in MODES}
    # A mode joins private servers when its link left the converted memory sections next to the framework.
    private = {mode: mode != "sps" and (bool(lan_root) or (mode_dirs[mode]/"pluto_pe_sections.bin").is_file()) for mode in MODES}
    unc_joining = False
    unc_lobby_joining = False
    for mode, mode_dir in mode_dirs.items():
        binary = mode_dir/(mode+".framework")/mode
        sections = root/"conversion/boot_cache"/mode/"pe_sections.bin"
        if not sections.is_file() or not binary.is_file():
            raise RuntimeError(f"Missing full {mode} framework or PE sections")
        exports = subprocess.check_output(["xcrun","nm","-gUj",str(binary)],text=True).splitlines()
        if mode == "mps":
            unc_joining = {"_bo2_unc_start", "_bo2_unc_set_netfield_checksum", "_bo2_unc_set_map",
                           "_bo2_cmd_queue", "_ios_game_event"} <= set(exports)
            # Lobby joins need the guest-side party hooks as well; the export is only present in a runtime
            # linked with them (link_plutonium.py targets convert, conn_status, dw_register, session_mode, session_bit2).
            unc_lobby_joining = unc_joining and {"_bo2_unc_join_lobby", "_bo2_unc_lobby_poll"} <= set(exports)
        if not {"_bo2_ios_start","_bo2_ios_create_surface"} <= set(exports):
            raise ValueError(f"Incomplete {mode} runtime")
        if private[mode]:
            if not {"_bo2_pluto_start", "_bo2_cmd_queue", "_ios_game_event"} <= set(exports):
                raise ValueError(f"Missing private server entry points in {mode}")
            if not (mode_dir/"pluto_pe_sections.bin").is_file():
                raise ValueError(f"Missing private server sections for {mode}")
    settings=dict(PRODUCT_BUNDLE_IDENTIFIER=bundle_id,
                  GENERATE_INFOPLIST_FILE="YES",
                  INFOPLIST_KEY_UILaunchScreen_Generation="YES",INFOPLIST_KEY_UIRequiresFullScreen="YES",
                  INFOPLIST_KEY_UISupportedInterfaceOrientations="UIInterfaceOrientationLandscapeLeft UIInterfaceOrientationLandscapeRight",
                  CURRENT_PROJECT_VERSION="1",MARKETING_VERSION="0.8.24",IPHONEOS_DEPLOYMENT_TARGET="16.0",
                  SWIFT_VERSION="5.0",SWIFT_OBJC_BRIDGING_HEADER="SwiftBridge.h",
                  CLANG_CXX_LANGUAGE_STANDARD="c++17")
    settings.update(dict(CODE_SIGNING_ALLOWED="NO") if unsigned else
                    dict(DEVELOPMENT_TEAM=team,CODE_SIGN_STYLE="Automatic"))
    project=dict(name="BlackOpsII",targets={"BlackOpsII":dict(type="application",platform="iOS",
                 sources=["FullGame.m","TouchOverlay.m","UNCDirectory.m","UNCServerBrowser.m","UNCSession.mm","UNCProtocol.cpp","GameFileImport.m","GameFileSets.m","GameFileCheck.m","GameFileCheckView.m","LocalContent.m","BO2CustomMap.m","SteamServices",dict(path="SteamAuth",excludes=["COPYING","LICENSE-EXCEPTION.md","docs","UPSTREAM.md"])],
                 dependencies=[{"sdk":"Security.framework"},{"sdk":"GameController.framework"},{"sdk":"CoreMotion.framework"},{"sdk":"AuthenticationServices.framework"},{"sdk":"AVFAudio.framework"},
                               {"sdk":"liblzma.tbd"},{"sdk":"libz.tbd"}],settings={"base":settings})})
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
        shutil.copyfile(src/"SteamInstaller.h",stage/"SteamInstaller.h")
        for name in ("TouchOverlay.h","TouchOverlay.m"): shutil.copyfile(src/name,stage/name)
        for name in ("UNCDirectory.h","UNCDirectory.m","UNCServerBrowser.h","UNCServerBrowser.m"): shutil.copyfile(src/name,stage/name)
        for name in ("RunMemory.h","UNCMatchHost.h","UNCHost.h","UNCHostLAN.h","UNCHostForm.h","UNCJoin.h","UNCMatchMenu.inc","UNCSession.h","UNCSession.mm","UNCProtocol.h", "UNCPunch.h","UNCNetInfo.h","UNCQuickJoin.h","UNCFlow.h","UNCProtocol.cpp"): shutil.copyfile(src/name,stage/name)
        for name in ("GameFileImport.h","GameFileImport.m","GameFileSets.h","GameFileSets.m","GameFileCheck.h","GameFileCheck.m","GameFileCheckView.h","GameFileCheckView.m"): shutil.copyfile(src/name,stage/name)
        for name in ("LocalContent.h","LocalContent.m","BO2CustomMap.h","BO2CustomMap.m","BO2HijackedMap.h"): shutil.copyfile(src/name,stage/name)
        for name in ("BO2FrameCap.h","BO2TouchSprint.h","RunLogs.h"): shutil.copyfile(src/name,stage/name)
        shutil.copyfile(src/"SteamSignInBridge.h",stage/"SteamSignInBridge.h")
        shutil.copyfile(src/"SteamRuntimeProvider.h",stage/"SteamRuntimeProvider.h")
        shutil.copyfile(src/"SwiftBridge.h",stage/"SwiftBridge.h")
        shutil.copyfile(src/"InstalledContent.h",stage/"InstalledContent.h")
        shutil.copytree(src/"SteamAuth",stage/"SteamAuth")
        shutil.copytree(src/"SteamServices",stage/"SteamServices")
        shutil.copytree(src/"LocalZoneReader",stage/"LocalZoneReader")
        project["targets"]["BlackOpsII"]["sources"].extend(["LocalZoneReader/chunk.c","LocalZoneReader/local_zone.c"])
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
        artwork = src / "Artwork"
        add_iphone_icon(app, info, app_icon or artwork / "AppIcon.png")
        (app / "Artwork").mkdir(exist_ok=True)
        shutil.copyfile(artwork / "Launcher.jpg", app / "Artwork" / "Launcher.jpg")
        for name in ("Campaign", "Multiplayer", "Zombies"):
            shutil.copyfile(artwork / f"{name}.png", app / "Artwork" / f"{name}.png")
        # The session logs (Documents/Logs) show up in the Files app, so a player can send one in.
        info["UIFileSharingEnabled"] = True
        info["LSSupportsOpeningDocumentsInPlace"] = True
        info["NSLocalNetworkUsageDescription"] = "Connect to a private game server on your local network."
        info["NSMotionUsageDescription"] = "Use device rotation to aim when gyro aiming is enabled."
        info["BO2UNCJoiningEnabled"] = unc_joining
        info["BO2UNCLobbyJoiningEnabled"] = unc_lobby_joining
        # Full custom-map packages include the scripts, navigation and pinned asset image.
        info["BO2HijackedMapEnabled"] = bool(hijacked_assets)
        # Without this an iPhone shows at most 60 frames a second, whatever the game's own limit is.
        info["CADisableMinimumFrameDurationOnPhone"] = True
        info["UIFileSharingEnabled"] = True
        info["LSSupportsOpeningDocumentsInPlace"] = True
        if private_server:
            info["BO2PrivateServer"] = str(private_server)
        if library_origin:
            info["GameLibraryOrigin"] = library_origin
        info.setdefault("CFBundleURLTypes",[]).append(dict(CFBundleURLName="Steam library callback",
                                                         CFBundleURLSchemes=["bo2library"]))
        info_path.write_bytes(plistlib.dumps(info))
        notices=app/"SteamAuthNotices"
        notices.mkdir()
        for name in ("COPYING","LICENSE-EXCEPTION.md","UPSTREAM.md"):
            shutil.copyfile(src/"SteamAuth"/name,notices/name)
        shutil.copyfile(src/"SteamServices/Content/ZSTD-LICENSE",notices/"ZSTD-LICENSE")
        shutil.copyfile(src/"LocalZoneReader/COPYING",notices/"LocalZoneReader-COPYING")
        shutil.copyfile(src/"LocalZoneReader/NOTICE.md",notices/"LocalZoneReader-NOTICE.md")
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
        if unc_resources:
            shutil.copytree(unc_resources, app/"UNC")
        if hijacked_iwd:
            from prepare_hijacked_scripts import prepare
            from prepare_hijacked_navigation import prepare as prepare_navigation
            prepare(hijacked_iwd, gsc_compiler, app/"HijackedScripts", hijacked_zone)
            (app/"HijackedNavigation.bin").write_bytes(prepare_navigation(hijacked_zone))
            if hijacked_assets:
                stage_hijacked_assets(hijacked_assets, app)
        catalog=write_catalog(app, root, MODES)
        unverified=[entry["mode"] for entry in catalog["entries"] if not entry["originalToUnpackedVerified"]]
        if unverified:
            print("warning: downloaded-game compatibility is not verified for "+" ".join(unverified)+". "+LIMITATION+
                  " Run python3 ios/runtime_catalog.py <work-folder> for what is missing.",flush=True)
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
    p.add_argument("--unc-resources", type=Path, help="Private test resources prepared by prepare_unc_resources.py")
    p.add_argument("--app-icon", type=Path, help="Square opaque artwork for the iPhone home screen")
    p.add_argument("--hijacked-iwd", type=Path, help="Personal zm_hijacked.iwd for the custom Zombies map")
    p.add_argument("--gsc-compiler", type=Path, help="T6 gsc-tool executable for compiling Hijacked scripts")
    p.add_argument("--hijacked-zone", type=Path, help="Decoded Hijacked main zone containing the map entry script")
    p.add_argument("--hijacked-assets", type=Path, help="Converted HijackedAssets.bin from the native exporter")
    a=p.parse_args()
    if not a.unsigned and not a.team: p.error("--team is required unless --unsigned")
    package(a.root,a.game_zip,a.output,a.team,a.work,a.bundle_id,a.receipt,a.library_origin,a.lan_root,a.private_server,
            a.unsigned,a.shell_only,a.modes,a.unc_resources,a.app_icon,a.hijacked_iwd,a.gsc_compiler,a.hijacked_zone,a.hijacked_assets)
