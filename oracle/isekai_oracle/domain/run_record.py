"""A run's record: what happened on the stair, folded from facts. Pure functions, no I/O.

RFC 0010 D-MEMORY. The record
is the run's memory -- floors entered, the verbs used on each and the breaks
they caused, the personas killed and by whom, the Rites granted, the bravest
bested and how -- and nothing of the build: never a skill document, an effect,
a proficiency, or a player's actor id. A killer is a label (``player``,
``enemy``, ``npc``) or a persona's name.

Shape v1, stored as JSONB on ``run.record``::

    {"v": 1,
     "floors": {"<n>": {"verbs": {verb: n}, "breaks": {state: n},
                        "killed": {persona_id: {"name": s|None, "killers": [label, ...]}}}},
     "rites": {skill_id: {"name": s, "motif": m}},
     "bravest": {event_id: {"floor": n, "name": s|None, "paths": ["yield"|"follow"|"death"]}},
     "shaped": {"<n>": {damage_type: n}},
     "weighted_kills": {"<n>": {"verbs": {verb: w}, "types": {damage_type: w}}}}

A ``floors`` entry exists exactly when a fact touched that floor, which is what
"entered" means here. ``shaped`` (RFC 0012 proposal A8, D-LEAN) is optional and
left out while nothing was shaped, so a record written before it and
``empty_record()`` are unchanged; a shaping makes no ``floors`` entry, so it
touches no floor and is no fact ``PreviousRun.has_facts`` counts.
``weighted_kills`` (RFC 0013 A3, D-KILLS) follows the same rule: optional, left
out until a player's first counted kill, and never a ``floors`` entry. Each
kill adds its ``min(overkill, KILL_OVERKILL_CAP)`` under its verb and, when
typed, its damage type; weights are fixed-point (multiples of 0.001, see
``KILL_WEIGHT_SCALE``) so float addition order cannot move the stored figure.

Two properties hold for every fold, and the tests pin both:

* **Replay safety without a ledger of its own.** ``VerbUsed``,
  ``CellsShaped`` and ``WeightedKill`` are the only counted facts. The service
  folds ``VerbUsed`` only from events ``credit_service.ingest`` newly claimed in
  ``ingested_event``, and ``CellsShaped`` and ``WeightedKill`` only after
  claiming their frame's own replay key in the fold's own transaction
  (``run_service.fold_shaped``, ``run_service.fold_kill``), so a resent frame
  counts nothing. Every other fact is set-valued and keyed (persona id, skill
  id, bravest event id with a set of paths), so a replay writes the same value.
* **Order independence.** Lists are kept sorted and unique; two names for one
  key settle on the smaller; every cap keeps the N smallest keys after each
  insert; and weights add as saturating integers. Because a key set only
  grows, "the N smallest" is monotone: a key evicted once never comes back, so
  any arrival order folds to the same record.

The caps bound one record (D-5): the worst case, every cap full and every
string at its longest, is held under ``MAX_RECORD_CHARS`` by a unit test.

**A run's record as the next rotation reads it.** :class:`PreviousRun` is the
run that turned the wheel to a rotation, as ``floors.turn.previous_run`` reads
it back: the record, and the ``deepest_floor`` column beside it. It has
something to say only when the record holds a fact (``has_facts``); a close
that no hello preceded carries an empty record and a depth, and says nothing.
"""

from __future__ import annotations

from collections import Counter
from collections.abc import Iterable, Mapping
from dataclasses import dataclass, replace
from typing import Final, NotRequired, TypedDict, assert_never

from pydantic import TypeAdapter

from isekai_oracle.contract.common import SocialBreakState, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.floor import PERSONA_NAME_MAX_LEN, Floor
from isekai_oracle.contract.link_death import DeathPayload
from isekai_oracle.contract.link_report import WorldShapedPayload
from isekai_oracle.contract.link_session import MAX_HELLO_ACTORS
from isekai_oracle.contract.skill import SKILL_NAME_MAX_LEN
from isekai_oracle.domain import social
from isekai_oracle.domain.credit import SOCIAL_VERBS

RECORD_VERSION = 1
WEIGHTED_KILLS_KEY: Final = "weighted_kills"

MAX_FLOORS = 256
"""Floors kept per run, the shallowest first."""

MAX_RITES = 64
"""Rites kept per run, by smallest skill id."""

MAX_KILLED_PER_FLOOR = 32
"""Personas kept as killed on one floor, by smallest persona id."""

MAX_KILLED_TOTAL = 128
"""Personas kept as killed across the whole run, shallowest floor first.

The aggregate cap: without it 256 floors of 32 kills each would let one record
reach megabytes, and every event batch rewrites the whole JSONB value.
"""

MAX_KILLERS = 4
"""Killer labels kept per killed persona, smallest first."""

MAX_BRAVEST = 16
"""Bravest kept per run, by smallest floor event id."""

MAX_SHAPED_FLOORS = 64
"""Floors kept in ``shaped`` per run, the shallowest first (tuning, RFC 0012 proposal A8).

Evicted by numeric floor, never string order, so ``"10"`` outranks ``"9"``.
"""

MAX_SHAPED_COUNT = 99_999
"""The most one ``(floor, damage_type)`` count in ``shaped`` can hold; further shapings saturate here (tuning).

A clamp on the stored count rather than a refusal, so a fold never depends on
how many frames arrived; the record bound holds with every ``shaped`` floor
full at ten-digit counts, so this is headroom, not what keeps it.
"""

KILL_OVERKILL_CAP = 5.0
"""The most one kill can weigh, whatever its overkill (tuning, RFC 0013 D-KILLS; E1 retunes it).

An overkill is the killing blow's damage over the HP the body had left, never
below 1.0 on the wire; a wild one-shot weighs no more than five exact kills.
"""

KILL_WEIGHT_SCALE = 1000
"""Weights are exact multiples of ``1 / KILL_WEIGHT_SCALE``: added as integer milli-units, stored as floats.

Float addition is not associative, so summing raw floats would let arrival
order move the stored figure (1.1 + 2.2 + 3.3 is 6.6 one way and
6.6000000000000005 another). Integer milli-units add exactly; the cost is that
an overkill is quantised to 0.001 (2.5004 is stored as 2.5).
"""

MAX_KILL_WEIGHT = 99_999.0
"""The most one ``(floor, verb)`` or ``(floor, damage_type)`` weight in ``weighted_kills`` can hold (tuning).

A clamp, not a refusal, like ``MAX_SHAPED_COUNT``; the record bound is priced
with every weight one milli-unit under it, the longest figure it can print.
"""

MAX_KILL_FLOORS = 20
"""Floors kept in ``weighted_kills`` per run, the shallowest first (tuning, RFC 0013 A3).

Evicted by numeric floor, like ``MAX_SHAPED_FLOORS``. Sized to the headroom
``MAX_RECORD_CHARS`` leaves (every verb and every type full is ~400 characters
a floor); raising that bound is a cross-runtime change (``game/run/local_record.gd``).
"""

ID_MAX_LEN = 80
"""Every stored id (persona, skill, motif, floor event) is clipped to this."""

MAX_RECORD_CHARS = 192_000
"""The serialized size no record can exceed, every cap full and every string at its longest.

Not enforced at write time -- a size check there would make the fold depend on
arrival order -- but proved by construction: the caps above bound every
collection and the clips bound every string, and a unit test fills all of them
(with ten-digit counts) and holds the result under this figure.
"""

MAX_RUN_ACTORS = 4 * MAX_HELLO_ACTORS
"""Bodies one run's row keeps, unioned across every hello that names it (R8).

One hello or one ``run_ended`` names at most ``MAX_HELLO_ACTORS``, but a run
spans reconnects and ``player:<peer_id>`` may change across them (#503, #499),
so the union has to outgrow one frame or a listen server would be truncated.
Beyond the cap the lexicographically largest ids are dropped; a frame from a
dropped id still routes to the newest open run in its world.
"""

PATH_KILL = "death"
"""A bravest killed rather than talked down. Mirrors ``teaching_service.DEATH_BREAK_STATE``.

Restated rather than imported: ``teaching_service`` imports ``invention.service``,
which imports ``run_service``, which imports this module. A unit test holds the
two strings equal.
"""

KILLER_PLAYER = "player"
KILLER_ENEMY = "enemy"
KILLER_NPC = "npc"


class KilledEntry(TypedDict):
    name: str | None
    killers: list[str]


class FloorEntry(TypedDict):
    verbs: dict[str, int]
    breaks: dict[str, int]
    killed: dict[str, KilledEntry]


class RiteEntry(TypedDict):
    name: str
    motif: str


class BravestEntry(TypedDict):
    floor: int
    name: str | None
    paths: list[str]


class WeightedKillsEntry(TypedDict):
    verbs: dict[str, float]
    types: dict[str, float]


class RunRecord(TypedDict):
    v: int
    floors: dict[str, FloorEntry]
    rites: dict[str, RiteEntry]
    bravest: dict[str, BravestEntry]
    # Optional, not a version bump: every stored row predates it and must still load.
    shaped: NotRequired[dict[str, dict[str, int]]]
    # Optional, not a version bump, for the same reason (RFC 0013 A3).
    weighted_kills: NotRequired[dict[str, WeightedKillsEntry]]


_RECORD_ADAPTER = TypeAdapter(RunRecord)


@dataclass(frozen=True, slots=True)
class VerbUsed:
    """One newly claimed verb use by a player, on the floor it happened on. The only counted fact."""

    floor: int
    verb: Verb
    break_state: SocialBreakState | None


@dataclass(frozen=True, slots=True)
class PersonaKilled:
    """A persona fell. ``killer`` is a label until a floor document names a persona killer."""

    floor: int
    persona_id: str
    name: str | None
    killer: str
    killer_persona_id: str | None = None


@dataclass(frozen=True, slots=True)
class BravestBested:
    """A floor's bravest went down, by ``yield``, ``follow`` or ``PATH_KILL``."""

    floor: int
    event_id: str
    name: str | None
    path: str


@dataclass(frozen=True, slots=True)
class RiteGranted:
    """A skill was granted: a first grant and an evolution alike are a Rite."""

    skill_id: str
    name: str
    motif: str


@dataclass(frozen=True, slots=True)
class CellsShaped:
    """A player's ``shape`` effect wrote at least one cell of ``damage_type`` on ``floor``. Counted.

    ``damage_type`` is the plain contract string. The cells, the ticks and the
    actor are never kept: the record holds no player actor id.
    """

    floor: int
    damage_type: str


@dataclass(frozen=True, slots=True)
class WeightedKill:
    """A player killed a non-player body on ``floor`` with ``verb``, by ``overkill``. Counted (RFC 0013 A3).

    ``overkill`` is the raw figure; :func:`apply` caps it at
    ``KILL_OVERKILL_CAP``. ``damage_type`` is the plain contract string, or
    ``None`` for an untyped blow. Neither body is kept: the record holds no
    player actor id.
    """

    floor: int
    verb: Verb
    damage_type: str | None
    overkill: float


Fact = VerbUsed | PersonaKilled | BravestBested | RiteGranted | CellsShaped | WeightedKill


@dataclass(frozen=True, slots=True)
class RecordTotals:
    """What the floors add up to. ``cleared`` means "cleared at descent time"; see :func:`aggregate`."""

    verbs: dict[str, int]
    strike: int
    social: int
    breaks: dict[str, int]
    entered: tuple[int, ...]
    cleared: tuple[int, ...]
    deepest: int | None


@dataclass(frozen=True, slots=True)
class PreviousRun:
    """The run that turned the wheel to a rotation, as that rotation reads it.

    RFC 0010 D-MEMORY. Returned
    faithfully by ``floors.turn.previous_run``, an empty record included; the
    rule that an empty record has nothing to say lives here, in ``has_facts``.
    """

    run_id: str
    deepest_floor: int
    record: RunRecord

    @property
    def has_facts(self) -> bool:
        """Whether the record holds a floor entered, a Rite or a bravest. The ``deepest_floor`` column is no fact."""
        return bool(self.record["floors"] or self.record["rites"] or self.record["bravest"])

    def touched(self, floor: int) -> bool:
        """Whether a fact touched ``floor``: the record has an entry for it (RFC 0010 A3).

        A verb, a kill and a bravest each make the entry; a Rite makes none. A
        floor the run never reached has nothing to say, and gets no name.
        """
        return str(floor) in self.record["floors"]

    @property
    def deepest(self) -> int:
        """The deeper of the column and the deepest floor the record entered (``run_summary``'s rule)."""
        return deepest_floor(self.record, self.deepest_floor)


def empty_record() -> RunRecord:
    return RunRecord(v=RECORD_VERSION, floors={}, rites={}, bravest={})


def deepest_floor(record: RunRecord, stored_floor: int) -> int:
    """Return the deeper of the stored run column and the record's entered floors."""
    return max(stored_floor, aggregate(record).deepest or 0)


def load(raw: Mapping[str, object]) -> RunRecord:
    """A stored record as a fresh, typed copy; an empty stored value is an empty record.

    Validated rather than cast, so a row this version cannot read fails loudly
    in the fold's own best-effort wrapper instead of folding into garbage, and
    a copy, so a fold never mutates what the row it read holds.
    """
    if not raw:
        return empty_record()
    return _RECORD_ADAPTER.validate_python(raw)


def event_facts(event: Event) -> list[Fact]:
    """What one event adds to the record: a verb on its floor, and a besting if it talked a bravest down.

    Only a player's events count: an enemy's verbs would swamp the strike and
    social split. Every social break the game stamped is counted, because the
    game stamps the event that moved the break, not every event on a broken
    body. ``BravestBested.name`` is left for the service to fill from the floor
    document.
    """
    if not event.actor.startswith(social.PLAYER_ACTOR_PREFIX):
        return []
    floor = event.ctx.floor
    state = event.ctx.social_break
    facts: list[Fact] = [VerbUsed(floor=floor, verb=event.verb, break_state=state)]
    event_id = social.miniboss_event_id_from_actor(event.target)
    if event_id is not None and state is not None and social.social_bests_miniboss(event):
        facts.append(BravestBested(floor=floor, event_id=event_id, name=None, path=state.value))
    return facts


def death_facts(death: DeathPayload) -> list[Fact]:
    """What one death adds: a persona killed, or a bravest bested by ``PATH_KILL``; any other body adds nothing.

    A player's own death is not a fact of the record -- the run's close carries
    it. Names are left for :func:`resolve_names`. What the death weighs as a
    player's kill is :func:`kill_facts`', folded under a claim of its own.
    """
    persona_id = social.persona_id_from_actor(death.actor)
    if persona_id is not None:
        return [
            PersonaKilled(
                floor=death.floor,
                persona_id=persona_id,
                name=None,
                killer=killer_label(death.killer),
                killer_persona_id=social.persona_id_from_actor(death.killer),
            )
        ]
    event_id = social.miniboss_event_id_from_actor(death.actor)
    if event_id is not None:
        return [BravestBested(floor=death.floor, event_id=event_id, name=None, path=PATH_KILL)]
    return []


def shaped_facts(shaped: WorldShapedPayload) -> list[Fact]:
    """What one ``world_shaped`` frame adds: one shaping of its type on its floor, or nothing.

    Only a player's shaping counts, as only a player's verbs do, and only one
    that wrote a cell: ``cell_count`` 0 is a failed roll or a full cap.
    """
    if not shaped.actor.startswith(social.PLAYER_ACTOR_PREFIX) or shaped.cell_count <= 0:
        return []
    return [CellsShaped(floor=shaped.floor, damage_type=shaped.damage_type.value)]


def shaped_counts(record: RunRecord) -> dict[int, dict[str, int]]:
    """What the run shaped, as a fresh copy: ascending by integer floor, each floor's types by name.

    ``{}`` when nothing was shaped. The one reader of ``shaped`` (A9 reads it
    through ``PreviousRun.record``), so no caller orders string floor keys itself.
    """
    stored = record.get("shaped", {})
    return {
        floor: {name: stored[str(floor)][name] for name in sorted(stored[str(floor)])}
        for floor in sorted(int(key) for key in stored)
    }


def kill_facts(death: DeathPayload) -> list[Fact]:
    """What one death weighs as a kill: one ``WeightedKill`` when a player killed a non-player, else nothing.

    RFC 0013 A3 (D-KILLS). Only a player's kills count: an enemy's, an NPC's or
    a follower's (an ``npc:`` body) and a hazard's (``hazard:<type>``, which
    ``killer_label`` calls an enemy) add nothing, and a player's death -- even
    at another player's hand -- is the run's close, not a kill. A death from a
    game that predates RFC 0013 carries no ``overkill`` or ``verb`` and is no
    figure.
    """
    if killer_label(death.killer) != KILLER_PLAYER or death.actor.startswith(social.PLAYER_ACTOR_PREFIX):
        return []
    if death.overkill is None or death.verb is None:
        return []
    damage_type = None if death.damage_type is None else death.damage_type.value
    return [WeightedKill(floor=death.floor, verb=death.verb, damage_type=damage_type, overkill=death.overkill)]


def weighted_kills(record: RunRecord) -> dict[int, WeightedKillsEntry]:
    """What the run's player killed, as a fresh copy: ascending by integer floor, verbs and types by name.

    ``{}`` when nothing was killed. The one reader of ``weighted_kills``, so no
    caller orders string floor keys itself.
    """
    stored = record.get(WEIGHTED_KILLS_KEY, {})
    return {
        floor: WeightedKillsEntry(
            verbs={name: entry["verbs"][name] for name in sorted(entry["verbs"])},
            types={name: entry["types"][name] for name in sorted(entry["types"])},
        )
        for floor, entry in sorted(((int(key), value) for key, value in stored.items()), key=lambda item: item[0])
    }


def killer_label(killer: str) -> str:
    """A killer as the record may name it: never an actor id. Anything unrecognised is an enemy."""
    if killer.startswith(social.PLAYER_ACTOR_PREFIX):
        return KILLER_PLAYER
    if killer.startswith(social.NPC_ACTOR_PREFIX):
        return KILLER_NPC
    return KILLER_ENEMY


def name_floor(fact: Fact) -> int | None:
    """The floor whose document can name something in ``fact``, or ``None`` if it needs no name."""
    if isinstance(fact, BravestBested) and fact.name is None:
        return fact.floor
    if isinstance(fact, PersonaKilled) and (fact.name is None or fact.killer_persona_id is not None):
        return fact.floor
    return None


def resolve_names(fact: Fact, floor: Floor | None) -> Fact:
    """``fact`` with every name ``floor`` can supply filled in; unchanged when it supplies none."""
    if floor is None:
        return fact
    if isinstance(fact, BravestBested) and fact.name is None:
        event = floor.event(fact.event_id)
        return fact if event is None or event.name is None else replace(fact, name=event.name)
    if isinstance(fact, PersonaKilled):
        persona = floor.persona(fact.persona_id)
        killer = None if fact.killer_persona_id is None else floor.persona(fact.killer_persona_id)
        return replace(
            fact,
            name=fact.name if fact.name is not None or persona is None else persona.name,
            killer=fact.killer if killer is None else killer.name,
        )
    return fact


def apply(record: RunRecord, fact: Fact) -> None:
    """Fold one fact into ``record`` in place."""
    if isinstance(fact, VerbUsed):
        _apply_verb(record, fact)
    elif isinstance(fact, PersonaKilled):
        _apply_kill(record, fact)
    elif isinstance(fact, BravestBested):
        _apply_bravest(record, fact)
    elif isinstance(fact, RiteGranted):
        _apply_rite(record, fact)
    elif isinstance(fact, CellsShaped):
        _apply_shaped(record, fact)
    elif isinstance(fact, WeightedKill):
        _apply_weighted_kill(record, fact)
    else:
        assert_never(fact)


def aggregate(record: RunRecord) -> RecordTotals:
    """Totals across the floors, and which floors were entered and cleared.

    Cleared is derived, never stored: every entered floor strictly shallower
    than the deepest entered one. The stairs down refuse until a floor is
    cleared (``game/floors/stairs.gd``), so entering a deeper floor means the
    shallower one was cleared *at descent time* -- D-ASCENT refills a floor once
    it is left. It can undercount: the deepest floor, or one cleared and never
    descended from, never counts. The split is ``strike`` against the sum over
    ``SOCIAL_VERBS``; every other verb counts under ``verbs`` and in neither half.
    """
    verbs: Counter[str] = Counter()
    breaks: Counter[str] = Counter()
    for entry in record["floors"].values():
        verbs.update(entry["verbs"])
        breaks.update(entry["breaks"])
    entered = tuple(sorted(int(floor) for floor in record["floors"]))
    deepest = entered[-1] if entered else None
    return RecordTotals(
        verbs=dict(sorted(verbs.items())),
        strike=verbs[Verb.STRIKE.value],
        social=sum(verbs[verb.value] for verb in SOCIAL_VERBS),
        breaks=dict(sorted(breaks.items())),
        entered=entered,
        cleared=tuple(floor for floor in entered if deepest is not None and floor < deepest),
        deepest=deepest,
    )


def merge_actors(existing: Iterable[str], incoming: Iterable[str]) -> list[str]:
    """The sorted, unique union of two body lists, capped at ``MAX_RUN_ACTORS`` smallest ids."""
    return sorted({*existing, *incoming})[:MAX_RUN_ACTORS]


def _apply_verb(record: RunRecord, fact: VerbUsed) -> None:
    entry = _floor_entry(record, fact.floor)
    if entry is None:
        return
    _bump(entry["verbs"], fact.verb.value)
    if fact.break_state is not None:
        _bump(entry["breaks"], fact.break_state.value)


def _apply_kill(record: RunRecord, fact: PersonaKilled) -> None:
    entry = _floor_entry(record, fact.floor)
    if entry is None:
        return
    persona_id = _clip_id(fact.persona_id)
    name = _clip_optional_name(fact.name, PERSONA_NAME_MAX_LEN)
    killer = _clip_name(fact.killer, PERSONA_NAME_MAX_LEN)
    existing = entry["killed"].get(persona_id)
    if existing is None:
        entry["killed"][persona_id] = KilledEntry(name=name, killers=[killer])
    else:
        existing["name"] = _smaller(existing["name"], name)
        existing["killers"] = sorted({*existing["killers"], killer})[:MAX_KILLERS]
    _trim(entry["killed"], MAX_KILLED_PER_FLOOR)
    _trim_kills_across_floors(record)


def _apply_bravest(record: RunRecord, fact: BravestBested) -> None:
    # A bravest stood on a floor, so the floor was entered, whatever the bravest's own cap keeps.
    _floor_entry(record, fact.floor)
    event_id = _clip_id(fact.event_id)
    name = _clip_optional_name(fact.name, PERSONA_NAME_MAX_LEN)
    existing = record["bravest"].get(event_id)
    if existing is None:
        record["bravest"][event_id] = BravestEntry(floor=fact.floor, name=name, paths=[fact.path])
        _trim(record["bravest"], MAX_BRAVEST)
        return
    existing["floor"] = min(existing["floor"], fact.floor)
    existing["name"] = _smaller(existing["name"], name)
    existing["paths"] = sorted({*existing["paths"], fact.path})


def _apply_rite(record: RunRecord, fact: RiteGranted) -> None:
    skill_id = _clip_id(fact.skill_id)
    name = _clip_name(fact.name, SKILL_NAME_MAX_LEN)
    motif = _clip_id(fact.motif)
    existing = record["rites"].get(skill_id)
    if existing is None:
        record["rites"][skill_id] = RiteEntry(name=name, motif=motif)
        _trim(record["rites"], MAX_RITES)
        return
    existing["name"] = min(existing["name"], name)
    existing["motif"] = min(existing["motif"], motif)


def _apply_shaped(record: RunRecord, fact: CellsShaped) -> None:
    """Count one shaping, saturating at ``MAX_SHAPED_COUNT``; keep the ``MAX_SHAPED_FLOORS`` shallowest floors.

    Never a ``floors`` entry: a shaping is not a floor entered.
    """
    shaped = record.setdefault("shaped", {})
    counts = shaped.setdefault(str(fact.floor), {})
    counts[fact.damage_type] = min(counts.get(fact.damage_type, 0) + 1, MAX_SHAPED_COUNT)
    _trim_floor_keys(shaped, MAX_SHAPED_FLOORS)


def _apply_weighted_kill(record: RunRecord, fact: WeightedKill) -> None:
    """Add one kill's capped weight under its verb and type; keep the ``MAX_KILL_FLOORS`` shallowest floors.

    Never a ``floors`` entry: a kill is not a floor entered. The guards come in
    this order on purpose: ``not overkill > 0`` turns away ``nan`` (for which
    every comparison is false), zero, negatives and ``-inf`` before ``round``
    could raise on ``nan``; ``+inf`` is capped to ``KILL_OVERKILL_CAP``; and a
    positive figure too small to reach one milli-unit leaves no empty key.
    """
    overkill = fact.overkill
    if not overkill > 0:
        return
    milli = round(min(overkill, KILL_OVERKILL_CAP) * KILL_WEIGHT_SCALE)
    if milli == 0:
        return
    kills = record.setdefault(WEIGHTED_KILLS_KEY, {})
    entry = kills.setdefault(str(fact.floor), WeightedKillsEntry(verbs={}, types={}))
    _add_weight(entry["verbs"], fact.verb.value, milli)
    if fact.damage_type is not None:
        _add_weight(entry["types"], fact.damage_type, milli)
    _trim_floor_keys(kills, MAX_KILL_FLOORS)


def _add_weight(weights: dict[str, float], key: str, milli: int) -> None:
    """Add ``milli`` milli-units to ``weights[key]`` exactly, saturating at ``MAX_KILL_WEIGHT``."""
    total = round(weights.get(key, 0.0) * KILL_WEIGHT_SCALE) + milli
    weights[key] = min(total, round(MAX_KILL_WEIGHT * KILL_WEIGHT_SCALE)) / KILL_WEIGHT_SCALE


def _floor_entry(record: RunRecord, floor: int) -> FloorEntry | None:
    """``floor``'s entry, created on first touch; ``None`` when the floor cap has no room for it."""
    floors = record["floors"]
    key = str(floor)
    if key not in floors:
        floors[key] = FloorEntry(verbs={}, breaks={}, killed={})
        _trim_floor_keys(floors, MAX_FLOORS)
    return floors.get(key)


def _trim_kills_across_floors(record: RunRecord) -> None:
    """Keep the ``MAX_KILLED_TOTAL`` smallest ``(floor, persona_id)`` kills across every floor."""
    kills = sorted(
        (int(floor), persona_id) for floor, entry in record["floors"].items() for persona_id in entry["killed"]
    )
    for floor, persona_id in kills[MAX_KILLED_TOTAL:]:
        del record["floors"][str(floor)]["killed"][persona_id]


def _trim[V](entries: dict[str, V], limit: int) -> None:
    """Drop the largest keys until ``limit`` remain: the N smallest, whatever the arrival order."""
    while len(entries) > limit:
        del entries[max(entries)]


def _trim_floor_keys[V](entries: dict[str, V], limit: int) -> None:
    """``_trim`` for floor-number keys: drop the numerically deepest floors until ``limit`` remain."""
    while len(entries) > limit:
        del entries[max(entries, key=int)]


def _bump(counts: dict[str, int], key: str) -> None:
    counts[key] = counts.get(key, 0) + 1


def _smaller(current: str | None, incoming: str | None) -> str | None:
    """Two names for one key settle on the smaller, so the fold does not depend on which arrived first."""
    if current is None:
        return incoming
    if incoming is None:
        return current
    return min(current, incoming)


def _clip_name(text: str, limit: int) -> str:
    return " ".join(text.split())[:limit]


def _clip_optional_name(text: str | None, limit: int) -> str | None:
    return None if text is None else _clip_name(text, limit)


def _clip_id(text: str) -> str:
    return text[:ID_MAX_LEN]
