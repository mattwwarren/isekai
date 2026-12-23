"""The seeded enemy roster and, on a boss floor, the floor's boss (RFC 0001 D-FLOOR).

Depth reaches the roster through ``curves`` alone: every hostile on a floor
telegraphs at that floor's tier, hits and takes damage on that floor's D-FODDER
curve, and arrives in that floor's pack size. The checkpoint room is
deliberately left empty -- a warp destination the player cannot stand in is not
a checkpoint (D-DEATH). A boss floor places no pack at all, and a miniboss
event's room is vacated (D-CADENCE as amended by #1043), but every chamber's
draw is still made, so no other chamber's archetype or block moves
(``vacate_rooms`` is the miniboss room's post-step).

This is the roster with ``ISEKAI_FLOOR_POINTS`` off. On, ``floors.encounters``
places the hostiles instead, and only ``generate_boss``, ``draw_archetype`` and
``archetype_weights`` are used from here (RFC 0021 A1).
"""

from __future__ import annotations

import math
import random
from collections.abc import Sequence

from isekai_oracle.contract.common import ActorKind, RoomKind
from isekai_oracle.contract.floor import Boss, Spawn
from isekai_oracle.contract.rotation import Answer
from isekai_oracle.floors import curves, layout, rumors, stat_block
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.floors.layout import Layout

ROSTER_SALT = 0x2C3

HOSTILE_ARCHETYPES = (
    "husk",
    "pikeman",
    "censer-bearer",
    "kennel-hound",
    "stitched-choir",
    "lamp-thief",
)
BOSS_ARCHETYPES = (
    "the-warden",
    "the-choirmaster",
    "the-first-descender",
    "the-kennel-master",
)


ANSWER_TILT_STEP = 1
"""Weight an answer adds per strength to each hostile archetype leaning on its attribute (RFC 0013 A5).

Flat: an archetype whose bias (``stat_block.ATTRIBUTE_BIAS_BY_ARCHETYPE``) on
the answered attribute is positive weighs ``1 + ANSWER_TILT_STEP * strength``,
every other weighs 1, so every archetype stays possible. Starting tuning,
reversible; E1 (#804) retunes it."""


def archetype_weights(answer: Answer) -> tuple[int, ...]:
    """Each of ``HOSTILE_ARCHETYPES``' draw weight under ``answer``, in that order: the tilt (RFC 0013 A5)."""
    tilted = 1 + ANSWER_TILT_STEP * answer.strength
    return tuple(
        tilted if stat_block.ATTRIBUTE_BIAS_BY_ARCHETYPE.get(archetype, {}).get(answer.attribute, 0) > 0 else 1
        for archetype in HOSTILE_ARCHETYPES
    )


def generate_roster(
    floor: int, seed: int, graph: Layout, *, stat_blocks: bool = False, answer: Answer | None = None
) -> tuple[list[Spawn], Boss | None]:
    """Populate ``graph``'s chambers, and name a boss if the cadence puts one here.

    Most floors return ``None`` for the boss: D-CADENCE stands one on every
    tenth floor, and the descent ends at the stairs everywhere else. A boss
    floor returns no hostile spawn, so the boss is its only hostile body
    (D-CADENCE as amended by #1043); every chamber's archetype is still drawn
    there and dropped, so the stream is the one it always was. A miniboss
    event's room is vacated after this, by ``vacate_rooms``.

    With ``stat_blocks`` every hostile and the boss carry an attribute block
    and their archetype's resistance (RFC 0012 A2, ``stat_block``), each keyed
    on its own room, and a hostile of an archetype in
    ``stat_block.BLOW_TYPE_BY_ARCHETYPE`` also carries its ``blow_type`` (RFC
    0014 A2), a static lookup on the archetype drawn. The shared ``rng`` still
    makes exactly one draw per chamber, the archetype, in room order, so a
    gate-on roster with no answer is the gate-off one plus its blocks and blow
    types.

    ``answer`` is the world's answer (RFC 0013 A5), and it applies only with
    ``stat_blocks``: with the gate off it is ignored whole, so a gate-off
    roster is byte-identical whatever the world answered (R1). With both, each
    chamber's archetype is one weighted draw (``archetype_weights``), still
    exactly one draw per chamber, and every hostile and the boss carry the
    answer's raises (``stat_block.apply_answer``). A weighted draw consumes
    the stream differently from a uniform one (``choices`` takes ``random()``,
    ``choice`` takes bits), so a floor under any answer redraws every
    chamber's archetype against the floor with none. The boss's archetype is
    not tilted: it is a pure function of ``(seed, floor)`` (D-TAUNT).
    """
    answer = answer if stat_blocks else None
    rng = random.Random(seed ^ floor ^ ROSTER_SALT)
    weights = None if answer is None else archetype_weights(answer)

    boss_floor = curves.is_boss_floor(floor)

    spawns: list[Spawn] = []
    for room in graph.rooms:
        if room.kind is not RoomKind.CHAMBER:
            continue
        archetype = draw_archetype(rng, weights)
        # The draw above is made either way: dropping a pack must not shift the stream.
        if boss_floor:
            continue
        blocks: stat_block.StatBlockFields = (
            stat_block.hostile_fields(seed, floor, room.id, archetype, answer=answer) if stat_blocks else {}
        )
        spawns.append(_hostile_spawn(floor, room.id, archetype, blocks, stat_blocks=stat_blocks))
    return spawns, generate_boss(floor, seed, graph, stat_blocks=stat_blocks, answer=answer)


def generate_boss(
    floor: int, seed: int, graph: Layout, *, stat_blocks: bool = False, answer: Answer | None = None
) -> Boss | None:
    """``floor``'s boss, or ``None`` off the cadence (D-CADENCE); its gates are ``generate_roster``'s.

    Drawn from streams of its own, so it is the same boss whether
    ``generate_roster`` or ``floors.encounters`` placed the hostiles.
    """
    if not curves.is_boss_floor(floor):
        return None
    answer = answer if stat_blocks else None
    name, archetype = _boss_identity(seed, floor, graph.boss_room)
    blocks: stat_block.StatBlockFields = (
        stat_block.boss_fields(seed, floor, graph.boss_room, archetype, answer=answer) if stat_blocks else {}
    )
    return Boss(
        name=name,
        room=graph.boss_room,
        archetype=archetype,
        telegraph_tier=curves.boss_telegraph_tier(floor),
        hp_max=curves.boss_hp_max(floor),
        will_max=curves.boss_will_max(floor),
        **blocks,
    )


def draw_archetype(rng: random.Random, weights: tuple[int, ...] | None) -> str:
    """One archetype: exactly one draw from ``rng``, uniform with no answer, weighted with one."""
    if weights is None:
        return rng.choice(HOSTILE_ARCHETYPES)
    return rng.choices(HOSTILE_ARCHETYPES, weights=weights)[0]


def _hostile_spawn(
    floor: int, room_id: str, archetype: str, blocks: stat_block.StatBlockFields, *, stat_blocks: bool = False
) -> Spawn:
    """One chamber's hostile pack; ``archetype`` is the shared stream's draw and ``blocks`` its fields, both made.

    With ``stat_blocks`` an archetype in the blow type table also gets its
    ``blow_type`` (RFC 0014 A2): the key is passed only when there is one, as
    the contract refuses an explicit null, and the lookup draws nothing.
    """
    typed: stat_block.SpawnOnlyFields = {}
    blow = stat_block.blow_type_for(archetype) if stat_blocks else None
    if blow is not None:
        typed["blow_type"] = blow
    return Spawn(
        room=room_id,
        actor_kind=ActorKind.HOSTILE,
        archetype=archetype,
        telegraph_tier=curves.hostile_telegraph_tier(floor),
        count=curves.hostiles_per_room(floor),
        persona_id=None,
        hp_max=curves.hostile_hp_max(floor),
        strike_power=curves.hostile_strike_power(floor),
        **blocks,
        **typed,
    )


def vacate_rooms(spawns: Sequence[Spawn], rooms: frozenset[str]) -> list[Spawn]:
    """``spawns`` without the packs standing in ``rooms``: a miniboss event's room holds no hostile (#1043).

    D-CADENCE as amended: on a floor where a miniboss event rolls, no hostile
    spawn is placed in that event's room, and every other chamber keeps its
    own. A post-step like ``apply_roster_shift``, so ``generate_roster`` has
    already made every chamber's one draw and keyed every block on its own
    room: dropping a pack here shifts nothing any other pack carries. Run it
    before a shift, so the shift scales only the packs that exist.
    """
    return [spawn for spawn in spawns if spawn.room not in rooms]


def apply_roster_shift(spawns: Sequence[Spawn], shift: float) -> list[Spawn]:
    """``spawns`` with their head-count scaled by ``1 + shift``: a ``roster_mix`` move (RFC 0010 A5).

    ``shift`` is a fraction of the floor's hostile head-count, with its
    standing held fixed: the new total is ``H * (1 + shift)`` rounded half up,
    shared out room by room by cumulative rounding, so every room keeps its
    place in the order and the total is exact. A spawn whose count rounds to
    zero is dropped (``Spawn.count`` is at least one). Only ``count`` moves; no
    draw is made, so the archetypes and the rooms are the ones generation
    drew. A shift of zero returns the spawns as they are. ``generate_roster``'s
    own signature is left alone: this is a post-step on what it built.
    """
    if shift == 0:
        return list(spawns)
    factor = 1 + shift
    shifted: list[Spawn] = []
    cumulative = 0
    for spawn in spawns:
        before = _round_half_up(cumulative * factor)
        cumulative += spawn.count
        count = _round_half_up(cumulative * factor) - before
        if count > 0:
            shifted.append(spawn.model_copy(update={"count": count}))
    return shifted


def _round_half_up(value: float) -> int:
    return math.floor(value + 0.5)


def boss_identity(seed: int, floor: int) -> tuple[str, str]:
    """The boss's name and archetype -- a pure function of ``(seed, floor)`` (D-TAUNT, RFC 0008).

    Callable before the floor exists: floor five names the boss it is
    taunted by long before floor ten is generated. ``generate_roster`` draws
    the identical pair over the same layout it already built, so a floor's
    boss always carries exactly what this returns for its floor. Raises for a
    floor off D-CADENCE's boss cadence: asking a bossless floor who its boss
    is is a caller error, not an absent value.
    """
    if not curves.is_boss_floor(floor):
        msg = f"floor {floor} is not a boss floor"
        raise ValueError(msg)
    boss_room = layout.generate_layout(floor, seed).boss_room
    return _boss_identity(seed, floor, boss_room)


def _boss_identity(seed: int, floor: int, boss_room: str) -> tuple[str, str]:
    """``boss_identity``'s draw, keyed on a boss room already in hand (keyed_rng.py)."""
    rng = keyed_random(seed, floor, "boss", boss_room)
    return rng.choice(rumors.NAMES), rng.choice(BOSS_ARCHETYPES)
