#!/usr/bin/env python3
"""Check your unpacked game executables before a long build, and say in plain words what is wrong.

  check_inputs.py <folder> [--modes sps mps zms] [--github]

The folder must hold t6sp.exe.unpacked.exe, t6mp.exe.unpacked.exe and t6zm.exe.unpacked.exe (the ones of the modes
you build). The check reads only each file's PE header and its section bytes, exactly as the translation step does
later (ios/convert_modes.py), so it finds the same problems in seconds instead of after an hour of setup.
With --github every problem is also written as a workflow error annotation.
"""
import argparse
import hashlib
from pathlib import Path
import struct
import sys

from convert_modes import MODES   # (mode, exe, lift count, SHA-256 of the section bytes)

NAMES = {"sps": "Campaign", "mps": "Multiplayer", "zms": "Zombies"}


def problem(exe, folder):
    """None when the file is fine, otherwise one plain-language sentence."""
    name = exe + ".exe.unpacked.exe"
    path = folder / name
    if not path.is_file():
        near = sorted(p.name for p in folder.iterdir() if p.is_file() and exe in p.name.lower()) if folder.is_dir() else []
        if any(n.lower().endswith(".zip") for n in near):
            return f"{name} is missing: the folder holds a ZIP ({near[0]}). Unzip it and upload the files inside, not the ZIP."
        if exe + ".exe" in near:
            return (f"{name} is missing: only {exe}.exe is there. That is the file straight from Steam, which is wrapped in "
                    "copy protection. The build needs the unpacked copy (INSTALL.md, step 3).")
        if near:
            return (f"{name} is missing, but {near[0]} is there. The file name must be exactly {name} "
                    "(a browser may have added ' (1)' or changed the ending).")
        return "absent"
    data = path.read_bytes()
    size = len(data)
    if size < 1_000_000:
        return f"{name} is only {size} bytes. It is not a game executable (an upload may have been cut short or replaced by a web page)."
    if size > 60_000_000:
        return f"{name} is {size // 1_000_000} MB, far larger than an unpacked executable (about 10 to 13 MB). Is it the right file?"
    if data[:2] != b"MZ" or len(data) < 64:
        return f"{name} is not a Windows program file."
    pe, = struct.unpack_from("<I", data, 60)
    if pe + 24 > size or data[pe:pe + 4] != b"PE\0\0":
        return f"{name} is not a Windows program file."
    machine, count, = struct.unpack_from("<HH", data, pe + 4)
    if machine != 0x14c:
        return f"{name} is not a 32-bit Windows program. The game's executables are 32-bit."
    optional, = struct.unpack_from("<H", data, pe + 20)
    digest = hashlib.sha256()
    for i in range(count):
        at = pe + 24 + optional + 40 * i
        if at + 40 > size:
            return f"{name} is damaged (its section table is cut off)."
        length, offset = struct.unpack_from("<II", data, at + 16)
        if offset + length > size:
            return f"{name} is damaged (it ends before its last section). Upload it again."
        digest.update(data[offset:offset + length])
    expected = next(m[3] for m in MODES if m[1] == exe)
    if b".bind" in data[:4096]:
        return (f"{name} is still wrapped in Steam's copy protection. The build needs the unpacked copy "
                "(INSTALL.md, step 3).")
    if digest.hexdigest() != expected:
        return (f"{name} is a different version of the game than this kit supports (or a differently unpacked copy). "
                "Update the game in Steam to its current version, make the unpacked copy again, and check that the three files come from the same installation.")
    return None


def exe_name(mode):
    return next(m[1] for m in MODES if m[0] == mode) + ".exe.unpacked.exe"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--modes", nargs="+", choices=[m[0] for m in MODES], default=[m[0] for m in MODES])
    parser.add_argument("--allow-missing", action="store_true",
                        help="a mode whose file is not there at all is left out of the build instead of being an error")
    parser.add_argument("--github", action="store_true")
    args = parser.parse_args()
    folder = args.folder
    found = []
    failures = []
    left_out = []
    for mode, exe, _, _ in MODES:
        if mode not in args.modes:
            continue
        issue = problem(exe, folder)
        if issue == "absent":
            if args.allow_missing:
                left_out.append(mode)
            else:
                failures.append((mode, f"{exe}.exe.unpacked.exe is missing."))
        elif issue:
            failures.append((mode, issue))
        else:
            found.append(NAMES[mode])
    for mode in left_out:
        print(f"note: {NAMES[mode]} has no executable in the folder, so the app will not have that mode.")
        if args.github:
            print(f"::warning title={NAMES[mode]} left out::{exe_name(mode)} is not in the 'inputs' release; the app will be built without {NAMES[mode]}.")
    if args.allow_missing and not found and not failures:
        failures.append((args.modes[0], "none of t6sp.exe.unpacked.exe, t6mp.exe.unpacked.exe or t6zm.exe.unpacked.exe is in the folder."))
    for label in found:
        print(f"ok: {label} executable is the supported version")
    for mode, issue in failures:
        print(f"{NAMES[mode]}: {issue}")
        if args.github:
            print(f"::error title={NAMES[mode]} executable::{issue}")
    if failures:
        if args.github and len(failures) < len(args.modes) and found:
            print("::notice::You can build with fewer modes: leave out the missing ones (the app then has only the modes that passed).")
        sys.exit(1)


if __name__ == "__main__":
    main()
