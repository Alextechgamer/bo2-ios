"""Compile the kit's UNC menus and directory module using T6 Hksc."""

import argparse
from pathlib import Path
import subprocess
import tempfile


HEADER = bytes.fromhex("1b4c7561510d0104040404")


def prepare(compiler: Path, output: Path, modes: list) -> None:
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output) as folder:
        temporary = Path(folder)
        directory = temporary / "directory.lua"
        directory.write_text('return "' + "Q" * 65536 + '"\n', encoding="ascii")
        menus = Path(__file__).resolve().parent / "menus"
        inputs = [(directory, "directory.luac")]
        if "mps" in modes:
            inputs.append((menus/"multiplayer.lua", "mainmenu.luac"))
        if "zms" in modes:
            inputs.append((menus/"zombies.lua", "mainmenu_zm.luac"))
        for source, name in inputs:
            target = temporary / name
            subprocess.run([str(compiler.resolve()), "-s", "-mwindows", "-m32", "-o", str(target), str(source)],
                           check=True)
            if not target.read_bytes().startswith(HEADER):
                raise ValueError(f"{name} has an unsupported T6 bytecode header")
        for _, name in inputs:
            (temporary / name).replace(output / name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("compiler", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--modes", nargs="+", choices=("sps", "mps", "zms"), default=("mps", "zms"))
    args = parser.parse_args()
    prepare(args.compiler, args.output, args.modes)
