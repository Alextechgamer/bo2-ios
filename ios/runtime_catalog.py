"""Fingerprint the packaged runtimes without confusing Steam and build inputs."""
import argparse
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path

MODES = ((202970, "sps", "t6sp.exe"), (202990, "mps", "t6mp.exe"), (212910, "zms", "t6zm.exe"))


def sha256(path):
    with Path(path).open("rb") as source:
        digest = hashlib.sha256()
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
        return digest.hexdigest()


def generate(app, build_root, modes=None):
    app, build_root = Path(app), Path(build_root)
    # This private record must come from the verified unpacking/build process.
    # Its absence is deliberately not inferred from file names or file presence.
    provenance_path = build_root / "runtime-provenance.json"
    provenance = json.loads(provenance_path.read_text()) if provenance_path.is_file() else {}
    entries = []
    for app_id, mode, executable in MODES:
        if modes is not None and mode not in modes:
            continue
        framework = app / "Frameworks" / (mode + ".framework") / mode
        sections = app / "Modes" / mode / "pe_sections.bin"
        original = build_root / "mac-game" / executable
        unpacked = build_root / "inputs" / (executable + ".unpacked.exe")
        original_hash = sha256(original) if original.is_file() else None
        unpacked_hash = sha256(unpacked) if unpacked.is_file() else None
        record = provenance.get(str(app_id), {})
        verified = (record.get("verified") is True and original_hash is not None and unpacked_hash is not None
                    and record.get("steamExecutableSHA256") == original_hash
                    and record.get("unpackedExecutableSHA256") == unpacked_hash
                    and record.get("executable") == executable)
        exports = subprocess.check_output(["xcrun", "nm", "-gUj", str(framework)], text=True).splitlines()
        entries.append(dict(appID=app_id, mode=mode, executable=executable,
                            steamExecutableSHA256=original_hash, unpackedExecutableSHA256=unpacked_hash,
                            frameworkSHA256=sha256(framework), sectionsSHA256=sha256(sections),
                            nativeProvider="_bo2_ios_set_steam_provider" in exports,
                            originalToUnpackedVerified=verified))
    return dict(version=1, entries=entries)


def write_catalog(app, build_root, modes=None):
    data = generate(app, build_root, modes)
    (Path(app) / "RuntimeCatalog.json").write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")
    return data


LIMITATION = ("Without it the app still builds and every mode plays from the first screen, but the Steam library "
              "screen will not offer Play for games downloaded in the app: it reports \"Downloaded-game compatibility "
              "has not been verified\".")


def provenance_problems(build_root, modes=None):
    """Why each mode's downloaded-game compatibility cannot be marked verified, as {mode: reason}.

    Uses the same evidence as generate(): the private provenance record and both executables under the build root.
    """
    build_root = Path(build_root)
    provenance_path = build_root / "runtime-provenance.json"
    try:
        provenance = json.loads(provenance_path.read_text()) if provenance_path.is_file() else None
    except ValueError:
        provenance = None
        unreadable = True
    else:
        unreadable = False
    problems = {}
    for app_id, mode, executable in MODES:
        if modes is not None and mode not in modes:
            continue
        original = build_root / "mac-game" / executable
        unpacked = build_root / "inputs" / (executable + ".unpacked.exe")
        record = provenance.get(str(app_id), {}) if isinstance(provenance, dict) else {}
        if unreadable:
            problems[mode] = f"{provenance_path} is not valid JSON"
        elif provenance is None:
            problems[mode] = f"there is no provenance record at {provenance_path}"
        elif record.get("verified") is not True or record.get("executable") != executable:
            problems[mode] = f"{provenance_path} has no verified record for app {app_id} ({executable})"
        elif not original.is_file():
            problems[mode] = f"the original Steam executable is not at {original}"
        elif not unpacked.is_file():
            problems[mode] = f"the unpacked executable is not at {unpacked}"
        elif record.get("steamExecutableSHA256") != sha256(original):
            problems[mode] = f"{original} does not match the SHA-256 in the provenance record"
        elif record.get("unpackedExecutableSHA256") != sha256(unpacked):
            problems[mode] = f"{unpacked} does not match the SHA-256 in the provenance record"
    return problems


def report_provenance(build_root, modes=None, strict=False):
    """Print what the build lacks to verify downloaded games. Returns False when strict and something is missing."""
    problems = provenance_problems(build_root, modes)
    if not problems:
        print("runtime provenance verified for: " + " ".join(m for _, m, _ in MODES if modes is None or m in modes))
        return True
    # In GitHub Actions the first line becomes an annotation on the run.
    prefix = ("::error::" if strict else "::warning::") if os.environ.get("GITHUB_ACTIONS") == "true" else ""
    print(prefix + "Downloaded-game compatibility cannot be verified for: " + " ".join(sorted(problems)) + ". " + LIMITATION)
    for mode in sorted(problems):
        print(f"  {mode}: {problems[mode]}")
    print("  To verify, put the record your private unpacking process produced at runtime-provenance.json in the build "
          "folder, the original Steam executables in mac-game/ and the unpacked ones in inputs/ (as <exe>.unpacked.exe).")
    return not strict


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description="Check the evidence for downloaded-game compatibility before a build.")
    parser.add_argument("build_root", type=Path)
    parser.add_argument("--modes", nargs="+", choices=[m for _, m, _ in MODES])
    parser.add_argument("--strict", action="store_true", help="fail when any listed mode cannot be verified")
    args = parser.parse_args()
    sys.exit(0 if report_provenance(args.build_root, args.modes, args.strict) else 1)
