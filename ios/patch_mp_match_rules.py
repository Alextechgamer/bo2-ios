"""Apply the Multiplayer scorestreak fix to a local _globallogic.gsc source file."""

import argparse
from pathlib import Path
import re


def patch(source: str) -> str:
    # The two changes match the bo2-mac scorestreak fix (9d11d45).
    callback = re.search(r"^callback_startgametype\(\)\s*\{(.*?)^\}", source, re.M | re.S)
    if not callback:
        raise ValueError("Cannot find callback_startgametype in the Multiplayer script")
    start, end = callback.span(1)
    body = source[start:end]
    newline = "\r\n" if "\r\n" in body else "\n"
    team = "    precache_team_strings();" + newline
    shader = '    precacheshader( "black" );' + newline
    streaks = "    level.killstreaksenabled = 1;" + newline
    mode = "    [[ level.onstartgametype ]]();" + newline
    if body.count(team) != 1 or body.count(mode) != 1:
        raise ValueError("Expected one team precache and one mode start in callback_startgametype")
    for line, anchor, replacement in (
        (shader, team, team + shader),
        (streaks, mode, streaks + mode),
    ):
        if line not in body:
            body = body.replace(anchor, replacement)
    return source[:start] + body + source[end:]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    if args.source.resolve() == args.output.resolve():
        parser.error("Use a separate output path so the original script stays available")
    try:
        args.output.write_bytes(patch(args.source.read_bytes().decode("utf-8")).encode("utf-8"))
    except (ValueError, OSError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    main()
