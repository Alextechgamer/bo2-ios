"""Build the Kennel frontend zone against registries extracted from the target MP patch."""
import argparse
import csv
from pathlib import Path
import shutil
import subprocess
import tempfile
from zipfile import ZipFile


def build(stock, archive, linker, output):
    table = Path("mp/gametypestable.csv")
    modes = Path("maps/mp/gametypes/_gametypes.txt")
    output.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp, ZipFile(archive) as kit:
        project = Path(tmp)
        raw = project / "raw"
        (raw / table.parent).mkdir(parents=True)
        (raw / modes.parent).mkdir(parents=True)
        row = next(csv.reader([kit.read("native_integration/integration/k9_gametype_row.csv").decode().strip()]))
        with (stock / table).open(newline="") as stream:
            rows = list(csv.reader(stream))
        normal = [r for r in rows if r and r[0] == "0"]
        if row[1] != "k9" or not normal or any(r[1] == "k9" or r[5] == row[5] for r in normal):
            raise ValueError("Target gametype registry conflicts with the supplied Kennel row")
        for key in ("maxnum_gametype", "total_filesharegametype"):
            count, = [r for r in rows if r and r[0] == key]
            count[1] = str(int(count[1]) + 1)
        rows.insert(rows.index(normal[-1]) + 1, row)
        with (raw / table).open("w", newline="") as stream:
            csv.writer(stream, lineterminator="\n").writerows(rows)
        names = (stock / modes).read_text()
        if "k9" in names.split():
            raise ValueError("Target mode list already contains Kennel")
        (raw / modes).write_text(names.rstrip("\r\n") + "\nk9\n")
        for path in ("maps/mp/gametypes/k9.txt", "mp/gamesettings_k9.cfg", "english/localizedstrings/kennel.str"):
            dest = raw / path
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(kit.read("native_integration/assets/pc/" + path))
        zone = project / "zone_source/kennel_frontend.zone"
        zone.parent.mkdir()
        zone.write_text(">game,T6\nstringtable,mp/gametypestable.csv\nrawfile,maps/mp/gametypes/_gametypes.txt\n"
                        "rawfile,maps/mp/gametypes/k9.txt\nrawfile,mp/gamesettings_k9.cfg\nlocalize,kennel\n")
        subprocess.run([linker, "-b", project, "kennel_frontend"], check=True)
        shutil.copyfile(project / "zone_out/kennel_frontend/kennel_frontend.ff", output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("stock", "archive", "linker", "output"):
        parser.add_argument(arg, type=Path)
    args = parser.parse_args()
    build(args.stock, args.archive, args.linker.resolve(), args.output.resolve())
