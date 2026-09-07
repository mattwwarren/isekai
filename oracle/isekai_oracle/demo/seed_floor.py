"""Build the floor the game opens on, so a first launch has somewhere to stand (RFC 0001 C6).

The floor routes only ever *read*: generation is triggered by entering the floor
above (``floors.service.on_floor_entered`` builds ``floor + 1``), which leaves
floor 0 with nobody to trigger it. A game pointed at a fresh oracle therefore
gets a 404 for floor 0 and builds nothing, which is the difference between a
demo and a blank screen.

Idempotent by construction: ``generate_floor`` returns the stored document when
one exists rather than rerolling it, because the player may already be standing
in those rooms.
"""

from __future__ import annotations

import argparse
import asyncio

from isekai_oracle.db import session as db_session
from isekai_oracle.floors.service import generate_floor, seed_for_world


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate a floor if the oracle has not stored one yet.")
    parser.add_argument("--world", default="world-1", help="the world this oracle serves")
    parser.add_argument("--floor", type=int, default=0, help="which floor to build")
    return parser.parse_args(argv)


async def seed(world: str, floor: int) -> str:
    """The stored (or freshly built) floor's id."""
    async with db_session.async_session_maker() as session:
        document = await generate_floor(session, world, floor, seed_for_world(world))
        return document.id


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    print(f"demo: floor ready at {asyncio.run(seed(args.world, args.floor))}")
    return 0


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
