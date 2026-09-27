"""The floor's rumor pool and who on the floor holds which rumor.

Rumors are persisted objects rather than dialogue strings because they are the
seam for a shared world (D-SCOPE) -- nothing travels between players in v0.1.0,
but the object that would travel exists from the first floor.

Rumors *about the player* are C4's; A7 mints only the two categories below.
"""

from __future__ import annotations

import json
import random
from collections.abc import Sequence
from dataclasses import dataclass

from isekai_oracle.contract.common import RumorAbout
from isekai_oracle.contract.floor import Room, Rumor
from isekai_oracle.contract.validate import CONTRACT_ROOT
from isekai_oracle.floors import curves

RUMOR_SALT = 0x3B7
ASSIGNMENT_SALT = 0x5D1
MAX_RUMORS_PER_PERSONA = 2

FLOOR_TEMPLATE = "Something on floor {n} answers to {boss_archetype}"
FLOOR_TEMPLATE_NO_BOSS = "Something on floor {n} answers to no one down here"
FLOOR_TEMPLATE_BOSS_BELOW = "Something on floor {n} answers to {boss_name}"
FLOOR_TEMPLATE_BRAVEST = "The bravest on floor {n} is {name}"
PERSONA_TEMPLATE = "{name} keeps a door in room {room} closed"

# Shared with the game-side local generator through the contract-owned catalog,
# so a rumor and the persona it names can draw from one vocabulary.
_NAMES_PATH = CONTRACT_ROOT / "personas" / "shipped.json"
NAMES: tuple[str, ...] = tuple(json.loads(_NAMES_PATH.read_text())["names"])


@dataclass(frozen=True)
class BossBelow:
    """The next boss floor's identity, previewed from a miniboss floor (D-TAUNT, RFC 0008)."""

    floor: int
    name: str


def generate_rumor_pool(
    floor: int,
    seed: int,
    boss_archetype: str | None,
    rooms: Sequence[Room],
    boss_below: BossBelow | None = None,
) -> list[Rumor]:
    """Build ``floor``'s rumor pool. Pure in ``(floor, seed, boss_archetype, rooms, boss_below)``.

    ``boss_archetype`` is ``None`` on a floor off the boss cadence (D-CADENCE),
    which is most of them. ``boss_below``, when given, names the next boss
    floor's boss instead -- a miniboss floor's taunt about the boss standing
    below it. Absent either one, the floor still gets a rumor about itself --
    it just has nothing to name.
    """
    rng = random.Random(seed ^ floor ^ RUMOR_SALT)

    pool: list[Rumor] = []
    for index in range(curves.rumor_count(floor)):
        rumor_id = f"rumor:{floor}:{index}"
        # Alternating rather than randomly chosen: the count formula caps at
        # six, and a random split would let a whole floor come out with no
        # rumor of one category at all.
        if index % 2 == 0:
            if boss_archetype is not None:
                named_floor, text = floor, FLOOR_TEMPLATE.format(n=floor, boss_archetype=boss_archetype)
            elif boss_below is not None:
                named_floor, text = (
                    boss_below.floor,
                    FLOOR_TEMPLATE_BOSS_BELOW.format(n=boss_below.floor, boss_name=boss_below.name),
                )
            else:
                named_floor, text = floor, FLOOR_TEMPLATE_NO_BOSS.format(n=floor)
            pool.append(Rumor(id=rumor_id, about=RumorAbout.FLOOR, subject=str(named_floor), text=text))
            continue
        name = rng.choice(NAMES)
        room = rng.choice(list(rooms))
        pool.append(
            Rumor(
                id=rumor_id,
                about=RumorAbout.PERSONA,
                subject=name,
                text=PERSONA_TEMPLATE.format(name=name, room=room.id),
            )
        )
    return pool


def name_the_bravest_rumor(pool: Sequence[Rumor], floor: int, name: str) -> list[Rumor]:
    """Rewrite the first floor rumor to name the bravest (D-BRAVEST).

    Rewritten in place rather than appended: the pool's size is
    ``curves.rumor_count``'s to decide, and the rumor keeps its id and subject
    so a persona already holding it still holds the same rumor.
    """
    rewritten = list(pool)
    for index, rumor in enumerate(rewritten):
        if rumor.about is RumorAbout.FLOOR:
            rewritten[index] = rumor.model_copy(update={"text": FLOOR_TEMPLATE_BRAVEST.format(n=floor, name=name)})
            break
    return rewritten


def assign_persona_rumors(seed: int, persona_ids: Sequence[str], pool: Sequence[Rumor]) -> dict[str, list[str]]:
    """Hand each persona nought to two of the floor's own rumors."""
    rng = random.Random(seed ^ ASSIGNMENT_SALT)

    rumor_ids = [rumor.id for rumor in pool]
    return {
        persona_id: rng.sample(rumor_ids, min(rng.randint(0, MAX_RUMORS_PER_PERSONA), len(rumor_ids)))
        for persona_id in persona_ids
    }
