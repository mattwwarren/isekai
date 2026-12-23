"""The floor's NPC personas and the spawns that place them.

Every persona gets exactly one neutral spawn (D-SOCIAL: an NPC is a target for
social verbs, not scenery), so Godot never has to infer where a persona stands.

A persona's id carries the rotation of the document it stands on from
rotation one on (RFC 0010 D-WHEEL): ``persona:{floor}:{index}`` at rotation 0, exactly as before the wheel,
and ``persona:r{rotation}:{floor}:{index}`` after. Everything the oracle keys on
a persona -- conversation history, backfill jobs, an NPC actor's progress --
therefore never crosses a turn. ``persona_id`` mints the format and
``persona_rotation`` reads it back, in one file so the two cannot drift.

A floor may also carry one lost persona (RFC 0019 A2, D-LOST as proposed): the
run that turned the wheel, come back on the floor it reached
(``MintContext.lost``, minted by ``floors.lost``). She is appended after every
other persona and drawn from keyed streams only, so no other persona moves.

A wanderer is a persona that carries a ``kind`` (RFC 0019 A3, D-WANDER as
proposed, not yet in ARCHITECTURE.md), the same predicate as the game's
``WandererRoster.is_wanderer`` so the two cannot disagree. Base adventurers and
kin are stamped ``kind: "adventurer"`` (``adventurer_kind_fields``) and the lost
carries ``kind: "lost"``; a persona with no ``kind`` (stored before A3, or a
backfill replacement) is static, and D-NPC still backfills it. The oracle
backfills a persona iff the game does not wander it (``is_wanderer``).
"""

from __future__ import annotations

import random
import re
from collections.abc import Collection, Sequence
from dataclasses import dataclass
from typing import TYPE_CHECKING, TypedDict

from isekai_oracle.contract.common import ActorKind, RoomKind
from isekai_oracle.contract.floor import Persona, PersonaKind, Room, Rumor, Spawn
from isekai_oracle.floors import curves, rumors, stat_block
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.floors.persona_source import PersonaFlavor, PersonaSource

if TYPE_CHECKING:
    from isekai_oracle.domain.run_record import PreviousRun
    from isekai_oracle.floors.lost import StoredLost

PERSONA_SALT = 0x4A9
NPC_ARCHETYPE = "npc"

PERSONA_ARCHETYPES = (
    "lamplighter",
    "ledger-keeper",
    "gate-warden",
    "bell-carrier",
    "wall-listener",
)

# Archetypes whose disposition is a fixed authored value rather than a draw.
# Deliberately not restricted to PERSONA_ARCHETYPES: the anchors are a contract
# about what these names mean wherever an archetype comes from, including a
# document stored before the generator drew any of them.
DISPOSITION_BY_ARCHETYPE = {
    "warden": -0.4,
    "hermit": 0.0,
    "pilgrim": 0.3,
}
DISPOSITION_VARIANCE = 0.2

_ROTATED_PERSONA_ID = re.compile(r"persona:r([1-9][0-9]*):[0-9]+:[0-9]+")
_PERSONA_ID_FLOOR = re.compile(r"persona:(?:r[1-9][0-9]*:)?([0-9]+):[0-9]+")


class _KindFields(TypedDict, total=False):
    """A persona's ``kind``, omitted when it has none: the contract rejects an explicit null."""

    kind: PersonaKind


def adventurer_kind_fields() -> _KindFields:
    """The ``kind`` a base adventurer or kin persona carries (RFC 0019 A3): ``adventurer``, so the game wanders her."""
    return {"kind": "adventurer"}


def is_wanderer(persona: Persona) -> bool:
    """Whether the game wanders ``persona``: it carries a ``kind`` (``game/floors/wanderer_roster.gd``'s predicate)."""
    return persona.kind is not None


def adventurer_count(context: MintContext, draw: PersonaDraw) -> int:
    """How many adventurers a floor carries: its base count plus its kin (RFC 0019 A3, D-RUMORCARRY as proposed).

    The lost is not one (she carries only the record's rumors). The rumor pool
    is built before the personas, so the document asks this first.
    """
    return _persona_count(context, admitted=draw.admitted) + len(draw.lineages)


def _persona_count(context: MintContext, *, admitted: bool) -> int:
    """The floor's persona count from the decade allotment (#1045), 0 or 1, and 0 unless ``admitted`` (#1094)."""
    return curves.persona_count(context.seed, context.rotation, context.floor, admitted=admitted)


def admits(previous: PreviousRun | None) -> bool:
    """Whether the run that turned the wheel admits its rotation's wanderers (RFC 0019 A1, D-UNLOCK).

    Only a run that cleared ``curves.UNLOCK_FLOOR`` does, proven by its deepest
    floor (``PreviousRun.deepest``: the column or the record, whichever is
    deeper). No previous run -- a command turn, a missing run row or an
    unreadable record -- admits no one.
    """
    return previous is not None and curves.clears_unlock(previous.deepest)


@dataclass(frozen=True, slots=True)
class MintContext:
    """Where a persona id is minted: the floor, its seed and the rotation of the document being built.

    ``rotation`` has no default on purpose. It is always the document's own
    rotation, never the world's current one, and a forgotten rotation must fail
    at type-check time rather than mint a rotation-zero id on a rotation-N
    document.

    ``stat_blocks`` is the producer gate (``ISEKAI_SPAWN_ATTRIBUTES``, RFC 0012
    A2), read once per build by the caller that makes the context. It is
    defaulted, the opposite of ``rotation`` and for the opposite reason: off is
    the fail-safe value, so a future producer site that forgets it writes no
    block rather than writing one into a floor nothing can later edit.

    ``lost`` is the lost persona this floor carries (RFC 0019 A2): the
    descriptor the turn stored, read back for this floor by
    ``floors.turn.stored_lost``. Defaulted to none, so every context built
    without it builds exactly what it built before.

    ``floor_points`` is the other producer gate (``ISEKAI_FLOOR_POINTS``, RFC
    0021 A1), read once per build like ``stat_blocks`` and off by default for
    the same reason. It places the hostiles only, so the backfill job, which
    builds none, leaves it alone.
    """

    floor: int
    seed: int
    rotation: int
    stat_blocks: bool = False
    lost: StoredLost | None = None
    floor_points: bool = False


def persona_id(rotation: int, floor: int, index: int) -> str:
    """A persona's id: today's ``persona:{floor}:{index}`` at rotation 0, ``persona:r{rotation}:...`` after."""
    if rotation == 0:
        return f"persona:{floor}:{index}"
    return f"persona:r{rotation}:{floor}:{index}"


def persona_rotation(persona_id: str) -> int:
    """The rotation a persona id was minted in. No ``r`` segment -- or anything unrecognised -- is rotation 0."""
    match = _ROTATED_PERSONA_ID.fullmatch(persona_id)
    return 0 if match is None else int(match.group(1))


def persona_floor(persona_id: str) -> int | None:
    """The floor a persona id was minted on, the document it stands on. ``None`` when the id is unrecognised.

    A wanderer's death frame names the floor it died on, not its home floor, so
    the backfill gate reads the home floor off the id, beside ``persona_rotation``.
    """
    match = _PERSONA_ID_FLOOR.fullmatch(persona_id)
    return None if match is None else int(match.group(1))


def persona_disposition(seed: int, floor: int, persona_id: str, archetype: str) -> float:
    """How one persona leans toward the player before any social verb lands (D-SOCIAL).

    Drawn from the persona's own key, never from ``generate_personas``'s shared
    stream: a persona's disposition must not move when the floor gains or loses
    a neighbour, which is also what lets a stored floor be filled in on read
    (``floors.fill.read_floor``) rather than regenerated.
    """
    anchored = DISPOSITION_BY_ARCHETYPE.get(archetype)
    if anchored is not None:
        return anchored

    rng = keyed_random(seed, floor, "persona", persona_id)
    return rng.uniform(-DISPOSITION_VARIANCE, DISPOSITION_VARIANCE)


def _block_fields(context: MintContext, persona_id: str, archetype: str) -> stat_block.StatBlockFields:
    """A persona's block under the context's gate, keyed on her own id; nothing when the gate is off."""
    if not context.stat_blocks:
        return {}
    return stat_block.persona_fields(context.seed, context.floor, persona_id, archetype)


def next_persona_id(floor: int, existing: Sequence[Persona], rotation: int) -> str:
    """The next free persona id on this floor, in the rotation of the document it will stand on.

    Counted past every id the floor already carries, retired ones included: a
    retired persona is still in the document (a rumor may name them), so reusing
    their index would put two different people under one id.
    """
    taken = {persona.id for persona in existing}
    index = len(taken)
    while persona_id(rotation, floor, index) in taken:
        index += 1
    return persona_id(rotation, floor, index)


def unused_persona_name(
    seed: int, floor: int, persona_id: str, existing: Sequence[Persona], *, also_taken: Collection[str] = ()
) -> str:
    """A name from the shared pool that nobody on this floor is using.

    Drawn from the persona's own key rather than a shared stream, the same rule
    ``persona_disposition`` follows and for the same reason: a name derived from
    generation order would change if the floor were ever rebuilt in a different
    order. Falls back to the keyed pick when every name is taken -- a floor with
    more personas than names has a duplicate name, which is cosmetic, where
    having no name at all would be a contract violation. ``also_taken`` is
    names to avoid that nobody on the floor carries: a kin persona's lineage
    (RFC 0010 A5), so kin never shares the dead one's name.
    """
    taken = {persona.name for persona in existing} | set(also_taken)
    rng = keyed_random(seed, floor, "backfill-name", persona_id)
    pool = list(rumors.NAMES)
    rng.shuffle(pool)
    return next((name for name in pool if name not in taken), pool[0])


def backfill_persona(
    context: MintContext,
    *,
    room: str,
    text: str,
    existing: Sequence[Persona],
) -> Persona:
    """The body that takes a killed persona's place (C4).

    Everything but ``text`` is this module's own business, exactly as it is at
    generation: the id, the name, and the three numbers that come off the depth
    curves. ``text`` is the one field a model wrote, which is why it arrives as
    an argument rather than being fetched here -- ``floors/`` has never owned a
    model call and does not start now. ``context`` is the document's floor,
    seed and rotation, so the replacement's id is minted in the rotation of the
    document it joins.

    The replacement holds no rumors. What the dead one knew died with them; the
    floor's pool is unchanged, and a rumor they were holding is simply no longer
    held by anyone.

    With ``context.stat_blocks`` she carries an attribute block keyed on her
    new id (RFC 0012 A2); off, she carries none, exactly as before.
    """
    floor, seed = context.floor, context.seed
    new_id = next_persona_id(floor, existing, context.rotation)
    archetype = keyed_random(seed, floor, "backfill-archetype", new_id).choice(list(PERSONA_ARCHETYPES))
    return Persona(
        id=new_id,
        name=unused_persona_name(seed, floor, new_id, existing),
        room=room,
        archetype=archetype,
        text=text,
        rumors=[],
        disposition=persona_disposition(seed, floor, new_id, archetype),
        will_max=curves.persona_will_max(floor),
        hp_max=curves.persona_hp_max(floor),
        **_block_fields(context, new_id, archetype),
    )


def spawn_for(persona: Persona) -> Spawn:
    """The one neutral spawn a persona gets, the same shape ``generate_personas`` builds.

    It carries the persona's own attribute block and resistance when she holds
    them (RFC 0012 A2), as copies, and neither key when she does not: the
    contract refuses an explicit null, so an absent block is omitted, never
    passed as ``None``. It never reads the gate; it mirrors the persona.
    """
    blocks: stat_block.StatBlockFields = {}
    if persona.attributes is not None:
        blocks["attributes"] = persona.attributes.model_copy()
    if persona.resist is not None:
        blocks["resist"] = dict(persona.resist)
    return Spawn(
        room=persona.room,
        actor_kind=ActorKind.NEUTRAL,
        archetype=NPC_ARCHETYPE,
        telegraph_tier=0,
        count=1,
        persona_id=persona.id,
        hp_max=curves.HOSTILE_HP_MAX_DEFAULT,
        strike_power=curves.HOSTILE_STRIKE_POWER_DEFAULT,
        **blocks,
    )


@dataclass(frozen=True, slots=True)
class PersonaDraw:
    """Who a floor's personas are drawn for: whether its rotation is admitted, and the kin it adds.

    ``admitted`` has no default on purpose, like ``MintContext.rotation``: a
    forgotten unlock (RFC 0019 A1, ``admits``) must fail at type-check time
    rather than inhabit a floor. ``lineages`` are the kin (``add_standing``)
    already spent from the decade's headroom by the caller.
    """

    admitted: bool
    lineages: Sequence[str] = ()


def _with_the_lost(
    context: MintContext,
    habitable: Sequence[Room],
    persona_source: PersonaSource,
    rumor_pool: Sequence[Rumor],
    personas: list[Persona],
) -> list[Persona]:
    """``personas`` with the lost persona ``context.lost`` describes appended, or unchanged when it carries none.

    She takes the next free id and draws her room and archetype from keyed
    streams of that id, never the shared one. She carries the stored name, the
    pool's first ``facts`` record rumors (``rumors.record_fact_ids``),
    ``kind: "lost"`` and, under the producer gate, a block keyed on her id,
    never on the record. No lineage, source or retired flag, and nothing a
    skill, effect or build could ride on.
    """
    lost = context.lost
    if lost is None:
        return personas
    floor, seed = context.floor, context.seed
    minted = next_persona_id(floor, personas, context.rotation)
    held = rumors.record_fact_ids(rumor_pool, lost.facts)
    room = keyed_random(seed, floor, "lost-room", minted).choice(list(habitable))
    archetype = keyed_random(seed, floor, "lost-archetype", minted).choice(PERSONA_ARCHETYPES)
    flavor = PersonaFlavor(
        floor=floor,
        room_kind=room.kind.value,
        archetype=archetype,
        rumor_hints=tuple(rumor.text for rumor in rumor_pool if rumor.id in held),
    )
    her = Persona(
        id=minted,
        name=lost.name,
        room=room.id,
        archetype=archetype,
        text=persona_source.personas(seed=seed ^ len(personas), count=1, flavor=flavor)[0],
        rumors=held,
        disposition=persona_disposition(seed, floor, minted, archetype),
        will_max=curves.persona_will_max(floor),
        hp_max=curves.persona_hp_max(floor),
        kind="lost",
        **_block_fields(context, minted, archetype),
    )
    return [*personas, her]


def generate_personas(
    context: MintContext,
    rooms: Sequence[Room],
    persona_source: PersonaSource,
    rumor_pool: Sequence[Rumor],
    draw: PersonaDraw,
) -> tuple[list[Persona], list[Spawn]]:
    """Build the floor's personas, with ids in the document's rotation, and the neutral spawns that place them.

    The rotation changes only the ids, never a draw: rotation zero builds
    exactly what it built before the wheel. A rotation-N persona's keyed draws
    (disposition, rumor assignment) are keyed on its own id, so it draws from
    a stream of its own by construction. So is her attribute block under
    ``context.stat_blocks`` (RFC 0012 A2), which her neutral spawn copies.

    The count is rotation-dependent (#1045) and gated (#1094, RFC 0019 A1):
    ``curves.persona_count`` reads the decade allotment for
    ``context.rotation`` only when ``draw.admitted`` (``admits``: the run that
    turned the wheel cleared ``curves.UNLOCK_FLOOR``), and rotation zero holds
    none either way. A floor is built once and never regenerated (D-FLOOR), so
    a stored floor keeps the personas it was built with; only floors built from
    here on follow the gate.

    ``draw.lineages`` adds one persona per entry after the floor's own, kin to the
    one named (an ``add_standing`` move, RFC 0010 A5). They are drawn after
    every base draw on the same stream, at ids past the base count, and their
    rumor draws come after the base ones, so the base personas are byte for
    byte what a call with no lineage builds. A kin persona's name is the
    keyed unused name (``unused_persona_name``), never the lineage itself; it
    carries ``lineage``, which a base persona omits. ``draw.lineages`` is not capped
    here: the caller has already spent them from the decade's headroom
    (``curves.kin_headroom``, ``rotation_moves.floor_moves``).

    ``context.lost`` appends the lost persona last (RFC 0019 A2,
    ``_with_the_lost``), outside the allotment and the kin budget. Her draws
    are keyed on her own id and never touch the shared stream, so every other
    persona is byte for byte what a context without her builds.
    """
    floor, seed = context.floor, context.seed
    rng = random.Random(seed ^ floor ^ PERSONA_SALT)

    # A persona standing in the boss room would be in the arena when the fight
    # starts, so they are placed anywhere else on the floor.
    habitable = [room for room in rooms if room.kind is not RoomKind.BOSS]
    lineages = draw.lineages
    count = _persona_count(context, admitted=draw.admitted)
    tellable = rumors.adventurer_rumors(rumor_pool)
    names = rng.sample(rumors.NAMES, count)
    persona_ids = [persona_id(context.rotation, floor, index) for index in range(count + len(lineages))]
    held = rumors.assign_persona_rumors(seed, persona_ids, rumor_pool)
    hints = tuple(rumor.text for rumor in tellable)

    personas: list[Persona] = []
    for index, minted in enumerate(persona_ids[:count]):
        room = rng.choice(habitable)
        archetype = rng.choice(PERSONA_ARCHETYPES)
        flavor = PersonaFlavor(floor=floor, room_kind=room.kind.value, archetype=archetype, rumor_hints=hints)
        personas.append(
            Persona(
                id=minted,
                name=names[index],
                room=room.id,
                archetype=archetype,
                text=persona_source.personas(seed=seed ^ index, count=1, flavor=flavor)[0],
                rumors=held[minted],
                disposition=persona_disposition(seed, floor, minted, archetype),
                will_max=curves.persona_will_max(floor),
                hp_max=curves.persona_hp_max(floor),
                **adventurer_kind_fields(),
                **_block_fields(context, minted, archetype),
            )
        )
    for index, (minted, lineage) in enumerate(zip(persona_ids[count:], lineages, strict=True), start=count):
        room = rng.choice(habitable)
        archetype = rng.choice(PERSONA_ARCHETYPES)
        flavor = PersonaFlavor(floor=floor, room_kind=room.kind.value, archetype=archetype, rumor_hints=hints)
        personas.append(
            Persona(
                id=minted,
                name=unused_persona_name(seed, floor, minted, personas, also_taken={lineage}),
                room=room.id,
                archetype=archetype,
                text=persona_source.personas(seed=seed ^ index, count=1, flavor=flavor)[0],
                rumors=held[minted],
                disposition=persona_disposition(seed, floor, minted, archetype),
                will_max=curves.persona_will_max(floor),
                hp_max=curves.persona_hp_max(floor),
                lineage=lineage,
                **adventurer_kind_fields(),
                **_block_fields(context, minted, archetype),
            )
        )

    personas = _with_the_lost(context, habitable, persona_source, rumor_pool, personas)
    return personas, [spawn_for(persona) for persona in personas]
