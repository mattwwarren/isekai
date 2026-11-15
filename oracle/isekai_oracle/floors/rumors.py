"""The floor's rumor pool and who on the floor holds which rumor.

Rumors are persisted objects rather than dialogue strings because they are the
seam for a shared world (D-SCOPE) -- nothing travels between players in v0.1.0,
but the object that would travel exists from the first floor.

``generate_rumor_pool`` mints two categories, about the floor and about a
persona. The third, about the player (``about: player``), is the previous
run's record as the stair remembers it, and ``mint_record_rumors`` appends it
from rotation one (RFC 0010 D-MEMORY): how deep the last descender got, a Rite the ones below named them, who
died on this floor and who is blamed, and which bravest here was bested.
Standing D-SCOPE still says nothing travels between players yet, and the
previous run may have been someone else's, so these rumors carry only the
constant subject ``player`` and counted facts -- never an actor id, a build or
an effect.

Rumors follow their carriers (RFC 0019 A3, D-RUMORCARRY as proposed, not yet in
ARCHITECTURE.md). The floor and persona rumors are told by adventurers and
kin; the record's rumors are told only by the lost, who holds exactly the ones
minted for her (``count``, her ``facts``) and no other. An adventurer never
holds an ``about: player`` rumor (``adventurer_rumors``). Whether a floor
generates any rumor at all is its caller's decision (``floors.document``: no
adventurer or kin, no pool).

``game/floors/record_rumors.gd``, the offline twin of ``mint_record_rumors``,
is knowingly not changed by A3 and now diverges: its ``overlay()`` keeps the
base pool whole, caps at ``RUMOR_COUNT_MAX := 6`` and attaches record rumors to
any persona, where the oracle mints exactly ``min(candidates, lost.facts)``,
uncapped and lost-only. Bringing the twin to D-RUMORCARRY is follow-up debt.
"""

from __future__ import annotations

import json
import random
from collections.abc import Collection, Sequence
from dataclasses import dataclass

from isekai_oracle.contract.common import RumorAbout
from isekai_oracle.contract.floor import Room, Rumor
from isekai_oracle.contract.validate import CONTRACT_ROOT
from isekai_oracle.domain import run_record, social
from isekai_oracle.domain.run_record import PreviousRun
from isekai_oracle.floors import curves
from isekai_oracle.floors.keyed_rng import keyed_random

RUMOR_SALT = 0x3B7
ASSIGNMENT_SALT = 0x5D1
MAX_RUMORS_PER_PERSONA = 2

FLOOR_TEMPLATE = "Something on floor {n} answers to {boss_archetype}"
FLOOR_TEMPLATE_NO_BOSS = "Something on floor {n} answers to no one down here"
FLOOR_TEMPLATE_BOSS_BELOW = "Something on floor {n} answers to {boss_name}"
FLOOR_TEMPLATE_BRAVEST = "The bravest on floor {n} is {name}"
PERSONA_TEMPLATE = "{name} keeps a door in room {room} closed"

# The record's rumors. The wording is the operator's decision; the game's local
# generator (B3) must mint the same strings, keyed by the same ``RECORD_RITE_KIND``.
RECORD_TEMPLATE_DEPTH = "The last descender got as far as floor {n}"
RECORD_TEMPLATE_RITE = "The ones below named the last descender {rite}"
RECORD_TEMPLATE_DEATH_BLAMED = "{victim} died on floor {n}, and {killer} is blamed"
RECORD_TEMPLATE_DEATH_UNSAID = "{victim} died on floor {n}, and nobody has said who"
RECORD_TEMPLATE_DEATH_UNBLAMED = "{victim} died on floor {n}"
RECORD_TEMPLATE_BRAVEST_BESTED = "{name}, the bravest on floor {n}, was bested"

PLAYER_SUBJECT = run_record.KILLER_PLAYER
"""Every record rumor's subject: the record's own label, never an actor id (D-SCOPE: never who)."""

RECORD_RITE_KIND = "record-rite"
"""The ``keyed_random`` kind the Rite rumor draws its Rite with, keyed on that rumor's id."""

BESTED_PATHS = frozenset({run_record.PATH_KILL, *(state.value for state in social.BESTED_BREAK_STATES)})
"""How a bravest is bested (D-BRAVEST): it dies, or a social verb breaks it into ``yield`` or ``follow``."""

KILLER_LABELS = frozenset({run_record.KILLER_PLAYER, run_record.KILLER_ENEMY, run_record.KILLER_NPC})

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


@dataclass(frozen=True, slots=True)
class _Death:
    victim: str
    killers: tuple[str, ...]


@dataclass(frozen=True, slots=True)
class _Rite:
    rites: tuple[tuple[str, str], ...]
    """Every Rite as ``(name, skill_id)``, sorted, so the draw cannot depend on the record's dict order."""


@dataclass(frozen=True, slots=True)
class _Depth:
    deepest: int


@dataclass(frozen=True, slots=True)
class _Bravest:
    name: str


_Slot = _Death | _Rite | _Depth | _Bravest


def mint_record_rumors(
    pool: Sequence[Rumor], floor: int, seed: int, previous: PreviousRun | None, count: int
) -> list[Rumor]:
    """``pool`` with the first ``count`` of the previous run's record rumors appended. Pure in its arguments.

    RFC 0010 D-MEMORY, as RFC 0019 A3 (D-RUMORCARRY, proposed) bounds it. The pool
    comes back unchanged when there is no previous run, its record holds no
    fact, or ``count`` is 0. Otherwise the base pool is kept whole and the
    record's rumors, at most ``count`` and no more than the record has for this
    floor, take the ids that follow it, from ``len(pool)``. Nothing is capped by
    ``curves.RUMOR_COUNT_MAX``: ``count`` is the lost persona's ``facts``, and a
    record rumor with no one to carry it is not minted.

    The slots are fixed first, in priority order, and truncation drops from the
    end: the first death on this floor, one Rite, the depth, each bravest
    bested on this floor, then the remaining deaths. Text is rendered last, so
    the Rite is drawn on the rumor's final id.
    """
    if previous is None or not previous.has_facts:
        return list(pool)
    kept = list(pool)
    for index, slot in enumerate(_record_candidates(previous, floor)[:count], start=len(kept)):
        rumor_id = f"rumor:{floor}:{index}"
        kept.append(
            Rumor(
                id=rumor_id,
                about=RumorAbout.PLAYER,
                subject=PLAYER_SUBJECT,
                text=_record_text(slot, floor, seed, rumor_id),
            )
        )
    return kept


def _record_candidates(previous: PreviousRun, floor: int) -> list[_Slot]:
    """What the record could say on ``floor``, highest priority first."""
    record = previous.record
    entry = record["floors"].get(str(floor))
    killed = {} if entry is None else entry["killed"]
    deaths = [
        _Death(victim=death["name"], killers=tuple(death["killers"]))
        for _, death in sorted(killed.items())
        if death["name"] is not None
    ]
    rites = tuple(sorted((rite["name"], skill_id) for skill_id, rite in record["rites"].items()))
    bravest = [
        _Bravest(name=best["name"])
        for _, best in sorted(record["bravest"].items())
        if best["floor"] == floor and best["name"] is not None and BESTED_PATHS.intersection(best["paths"])
    ]
    slots: list[_Slot] = [*deaths[:1]]
    if rites:
        slots.append(_Rite(rites=rites))
    slots.append(_Depth(deepest=previous.deepest))
    return [*slots, *bravest, *deaths[1:]]


def _record_text(slot: _Slot, floor: int, seed: int, rumor_id: str) -> str:
    if isinstance(slot, _Death):
        return _death_text(slot, floor)
    if isinstance(slot, _Rite):
        name, _ = keyed_random(seed, floor, RECORD_RITE_KIND, rumor_id).choice(slot.rites)
        return RECORD_TEMPLATE_RITE.format(rite=name)
    if isinstance(slot, _Depth):
        return RECORD_TEMPLATE_DEPTH.format(n=slot.deepest)
    return RECORD_TEMPLATE_BRAVEST_BESTED.format(name=slot.name, n=floor)


def _death_text(death: _Death, floor: int) -> str:
    """A persona killer is blamed; a player killer is "nobody has said who"; an enemy or unnamed ``npc``, no one."""
    killer = _blame(death.killers)
    if killer is not None:
        return RECORD_TEMPLATE_DEATH_BLAMED.format(victim=death.victim, n=floor, killer=killer)
    if run_record.KILLER_PLAYER in death.killers:
        return RECORD_TEMPLATE_DEATH_UNSAID.format(victim=death.victim, n=floor)
    return RECORD_TEMPLATE_DEATH_UNBLAMED.format(victim=death.victim, n=floor)


def _blame(killers: Collection[str]) -> str | None:
    """The persona a death is blamed on: the first killer, sorted, that is a name rather than a record label."""
    named = sorted(killer for killer in killers if killer not in KILLER_LABELS)
    return named[0] if named else None


def name_the_bravest_rumor(pool: Sequence[Rumor], floor: int, name: str) -> list[Rumor]:
    """Rewrite the first floor rumor to name the bravest (D-BRAVEST).

    Rewritten in place rather than appended, so the rumor keeps its id and
    subject and a persona already holding it still holds the same rumor. Runs
    after ``mint_record_rumors``, which, on the lost persona's floor, grows the
    pool beyond ``curves.rumor_count``. A floor with no carrier has no floor
    rumor, and the pool comes back unchanged (RFC 0019 A3).
    """
    rewritten = list(pool)
    for index, rumor in enumerate(rewritten):
        if rumor.about is RumorAbout.FLOOR:
            rewritten[index] = rumor.model_copy(update={"text": FLOOR_TEMPLATE_BRAVEST.format(n=floor, name=name)})
            break
    return rewritten


def record_fact_ids(pool: Sequence[Rumor], count: int) -> list[str]:
    """The ids of ``pool``'s first ``count`` ``about: player`` rumors, in pool order (RFC 0019 A2).

    What the lost persona carries as her facts: the record's rumors on her
    floor, in ``mint_record_rumors``' slot order. A Rite rumor is not filtered
    out (D-MEMORY: the record names Rites), and fewer than ``count`` come back
    when the floor has fewer.
    """
    return [rumor.id for rumor in pool if rumor.about is RumorAbout.PLAYER][:count]


def adventurer_rumors(pool: Sequence[Rumor]) -> list[Rumor]:
    """The rumors an adventurer or kin can tell: ``pool`` less its ``about: player`` rumors (RFC 0019 A3).

    The complement of ``record_fact_ids``'s filter. Only the lost tells the record.
    """
    return [rumor for rumor in pool if rumor.about is not RumorAbout.PLAYER]


def assign_persona_rumors(seed: int, persona_ids: Sequence[str], pool: Sequence[Rumor]) -> dict[str, list[str]]:
    """Hand each persona nought to two of the floor's own rumors, never one about the player (RFC 0019 A3).

    The sample is over ``adventurer_rumors(pool)``, which is the whole pool, in
    order, wherever the pool holds no record rumor, so that draw is unchanged.
    """
    rng = random.Random(seed ^ ASSIGNMENT_SALT)

    rumor_ids = [rumor.id for rumor in adventurer_rumors(pool)]
    return {
        persona_id: rng.sample(rumor_ids, min(rng.randint(0, MAX_RUMORS_PER_PERSONA), len(rumor_ids)))
        for persona_id in persona_ids
    }
