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

from sqlmodel import col, select

from isekai_oracle.contract.common import ActorKind
from isekai_oracle.db import session as db_session
from isekai_oracle.floors.service import generate_floor, seed_for_world
from isekai_oracle.models.floor import FloorRecord


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate a floor if the oracle has not stored one yet.")
    parser.add_argument("--world", default="world-1", help="the world this oracle serves")
    parser.add_argument("--floor", type=int, default=0, help="which floor to build")
    parser.add_argument(
        "--hostile-hp-max",
        type=int,
        default=None,
        help="raise every hostile spawn on the stored floor to this hp_max (the recorded loop's fixture)",
    )
    return parser.parse_args(argv)


async def seed(world: str, floor: int) -> str:
    """The stored (or freshly built) floor's id."""
    async with db_session.async_session_maker() as session:
        document = await generate_floor(session, world, floor, seed_for_world(world))
        return document.id


async def make_hostiles_durable(world: str, floor: int, hp_max: int) -> int:
    """Set every hostile spawn on the stored floor to ``hp_max``; return how many changed.

    The recorded loop's own fixture (#421), never the shipped floors: a dodge bot
    that kills its only enemy in three exchanges has nothing left to fight before
    ``dodge_then_strike`` reaches its threshold, and a kill queues a level-up that
    halts the turn clock. Only the stored document is edited, and the write is
    idempotent, so re-running it against a database the loop already used changes
    nothing further. Persona and other neutral spawns keep their own numbers.
    """
    async with db_session.async_session_maker() as session:
        result = await session.execute(
            select(FloorRecord).where(col(FloorRecord.world) == world, col(FloorRecord.floor) == floor)
        )
        record = result.scalar_one_or_none()
        if record is None:
            message = f"no stored floor {floor} for world {world}; seed it first"
            raise LookupError(message)
        document = dict(record.document)
        changed = 0
        spawns = []
        for stored in document.get("spawns", []):
            if stored.get("actor_kind") == ActorKind.HOSTILE.value and stored.get("hp_max") != hp_max:
                spawns.append({**stored, "hp_max": hp_max})
                changed += 1
            else:
                spawns.append(stored)
        if changed:
            record.document = {**document, "spawns": spawns}
            session.add(record)
            await session.commit()
        return changed


async def _run(args: argparse.Namespace) -> None:
    # One event loop for both steps: the session maker's pooled connections are
    # bound to the loop that opened them, so a second `asyncio.run` cannot reuse them.
    print(f"demo: floor ready at {await seed(args.world, args.floor)}")
    if args.hostile_hp_max is not None:
        changed = await make_hostiles_durable(args.world, args.floor, args.hostile_hp_max)
        print(f"demo: {changed} hostile spawn(s) set to hp_max {args.hostile_hp_max}")


def main(argv: list[str] | None = None) -> int:
    asyncio.run(_run(parse_args(argv)))
    return 0


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
