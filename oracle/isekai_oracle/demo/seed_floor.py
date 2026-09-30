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

LOOP_FIXTURE_SUFFIX = "-recorded-loop-fixture"


def fixture_world(world: str) -> str:
    """Return the isolated world used for the recorded loop's durable-hostile fixture."""
    return f"{world}{LOOP_FIXTURE_SUFFIX}"


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Generate a floor if the oracle has not stored one yet.")
    parser.add_argument("--world", default="world-1", help="the world this oracle serves")
    parser.add_argument("--floor", type=int, default=0, help="which floor to build")
    parser.add_argument(
        "--hostile-hp-max",
        type=int,
        default=None,
        help="raise the selected hostile spawn in a separate recorded-loop fixture world to this hp_max",
    )
    return parser.parse_args(argv)


async def seed(world: str, floor: int) -> str:
    """The stored (or freshly built) floor's id."""
    async with db_session.async_session_maker() as session:
        document = await generate_floor(session, world, floor, seed_for_world(world))
        return document.id


async def make_hostiles_durable(world: str, floor: int, hp_max: int) -> int:
    """Set the first hostile in the fixture world's floor to ``hp_max``; return whether it changed.

    The recorded loop's own fixture (#421), never the shipped floors: a dodge bot
    that kills its first enemy in three exchanges has nothing left to fight before
    ``dodge_then_strike`` reaches its threshold, and a kill queues a level-up that
    halts the turn clock. Only the stored document is edited, and the write is
    idempotent, so re-running it against a database the loop already used changes
    nothing further. Persona and other neutral spawns keep their own numbers.
    """
    target_world = fixture_world(world)
    async with db_session.async_session_maker() as session:
        result = await session.execute(
            select(FloorRecord).where(col(FloorRecord.world) == target_world, col(FloorRecord.floor) == floor)
        )
        record = result.scalar_one_or_none()
        if record is None:
            message = f"no stored fixture floor {floor} for world {world}; seed it first"
            raise LookupError(message)
        document = dict(record.document)
        changed = 0
        spawns = []
        selected = False
        for stored in document.get("spawns", []):
            if not selected and stored.get("actor_kind") == ActorKind.HOSTILE.value:
                selected = True
                if stored.get("hp_max") != hp_max:
                    spawns.append({**stored, "hp_max": hp_max})
                    changed += 1
                    continue
            spawns.append(stored)
        if changed:
            record.document = {**document, "spawns": spawns}
            session.add(record)
            await session.commit()
        return changed


async def _run(args: argparse.Namespace) -> None:
    # One event loop for both steps: the session maker's pooled connections are
    # bound to the loop that opened them, so a second `asyncio.run` cannot reuse them.
    target_world = fixture_world(args.world) if args.hostile_hp_max is not None else args.world
    print(f"demo: floor ready at {await seed(target_world, args.floor)}")
    if args.hostile_hp_max is not None:
        changed = await make_hostiles_durable(args.world, args.floor, args.hostile_hp_max)
        print(f"demo: {changed} hostile spawn(s) set to hp_max {args.hostile_hp_max}")


def main(argv: list[str] | None = None) -> int:
    asyncio.run(_run(parse_args(argv)))
    return 0


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
