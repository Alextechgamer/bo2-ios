"""Run the offline Steam DLC ownership/download-policy tests on macOS."""
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(prefix="bo2-dlc-tests-") as temporary:
    work = Path(temporary)
    objects = []
    for name in ("chunk_zip", "lzma_shim", "zstd_edu"):
        obj = work / (name + ".o")
        subprocess.run(["xcrun", "clang", "-c", str(root / "SteamServices/Content" / (name + ".c")),
                        "-o", str(obj)], check=True)
        objects.append(obj)
    # The Swift sources call BO2SteamDownloadFolder() and BO2ChooseAppGameFiles(), which the game-file sources define.
    for name in ("GameFileSets", "GameFileImport", "GameFileCheck"):
        obj = work / (name + ".o")
        subprocess.run(["xcrun", "clang", "-fobjc-arc", "-Wno-unused-function", "-I", str(root),
                        "-c", str(root / (name + ".m")), "-o", str(obj)], check=True)
        objects.append(obj)
    sources = sorted((root / "SteamServices").rglob("*.swift"))
    sources += [root / path for path in ("SteamAuth/Proto/SteamProtoMessages.swift",
                "SteamAuth/Core/SteamError.swift", "SteamAuth/Helpers/SteamLog.swift",
                "tests/SteamDLCTests.swift")]
    executable = work / "dlc-tests"
    subprocess.run(["xcrun", "swiftc", "-swift-version", "5", "-parse-as-library",
                    "-import-objc-header", str(root / "SwiftBridge.h"),
                    *map(str, sources), *map(str, objects), "-lz", "-llzma", "-framework", "Foundation",
                    "-o", str(executable)], check=True)
    subprocess.run([str(executable)], check=True, timeout=30)
