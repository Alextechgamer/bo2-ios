"""Prepare private UNC test resources from the iOS integration handoff."""
import argparse
import hashlib
from pathlib import Path
import shutil
import subprocess
import tempfile
from zipfile import ZipFile


def compile_lua(compiler, source, destination):
    destination.parent.mkdir(parents=True, exist_ok=True)
    subprocess.run([compiler, "-s", "-mwindows", "-m32", "-o", destination, source], check=True)
    if not destination.read_bytes().startswith(bytes.fromhex("1b4c7561510d0104040404")):
        raise ValueError(f"Unexpected T6 chunk header in {destination.name}")


def prepare(kit, stock, compiler, output, frontend=None):
    browser = kit / "reference/pc/Game/Client/Executable/modules/lui_pc/server_browser"
    archive = kit / "kennel/PROJECT_KENNEL_COMPLETE_NATIVE_HANDOFF_20261028.zip"
    output.parent.mkdir(parents=True, exist_ok=True)
    if output.exists():
        raise FileExistsError(output)
    with tempfile.TemporaryDirectory(dir=output.parent) as temp:
        work = Path(temp)
        payload = work / "UNC"
        ui = payload / "ui"
        for name in ("pc_index_browser", "pc_server_list"):
            compile_lua(compiler, browser / (name + ".lua"), ui / (name + ".luac"))
        compile_lua(compiler, kit / "reference/pc/ui/t6/kennel.lua", ui / "kennel.luac")
        compile_lua(compiler, Path(__file__).with_name("unc_mainmenu.lua"), ui / "mainmenu.luac")
        compile_lua(compiler, Path(__file__).with_name("zombie_ready.lua"), ui / "zombie_ready.luac")
        data_module = work / "directory.lua"
        data_module.write_text('return "' + 'Q' * 65536 + '"\n')
        compile_lua(compiler, data_module, ui / "directory.luac")
        with ZipFile(stock) as scripts:
            digest = hashlib.sha256()
            for name in sorted(scripts.namelist()):
                digest.update(name.encode() + b"\0" + hashlib.sha256(scripts.read(name)).digest())
            if digest.hexdigest() != "bf8c192ce5d6a22ea1304c14c76faac3cd0db0c8551f09b2e7613ac5c414078d":
                raise ValueError("Unsupported Multiplayer menu pack")
            source = work / "optionssettings.lua"
            source.write_bytes(scripts.read("ui/t6/menus/optionssettings.lua") + b"\n" +
                               Path(__file__).with_name("unc_options.lua").read_bytes())
            compile_lua(compiler, source, ui / "optionssettings.luac")
        with ZipFile(archive) as assets:
            manifest = assets.read("compiled_pc_assets/MANIFEST.sha256").decode().splitlines()
            hashes = {name: digest for digest, name in (line.split(None, 1) for line in manifest if line.strip())}
            for name in ("kennel_game.ff", "kennel_game.ipak", "kennel_pc.all.sabl", "kennel_pc.all.sabs"):
                path = "core/" + name
                destination = payload / ("zone/all" if name.endswith((".ff", ".ipak")) else "sound") / name
                destination.parent.mkdir(parents=True, exist_ok=True)
                with assets.open("compiled_pc_assets/" + path) as src, destination.open("wb") as dst:
                    shutil.copyfileobj(src, dst)
                with destination.open("rb") as data:
                    digest = hashlib.sha256()
                    for block in iter(lambda: data.read(1024 * 1024), b""):
                        digest.update(block)
                if digest.hexdigest() != hashes[path]:
                    raise ValueError(f"Corrupt Kennel resource: {name}")
        if frontend:
            shutil.copyfile(frontend, payload / "zone/all/kennel_frontend.ff")
        payload.rename(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("kit", "stock", "compiler", "output"):
        parser.add_argument(arg, type=Path)
    parser.add_argument("--kennel-frontend", type=Path, help="Fastfile from build_kennel_frontend.py")
    args = parser.parse_args()
    prepare(args.kit, args.stock, args.compiler, args.output, args.kennel_frontend)
