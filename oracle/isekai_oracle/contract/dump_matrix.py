"""Write the oracle's fixture pass/fail matrix for CI to diff against the game's."""

from __future__ import annotations

import argparse
import json
from pathlib import Path

from isekai_oracle.contract.validate import build_matrix


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args(argv)

    matrix = build_matrix()
    args.out.write_text(json.dumps(matrix, indent=2, sort_keys=True) + "\n")
    print(f"contract: judged {len(matrix)} fixtures -> {args.out}")
    return 0


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
