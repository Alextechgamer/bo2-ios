"""Compile the supplied Hijacked IWD scripts for the T6 PC server VM."""
import argparse
import hashlib
import io
from pathlib import Path
import struct
import subprocess
import tempfile
from zipfile import ZipFile


IWD_SHA256 = "077fee9cdbd68aa2df42e9bc8819633b970a7c3a3c24101fafa956ddbd9d5b90"


def prepare(iwd, compiler, output):
    data = iwd.read_bytes()
    if hashlib.sha256(data).hexdigest() != IWD_SHA256:
        raise ValueError("Expected the supplied zm_hijacked.iwd")
    compiler = compiler.resolve(strict=True)
    output = output.resolve()
    if output.exists():
        raise FileExistsError(output)
    with tempfile.TemporaryDirectory(dir=output.parent) as workspace:
        work = Path(workspace)
        source = work / "source"
        with ZipFile(io.BytesIO(data)) as archive:
            names = sorted(n for n in archive.namelist() if n.endswith(".gsc"))
            for name in names:
                target = source / name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_bytes(archive.read(name))
        subprocess.run([compiler, "-m", "comp", "-g", "t6", "-s", "pc",
                        "-w", source, source], cwd=work, check=True)
        compiled = work / "compiled/t6"
        # The compiler can report individual failures and still exit successfully.
        if sorted(p.relative_to(compiled).as_posix() for p in compiled.rglob("*.gsc")) != names:
            raise ValueError("Incomplete Hijacked script compilation")
        for name in names:
            script = (compiled / name).read_bytes()
            if len(script) < 64 or script[:8] != b"\x80GSC\r\n\0\x06":
                raise ValueError(f"Invalid T6 bytecode in {name}")
            offset, = struct.unpack_from("<H", script, 48)
            if not script.startswith(name.encode("ascii") + b"\0", offset):
                raise ValueError(f"Wrong internal asset name in {name}")
        compiled.rename(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("iwd", "compiler", "output"):
        parser.add_argument(arg, type=Path)
    args = parser.parse_args()
    prepare(args.iwd, args.compiler, args.output)
