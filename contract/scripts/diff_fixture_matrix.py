#!/usr/bin/env python3
"""Fail CI when the oracle and the game disagree about any golden fixture.

Both sides write a matrix keyed by ``<type>/<valid|invalid>/<filename>``. The
field names differ on purpose -- the oracle reports ``schema_valid`` and the
game reports ``valid`` -- so a copy-paste that hands the same file to both
arguments cannot silently compare a matrix to itself.

The detector and its tests stay stdlib only -- bare python3, no dependency
sync, no Godot.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

ORACLE_FIELD = "schema_valid"
GAME_FIELD = "valid"


def _load(path: Path, field: str) -> dict[str, bool]:
    raw = json.loads(path.read_text())
    verdicts: dict[str, bool] = {}
    for key, entry in raw.items():
        if field not in entry:
            msg = f"{path}: entry {key!r} has no {field!r} field"
            raise SystemExit(msg)
        verdicts[key] = bool(entry[field])
    return verdicts


def diff(oracle: dict[str, bool], game: dict[str, bool]) -> list[str]:
    problems = [f"only the oracle judged {key}" for key in sorted(oracle.keys() - game.keys())]
    problems += [f"only the game judged {key}" for key in sorted(game.keys() - oracle.keys())]
    problems += [
        f"{key}: oracle={oracle[key]} game={game[key]}"
        for key in sorted(oracle.keys() & game.keys())
        if oracle[key] != game[key]
    ]
    return problems


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("oracle_matrix", type=Path)
    parser.add_argument("game_matrix", type=Path)
    args = parser.parse_args(argv)

    oracle = _load(args.oracle_matrix, ORACLE_FIELD)
    game = _load(args.game_matrix, GAME_FIELD)

    if not oracle:
        print("no fixtures were judged; the matrices are empty", file=sys.stderr)
        return 1

    problems = diff(oracle, game)
    if problems:
        print("contract drift between the oracle and the game:", file=sys.stderr)
        for problem in problems:
            print(f"  {problem}", file=sys.stderr)
        return 1

    print(f"contract: {len(oracle)} fixtures, both sides agree")
    return 0


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
