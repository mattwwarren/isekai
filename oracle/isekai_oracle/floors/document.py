"""Assemble one floor document from its parts (RFC 0001 D-FLOOR)."""

from __future__ import annotations

from collections.abc import Sequence
from typing import TypedDict, overload

from isekai_oracle.contract.common import FloorEventKind, RoomKind
from isekai_oracle.contract.floor import Ambient, Boss, Floor, PoolOnDefeat, Rumor, Spawn
from isekai_oracle.contract.rotation import Answer
from isekai_oracle.domain.run_record import PreviousRun
from isekai_oracle.floors import curves, encounters, events, layout, personas, roster, rumors
from isekai_oracle.floors.persona_source import PersonaSource
from isekai_oracle.floors.rotation_moves import NO_MOVES, FloorMoves


class _BossField(TypedDict, total=False):
    """An optional keyword ``Floor`` takes by omission rather than as null."""

    boss: Boss


class _RotationField(TypedDict, total=False):
    """``rotation``, omitted at rotation 0: the contract rejects an explicit null, and zero is its absence."""

    rotation: int


class _WorldFields(TypedDict, total=False):
    """``ambient`` and ``resilience``, each omitted unless a lean sets it: the contract rejects an explicit null."""

    ambient: Ambient
    resilience: int


class _PointField(TypedDict, total=False):
    """``point_total``, omitted where no pool was spent: the contract rejects an explicit null."""

    point_total: int


class _RosterGates(TypedDict):
    """What the hostiles and the boss are both generated under."""

    stat_blocks: bool
    answer: Answer | None


def _world_fields(moves: FloorMoves) -> _WorldFields:
    """What a lean sets on the floor, a resilience of 0 included.

    D-LEAN (ARCHITECTURE.md).
    """
    fields: _WorldFields = {}
    if moves.ambient is not None:
        fields["ambient"] = moves.ambient
    if moves.resilience is not None:
        fields["resilience"] = moves.resilience
    return fields


@overload
def build_floor_document(
    world: str,
    floor: int,
    seed: int,
    persona_source: PersonaSource,
    rotation: int,
    *,
    stat_blocks: bool = False,
    floor_points: bool = False,
) -> Floor: ...


@overload
def build_floor_document(
    world: str,
    floor: int,
    seed: int,
    persona_source: PersonaSource,
    *,
    rotation: int,
    stat_blocks: bool = False,
    floor_points: bool = False,
) -> Floor: ...


@overload
def build_floor_document(
    world: str,
    floor: int,
    seed: int,
    *,
    persona_source: PersonaSource,
    rotation: int,
    stat_blocks: bool = False,
    floor_points: bool = False,
) -> Floor: ...


def build_floor_document(
    world: str,
    floor: int,
    seed: int,
    persona_source: PersonaSource,
    rotation: int,
    **kwargs: object,
) -> Floor:
    """Build ``floor``'s document in ``rotation``. Pure given a deterministic ``persona_source``.

    ``seed`` is the rotation's own seed (``floors.service.seed_for_rotation``);
    ``rotation`` only stamps the document and mints its persona ids
    (RFC 0010 D-WHEEL). It has
    no default: a forgotten rotation must not silently build rotation zero.
    Rotation zero omits the key, so its documents are byte-identical to the
    ones built before the wheel. Builds with no previous run; the rumors of the
    record are ``build_remembered_floor_document``'s. Builds with the producer
    gate off (RFC 0012 A2): a build with blocks passes a ``MintContext`` with
    ``stat_blocks`` to ``build_remembered_floor_document``. ``floor_points``
    is the other gate (RFC 0021 A1), off by default too.
    """
    stat_blocks = kwargs.pop("stat_blocks", False)
    floor_points = kwargs.pop("floor_points", False)
    if not isinstance(stat_blocks, bool) or not isinstance(floor_points, bool) or kwargs:
        raise TypeError

    context = personas.MintContext(floor, seed, rotation, stat_blocks, floor_points=floor_points)
    return build_remembered_floor_document(context, world, persona_source, None)


def _hostiles(
    context: personas.MintContext, graph: layout.Layout, miniboss_rooms: frozenset[str], moves: FloorMoves
) -> tuple[list[Spawn], Boss | None]:
    """The floor's hostiles and boss: encounters from its point pool under ``floor_points``, else a pack a chamber.

    Under the pool a miniboss room is closed before anything is spent, and
    ``moves.shift`` scales the pool: a ranked body's count is never scaled.
    Without it the shift scales each pack's count (D-GROW).
    """
    floor, seed = context.floor, context.seed
    gates = _RosterGates(stat_blocks=context.stat_blocks, answer=moves.answer)
    if context.floor_points:
        rooms = [room.id for room in graph.rooms if room.kind is RoomKind.CHAMBER and room.id not in miniboss_rooms]
        hostiles = encounters.generate_encounters(floor, seed, rooms, stat_blocks=context.stat_blocks, moves=moves)
        return hostiles, roster.generate_boss(floor, seed, graph, **gates)
    hostiles, boss = roster.generate_roster(floor, seed, graph, **gates)
    hostiles = roster.vacate_rooms(hostiles, miniboss_rooms)
    if moves.shift:
        hostiles = roster.apply_roster_shift(hostiles, moves.shift)
    return hostiles, boss


def _point_field(context: personas.MintContext, hostiles: Sequence[Spawn]) -> _PointField:
    """The total a floor states when it spent a pool; a boss floor has none to spend, so it states none."""
    if not context.floor_points or curves.is_boss_floor(context.floor):
        return {}
    return {"point_total": encounters.point_total(hostiles)}


def build_remembered_floor_document(
    context: personas.MintContext,
    world: str,
    persona_source: PersonaSource,
    previous: PreviousRun | None,
    *,
    moves: FloorMoves = NO_MOVES,
) -> Floor:
    """Build ``context.floor``'s document in ``context.rotation``, remembering ``previous``'s record.

    ``previous`` is the run that turned the wheel to this rotation
    (``floors.turn.previous_run``; RFC 0010 D-MEMORY), or ``None``. With none, or with a record that holds
    no fact, this is exactly ``build_floor_document``. It is also the unlock
    (RFC 0019 A1): the floor's own personas are drawn only when
    ``personas.admits(previous)``, so rotation zero, and a rotation whose run
    did not clear ``curves.UNLOCK_FLOOR``, holds none.

    ``moves`` is this floor's view of the rotation grammar's moves (RFC 0010
    A5, ``rotation_moves.floor_moves``), already checked by the caller: its
    shift scales the hostile roster (``roster.apply_roster_shift``), or the point
    pool under ``context.floor_points`` (``encounters.floor_pool``), and each
    lineage adds a kin persona after the floor's own, before the bravest is
    named. The kin cap lives in the caller, not here: ``generate_personas``
    does not cap kin, and ``floors.service._build_with_moves`` spends them from
    the decade's headroom (``curves.kin_headroom``) before they arrive. A
    direct caller that passes ``moves=FloorMoves(lineages=...)`` with a
    non-admitting ``previous`` bypasses that cap, because the caller has
    already checked its moves; a lean sets ``ambient`` and ``resilience`` and draws nothing
    (D-LEAN in ARCHITECTURE.md), and where none does
    both keys are absent. ``NO_MOVES`` builds exactly what this built before
    the grammar.
    Nothing here logs: a candidate built here may lose its insert race.

    ``context.stat_blocks`` puts an attribute block on every hostile, the boss
    and every persona and her spawn (RFC 0012 A2); off, none of them carries one.
    ``moves.answer``, the world's answer (RFC 0013 A5), applies only with it:
    it tilts the chambers' archetypes and raises the hostiles' and the boss's
    blocks (``roster.generate_roster``), before any shift scales the packs' counts.
    Off, it is ignored whole and the floor is the one built without it.

    ``context.floor_points`` spends the floor's point pool on ranked encounters
    in place of the packs (RFC 0021 A1, ``encounters``), names its uniques last,
    after everyone else on the floor, and states ``point_total``. Rooms, edges,
    events, personas, rumors and the boss are the ones built with it off, and
    ``moves.shift`` scales the pool before it is spent (A2).

    The events are generated before the roster: they draw from their own
    stream and need only the layout and the stairs room, and a miniboss
    event's room is vacated (``roster.vacate_rooms``), so it holds no hostile
    pack (D-CADENCE as amended by #1043). Vacating happens before any shift
    scales the packs, so it scales only the ones that exist; under the point
    pool the room is left out before the pool is spent.

    The rumor pool is built before the personas because a persona holds rumor
    ids drawn from its own floor's pool -- there is nothing else for it to hold.
    Rumors follow their carriers (RFC 0019 A3, D-RUMORCARRY as proposed): a
    floor with no adventurer or kin (``personas.adventurer_count``) generates
    none, and otherwise the pool is ``curves.rumor_count``'s, unchanged. The
    record's rumors are minted only when ``context.lost`` stands on the floor,
    ``lost.facts`` of them at most, after the base pool, and only she holds
    them; the bravest's rewrite of the first floor rumor comes after, and
    touches no record rumor. A floor with no carrier has no rumors at all.
    """
    floor, seed, rotation = context.floor, context.seed, context.rotation
    graph = layout.generate_layout(floor, seed)
    # The descent ends at the farthest chamber either way; a boss floor just
    # has a boss standing in it (D-CADENCE).
    stairs_room = graph.boss_room
    floor_events = events.generate_events(floor, seed, graph, stairs_room)
    miniboss_rooms = frozenset(event.room for event in floor_events if event.kind is FloorEventKind.MINIBOSS)
    hostiles, boss = _hostiles(context, graph, miniboss_rooms, moves)
    below_floor = curves.boss_floor_below(floor)
    boss_below = None
    if boss is None and below_floor is not None:
        name, _ = roster.boss_identity(seed, below_floor)
        boss_below = rumors.BossBelow(floor=below_floor, name=name)
    draw = personas.PersonaDraw(admitted=personas.admits(previous), lineages=moves.lineages)
    pool: list[Rumor] = []
    if personas.adventurer_count(context, draw) > 0:
        pool = rumors.generate_rumor_pool(
            floor, seed, boss.archetype if boss is not None else None, graph.rooms, boss_below=boss_below
        )
    if context.lost is not None:
        pool = rumors.mint_record_rumors(pool, floor, seed, previous, context.lost.facts)
    people, persona_spawns = personas.generate_personas(context, graph.rooms, persona_source, pool, draw)
    floor_events = events.name_the_bravest(seed, floor, floor_events, people)
    bravest_names = [event.name for event in floor_events if event.name is not None]
    if bravest_names:
        pool = rumors.name_the_bravest_rumor(pool, floor, bravest_names[0])
    taken = {persona.name for persona in people}
    taken.update(persona.lineage for persona in people if persona.lineage is not None)
    taken.update(bravest_names, (rumor.subject for rumor in pool))
    if boss_below is not None:
        taken.add(boss_below.name)
    hostiles = encounters.name_uniques(hostiles, seed, floor, taken)
    # A floor with no boss omits the key rather than naming it null: the schema
    # has no null branch for ``boss``, and neither does the model.
    boss_field: _BossField = {} if boss is None else {"boss": boss}
    rotation_field: _RotationField = {} if rotation == 0 else {"rotation": rotation}

    body_share, mana_share = curves.pool_on_defeat(floor)
    return Floor(
        id=f"floor:{world}:{floor}",
        world=world,
        floor=floor,
        **rotation_field,
        seed=seed,
        rooms=list(graph.rooms),
        edges=[list(edge) for edge in graph.edges],
        spawns=hostiles + persona_spawns,
        personas=people,
        rumors=pool,
        **boss_field,
        checkpoint=graph.checkpoint_room,
        heal_on_kill=curves.heal_on_kill(floor),
        pool_on_defeat=PoolOnDefeat(body=body_share, mana=mana_share),
        stairs_room=stairs_room,
        respawn_after_ticks=curves.RESPAWN_AFTER_TICKS_DEFAULT,
        events=floor_events,
        **_world_fields(moves),
        **_point_field(context, hostiles),
    )
