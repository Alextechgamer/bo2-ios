"""Read the three named source files from a private Multiplayer audio archive."""

import argparse
from pathlib import Path
import sys
from zipfile import ZipFile

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from link_mode import NATIVE_AUDIO_FILES


def unpack(archive: Path, output: Path) -> None:
    with ZipFile(archive) as source:
        if sorted(source.namelist()) != sorted(NATIVE_AUDIO_FILES):
            raise ValueError("The audio archive must contain exactly the three named C files at its root")
        if any(not 0 < source.getinfo(name).file_size <= 1024 * 1024 for name in NATIVE_AUDIO_FILES):
            raise ValueError("Each audio source must be between one byte and 1 MiB")
        output.mkdir(parents=True, exist_ok=True)
        for name in NATIVE_AUDIO_FILES:
            (output/name).write_bytes(source.read(name))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    unpack(args.archive, args.output)
