"""A floor spends its point pool on encounters (RFC 0021 A1, A2).

Proposals D-FLOORPOINTS, D-ENCOUNTER, D-RANK, D-SPEND and D-POINTPRESS, not yet
in ARCHITECTURE.md. Under ``ISEKAI_FLOOR_POINTS`` this module places a
non-boss floor's hostiles in place of ``roster.generate_roster``'s one pack per
chamber:

* a floor has a pool of points (``floor_pool``), and each room it is handed
  takes at most one encounter of at most ``encounter_cap`` points. The world's
  ``roster_mix`` shift scales the pool, once, before anything is placed, and
  never a cap (D-GROW);
* an encounter is one of three mixes -- grunts alone, heavies with grunts, or
  one rare with grunts -- weighted by the floor's own bias, which leans and
  never shuts a mix out;
* every body is its own ``count: 1`` spawn, so each has its own archetype,
  attribute block and spends. A count is never scaled after placement;
* a body's rank points buy ``might``, ``speed``, ``guard`` or ``big_blow``, and
  ``resolve_build`` turns them into numbers, once;
* the first encounter placed is reserved: at least ``CHIP_MIN_POINTS`` points,
  with a heavy or a rare in it, and pressing at least ``CHIP_PRESSURE`` on a
  neutral ``con``, so every floor holds one fight the player cannot shrug off
  (``_reach_chip``);
* a floor holds at most ``non_grunt_cap`` heavies, rares and uniques, of which
  at most ``rare_cap`` are rares or uniques. Both climb with depth alone and are
  ceilings, never quotas. They are applied to the drawn floor, before the chip
  raise: a body past one becomes grunts of the same points, in the same
  encounter, keyed on the ordinals after its drawn members (``capped_members``).

The size of each encounter has a lower bound that still lets the rooms after it
hold the rest, so the whole pool is placed whenever it fits; when it does not,
every encounter is at the cap and the caller logs what was left
(``floors.service``). A miniboss event's room is the caller's to leave out.

Every draw is ``keyed_random`` on the floor, the encounter or the entry, never a
shared per-floor stream (``keyed_rng``), and an entry's attribute block is
``stat_block``'s own draw keyed on the entry instead of the room.

``contract/fixtures/point_pool/01_tables.json`` holds these constants for both
runtimes: ``tests/unit/floors/test_point_pool_parity.py`` ties this side to it and
``game/tests/test_local_encounters.gd`` the game's offline twin,
``game/floors/local_encounters.gd`` (B3), and a retune edits all three. The
numbers are starting tuning for E1.
"""

from __future__ import annotations

import math
import random
from collections import Counter
from collections.abc import Collection, Sequence
from dataclasses import dataclass
from typing import Literal

from isekai_oracle.balance import fight, stats
from isekai_oracle.balance.gap import gap
from isekai_oracle.contract.common import ActorKind
from isekai_oracle.contract.floor import (
    ATTRIBUTE_NEUTRAL,
    ATTRIBUTE_SCALE_MAX,
    RANK_POINTS,
    SPEND_CAPS,
    AttributeBlock,
    Rank,
    Spawn,
    Spend,
)
from isekai_oracle.contract.rotation import Answer
from isekai_oracle.core.config import settings
from isekai_oracle.domain.rounding import round_half_away_from_zero
from isekai_oracle.floors import curves, personas, roster, stat_block
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.floors.rotation_moves import NO_MOVES, FloorMoves

Mix = Literal["grunts", "heavies", "rare"]
"""What an encounter is made of: grunts alone, heavies and grunts, or one rare and grunts."""
MIXES: tuple[Mix, ...] = ("grunts", "heavies", "rare")
CHIP_MIXES: tuple[Mix, ...] = ("heavies", "rare")

POOL_BASE = 20
POOL_PER_FLOOR = 2
ENCOUNTER_CAPS: tuple[tuple[int, int], ...] = ((1, 4), (4, 6))
"""``(last floor, cap)`` bands in order; past the last, ``ENCOUNTER_CAP_DEEP``."""
ENCOUNTER_CAP_DEEP = 7
CHIP_MIN_POINTS = 4
CHIP_PRESSURE = 2.0
"""The pressure at which a hit chips through a block: the twin of the game's ``Clash.CHIP_PRESSURE``."""
RARE_GRUNTS_MIN = 1
RARE_GRUNTS_MAX = 4
NON_GRUNT_CAP_BASE = 2
RARE_CAP_BASE = 1
RARE_CAP_FLOORS = 2
"""How many floors it takes ``rare_cap`` to climb by one."""
BIAS_WEIGHT = 3
"""What the floor's biased mix weighs in the draw; each other mix weighs 1."""
UNIQUE_CHANCE = 0.1
RANK_STRIKES: dict[Rank, int] = {"grunt": 1, "heavy": 2, "rare": 3, "unique": 3}
"""How many expected strikes a body of each rank stands up to."""
HP_MARGIN = (5, 6)
"""The share of those strikes its hp is, as (numerator, denominator), so a slightly low hit still counts."""
SPEND_ORDER: tuple[Spend, ...] = ("might", "speed", "guard", "big_blow")
MIGHT_STR = 8
MIGHT_STRIKE_POWER = 3
SPEED_BASE = 1.0
SPEED_STEP = 0.5
GUARD_CON = 8
GRUNT_CON_MARGIN = 8
"""How far past the floor's attribute base a grunt's ``con`` may stand and still fall to one equal-footing strike."""

BIAS_KIND = "point-bias"
PLACEMENT_KIND = "point-placement"
MIX_KIND = "encounter-mix"
ARCHETYPE_KIND = "encounter-archetype"
SPEND_KIND = "encounter-spends"
UNIQUE_KIND = "encounter-unique"
FLOOR_ENTITY = "floor"
"""The entity id of the two streams that belong to the floor as a whole."""


@dataclass(frozen=True, slots=True)
class Build:
    """What a body's block and spends come to."""

    attributes: AttributeBlock
    speed: float
    strike_power: int


@dataclass(frozen=True, slots=True)
class _Draws:
    """What every entry of one floor draws under; ``answer`` is already dropped when ``stat_blocks`` is off."""

    seed: int
    floor: int
    stat_blocks: bool
    answer: Answer | None


def floor_points_enabled() -> bool:
    """Whether generation spends a point pool: ``ISEKAI_FLOOR_POINTS``, read at call time."""
    return settings.floor_points


def floor_pool(floor: int, shift: float = 0.0) -> int:
    """The points ``floor`` has to spend on its encounters, scaled by ``1 + shift`` and rounded half up.

    ``shift`` is ``FloorMoves.shift``, already summed and clamped.
    """
    return round_half_away_from_zero((POOL_BASE + POOL_PER_FLOOR * floor) * (1 + shift))


def encounter_cap(floor: int) -> int:
    """The most points one encounter on ``floor`` may hold."""
    return next((cap for last_floor, cap in ENCOUNTER_CAPS if floor <= last_floor), ENCOUNTER_CAP_DEEP)


def non_grunt_cap(floor: int) -> int:
    """The most heavies, rares and uniques ``floor`` may hold together. Depth alone sets it, never a shift."""
    return floor + NON_GRUNT_CAP_BASE


def rare_cap(floor: int) -> int:
    """The most rares and uniques ``floor`` may hold together, within ``non_grunt_cap``."""
    return RARE_CAP_BASE + floor // RARE_CAP_FLOORS


def expected_strike(floor: int) -> int:
    """What one plain strike of an untrained player deals to a body at ``floor``'s attribute base, rounded down.

    T2's L0 formula: the game's own strike arithmetic at a neutral ``str``. The
    base is held to the scale, so the figure stops falling at floor 54.
    """
    con = min(ATTRIBUTE_SCALE_MAX, curves.attribute_base(floor))
    opposed = fight.STRIKE_OPPOSITION_FACTOR * gap(ATTRIBUTE_NEUTRAL, con)
    return math.floor(stats.PLAYER_STATS[stats.STRIKE_POWER] * opposed)


def rank_hp_max(floor: int, rank: Rank) -> int:
    """A body's hp by its rank: ``HP_MARGIN`` of the expected strikes it should stand up to, rounded down."""
    numerator, denominator = HP_MARGIN
    return numerator * RANK_STRIKES[rank] * expected_strike(floor) // denominator


def resolve_build(floor: int, rank: Rank, block: AttributeBlock | None, spends: Sequence[Spend]) -> Build:
    """``block`` with ``spends`` bought onto it; no block is a neutral one. Apply it once per body.

    ``might`` raises ``str`` and the strike, ``guard`` raises ``con``, each
    stopping at the scale, and ``speed`` quickens. ``big_blow`` moves no number
    here: the game reads it off ``spends`` (B2). A grunt's ``con``, whatever
    raised it, is held within ``GRUNT_CON_MARGIN`` of the floor's base, so it
    still falls to one plain strike at equal footing.
    """
    attributes = block or AttributeBlock.model_validate(dict.fromkeys(AttributeBlock.model_fields, ATTRIBUTE_NEUTRAL))
    might = spends.count("might")
    con = min(ATTRIBUTE_SCALE_MAX, attributes.con + GUARD_CON * spends.count("guard"))
    if rank == "grunt":
        con = min(con, curves.attribute_base(floor) + GRUNT_CON_MARGIN)
    return Build(
        attributes=attributes.model_copy(
            update={"str": min(ATTRIBUTE_SCALE_MAX, attributes.str + MIGHT_STR * might), "con": con}
        ),
        speed=SPEED_BASE + SPEED_STEP * spends.count("speed"),
        strike_power=curves.hostile_strike_power(floor) + MIGHT_STRIKE_POWER * might,
    )


def encounter_pressure(spawns: Sequence[Spawn]) -> float:
    """What ``spawns`` press on a neutral ``con``: each ranked body's points times the gap its ``str`` opens."""
    return sum(
        RANK_POINTS[spawn.rank] * spawn.count * gap(spawn.attributes.str, ATTRIBUTE_NEUTRAL)
        for spawn in spawns
        if spawn.rank is not None and spawn.attributes is not None
    )


def floor_bias(seed: int, floor: int) -> Mix:
    """The mix this floor leans toward."""
    return keyed_random(seed, floor, BIAS_KIND, FLOOR_ENTITY).choice(MIXES)


def point_total(spawns: Sequence[Spawn]) -> int:
    """The points ``spawns`` hold, as ``Floor.point_total`` counts them: an unranked spawn counts nothing."""
    return sum(RANK_POINTS[spawn.rank] * spawn.count for spawn in spawns if spawn.rank is not None)


def generate_encounters(
    floor: int, seed: int, rooms: Sequence[str], *, stat_blocks: bool = False, moves: FloorMoves = NO_MOVES
) -> list[Spawn]:
    """Spend ``floor``'s pool on encounters in ``rooms``, one a room, and return their bodies in room order.

    ``rooms`` are the ids an encounter may stand in, in layout order: the
    caller leaves out every room a miniboss event claimed, before anything is
    spent. A boss floor places nothing (D-CADENCE as amended by #1043).

    ``moves`` is the floor's view of the world's moves, of which two are read
    here. ``moves.shift`` scales the pool whether or not ``stat_blocks`` is on.
    ``stat_blocks`` and ``moves.answer`` mean what they do for
    ``roster.generate_roster``: with the first off no body is drawn a block, a
    resistance or a blow type, and the answer is ignored whole. A body carries
    ``attributes`` either way, its spends bought onto a neutral block.
    """
    if curves.is_boss_floor(floor):
        return []
    draws = _Draws(seed, floor, stat_blocks, moves.answer if stat_blocks else None)
    drawn, chip_room = _tentative(draws, rooms, moves.shift)
    placed = _apply_ceilings(draws, drawn)
    if chip_room is not None:
        placed[chip_room] = _reach_chip(placed[chip_room])
    return [spawn for room in rooms for spawn in placed.get(room, [])]


def capped_members(groups: Sequence[Sequence[Rank]], floor: int) -> list[list[int]]:
    """Which members each encounter holds once ``floor``'s ceilings are applied.

    ``groups[n]`` is the drawn ranks of ``encounter:<floor>:<n>`` in member
    order. An ordinal below its length is a drawn body that stays; one at or past
    it is a replacement grunt, one for each point of a body taken out, so no
    encounter's points move.
    """
    kept = _kept_specials(groups, floor)
    members: list[list[int]] = []
    for n, ranks in enumerate(groups):
        excess = [m for m, rank in enumerate(ranks) if rank != "grunt" and (n, m) not in kept]
        grunts = sum(RANK_POINTS[ranks[m]] for m in excess)
        members.append(
            [m for m in range(len(ranks)) if m not in excess] + list(range(len(ranks), len(ranks) + grunts))
        )
    return members


def _kept_specials(groups: Sequence[Sequence[Rank]], floor: int) -> set[tuple[int, int]]:
    """The ``(encounter, member)`` of every heavy, rare and unique the ceilings leave.

    The reserved encounter's first is considered before any other, then every
    rare and unique, then every heavy, each in placement and member order. The
    reservation is stated rather than left to follow: under today's numbers the
    ceilings always have room for that body wherever it is considered.
    """
    specials = [(n, m) for n, ranks in enumerate(groups) for m, rank in enumerate(ranks) if rank != "grunt"]
    reserved = [(n, m) for n, m in specials if n == 0][:1]
    others = [body for body in specials if body not in reserved]
    rares = [(n, m) for n, m in others if groups[n][m] != "heavy"]
    heavies = [(n, m) for n, m in others if groups[n][m] == "heavy"]
    kept: set[tuple[int, int]] = set()
    kept_rares = 0
    for n, m in reserved + rares + heavies:
        rare = groups[n][m] != "heavy"
        if len(kept) >= non_grunt_cap(floor) or (rare and kept_rares >= rare_cap(floor)):
            continue
        kept.add((n, m))
        kept_rares += rare
    return kept


def _apply_ceilings(draws: _Draws, placed: dict[str, list[Spawn]]) -> dict[str, list[Spawn]]:
    """``placed`` held to the floor's ceilings: the bodies that stay, as drawn, then the replacement grunts."""
    ranks = [[spawn.rank for spawn in group if spawn.rank is not None] for group in placed.values()]
    members = capped_members(ranks, draws.floor)
    return {
        room: [
            group[m] if m < len(group) else _entry(draws, room, _encounter_id(draws.floor, n), m, "grunt")
            for m in members[n]
        ]
        for n, (room, group) in enumerate(placed.items())
    }


def _tentative(draws: _Draws, rooms: Sequence[str], shift: float) -> tuple[dict[str, list[Spawn]], str | None]:
    """The encounters as drawn, by room in placement order, before the ceilings and the chip raise.

    With them comes the reserved encounter's room.

    There is no reserved room when there is no room at all, or when the pool is
    too small for ``CHIP_MIN_POINTS``.
    """
    seed, floor = draws.seed, draws.floor
    order = list(rooms)
    keyed_random(seed, floor, PLACEMENT_KIND, FLOOR_ENTITY).shuffle(order)
    bias = floor_bias(seed, floor)
    cap = encounter_cap(floor)
    remaining = floor_pool(floor, shift)
    placed: dict[str, list[Spawn]] = {}
    chip_room: str | None = None
    for index, room in enumerate(order):
        if remaining == 0:
            break
        high = min(cap, remaining)
        # The least this encounter may hold and still leave the later rooms able to take the rest.
        low = min(high, max(1, remaining - cap * (len(order) - index - 1)))
        encounter = _encounter_id(floor, index)
        rng = keyed_random(seed, floor, MIX_KIND, encounter)
        if index == 0 and high >= CHIP_MIN_POINTS:
            chip_room = room
            ranks = _composition(rng, bias, max(low, CHIP_MIN_POINTS), high, CHIP_MIXES)
        else:
            ranks = _composition(rng, bias, low, high, MIXES)
        placed[room] = [_entry(draws, room, encounter, member, rank) for member, rank in enumerate(ranks)]
        remaining -= point_total(placed[room])
    return placed, chip_room


def name_uniques(spawns: Sequence[Spawn], seed: int, floor: int, taken: Collection[str]) -> list[Spawn]:
    """``spawns`` with every unique named from the shared pool, avoiding ``taken`` and each other.

    A post-step, because the names on a floor are settled after its bodies
    are. Each name is keyed on the unique's own entry. With every name taken
    the keyed pick repeats one, ``personas.unused_persona_name``'s fallback.
    """
    used = set(taken)
    members: Counter[str | None] = Counter()
    named: list[Spawn] = []
    for spawn in spawns:
        member = members[spawn.encounter]
        members[spawn.encounter] += 1
        # A unique always has an encounter: the contract refuses a rank without one.
        if spawn.rank != "unique" or spawn.encounter is None:
            named.append(spawn)
            continue
        name = personas.unused_persona_name(seed, floor, _entry_key(spawn.encounter, member), (), also_taken=used)
        used.add(name)
        named.append(spawn.model_copy(update={"name": name}))
    return named


def _encounter_id(floor: int, index: int) -> str:
    return f"encounter:{floor}:{index}"


def _entry_key(encounter: str, member: int) -> str:
    return f"{encounter}:{member}"


def _sizes(mix: Mix, low: int, high: int) -> range:
    """Every size ``mix`` can take within ``low..high`` points; empty when it fits none."""
    least, most = {
        "grunts": (RANK_POINTS["grunt"], high),
        "heavies": (RANK_POINTS["heavy"], high),
        "rare": (RANK_POINTS["rare"] + RARE_GRUNTS_MIN, RANK_POINTS["rare"] + RARE_GRUNTS_MAX),
    }[mix]
    return range(max(low, least), min(high, most) + 1)


def _composition(rng: random.Random, bias: Mix, low: int, high: int, allowed: Sequence[Mix]) -> list[Rank]:
    """One encounter's ranks, the strongest first: a mix that fits, its size, then how many are heavy."""
    feasible = [mix for mix in allowed if _sizes(mix, low, high)]
    weights = [BIAS_WEIGHT if mix == bias else 1 for mix in feasible]
    mix = rng.choices(feasible, weights=weights)[0]
    size = rng.choice(_sizes(mix, low, high))
    strong: list[Rank] = []
    if mix == "rare":
        strong = ["rare"]
    elif mix == "heavies":
        strong = ["heavy"] * rng.randint(1, size // RANK_POINTS["heavy"])
    grunts: list[Rank] = ["grunt"] * (size - sum(RANK_POINTS[rank] for rank in strong))
    return strong + grunts


def _entry(draws: _Draws, room: str, encounter: str, member: int, rank: Rank) -> Spawn:
    """One body: its archetype, block, whether a rare is a unique, and its spends, each from the entry's own key."""
    seed, floor, key = draws.seed, draws.floor, _entry_key(encounter, member)
    weights = None if draws.answer is None else roster.archetype_weights(draws.answer)
    archetype = roster.draw_archetype(keyed_random(seed, floor, ARCHETYPE_KIND, key), weights)
    if rank == "rare" and keyed_random(seed, floor, UNIQUE_KIND, key).random() < UNIQUE_CHANCE:
        rank = "unique"
    spends = _spends(keyed_random(seed, floor, SPEND_KIND, key), rank)
    # Passed only when present: the contract refuses an explicit null for each of these.
    fields: stat_block.StatBlockFields = {}
    typed: stat_block.SpawnOnlyFields = {}
    if draws.stat_blocks:
        fields = stat_block.hostile_fields(seed, floor, key, archetype, answer=draws.answer)
        blow = stat_block.blow_type_for(archetype)
        if blow is not None:
            typed["blow_type"] = blow
    build = resolve_build(floor, rank, fields.get("attributes"), spends)
    fields["attributes"] = build.attributes
    return Spawn(
        room=room,
        actor_kind=ActorKind.HOSTILE,
        archetype=archetype,
        telegraph_tier=curves.hostile_telegraph_tier(floor),
        count=1,
        persona_id=None,
        hp_max=rank_hp_max(floor, rank),
        strike_power=build.strike_power,
        encounter=encounter,
        rank=rank,
        spends=spends,
        speed=build.speed,
        **fields,
        **typed,
    )


def _spends(rng: random.Random, rank: Rank) -> list[Spend]:
    """What ``rank``'s points buy: one uniform draw a point, over the spends its body may still buy."""
    spends: list[Spend] = []
    for _ in range(RANK_POINTS[rank]):
        legal = [spend for spend in SPEND_ORDER if spend not in SPEND_CAPS or spends.count(spend) < SPEND_CAPS[spend]]
        spends.append(rng.choice(legal))
    return spends


def _reach_chip(entries: list[Spawn]) -> list[Spawn]:
    """``entries`` with the first top-ranked body's ``str`` raised just far enough to press ``CHIP_PRESSURE``.

    Draws nothing and moves nothing else. The raise always gets there: at the
    top of the scale a heavy alone presses 1.76, and the two or more points
    beside it at least 0.8.
    """
    points = [RANK_POINTS[spawn.rank] for spawn in entries if spawn.rank is not None]
    top = points.index(max(points))
    raised = list(entries)
    while encounter_pressure(raised) < CHIP_PRESSURE:
        attributes = raised[top].attributes
        if attributes is None or attributes.str >= ATTRIBUTE_SCALE_MAX:
            break
        stronger = attributes.model_copy(update={"str": attributes.str + 1})
        raised[top] = raised[top].model_copy(update={"attributes": stronger})
    return raised
