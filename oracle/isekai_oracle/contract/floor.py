"""The Floor document the oracle generates and Godot instantiates (D-FLOOR)."""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import AfterValidator, Field, field_validator, model_validator
from pydantic_core import PydanticCustomError

from isekai_oracle.contract.common import (
    WORLD_INTENSITY_MIN,
    WORLD_SCALE_MAX,
    WORLD_SCALE_MIN,
    ActorKind,
    ContractModel,
    DamageType,
    FloorEventKind,
    NonEmptyStr,
    RoomKind,
)
from isekai_oracle.contract.rumor import Rumor

PERSONA_NAME_MAX_LEN = 40
PERSONA_TEXT_MAX_LEN = 400
EDGE_LEN = 2
RESPAWN_AFTER_TICKS_FIELD = "respawn_after_ticks"
BLOW_TYPE_FIELD = "blow_type"
POOL_ON_DEFEAT_FIELD = "pool_on_defeat"

ATTRIBUTE_SCALE_MIN = 0
ATTRIBUTE_SCALE_MAX = 100
"""A body's attribute scale, inclusive at both ends (RFC 0012 S2). Also written in
``floor.json``'s ``attribute_score`` and ``contract_floor_checks.gd``; the unit
test ties the schema to these, and the drift matrix ties the game to the schema."""
ATTRIBUTE_NEUTRAL = 50
"""The attribute of a body the oracle names nothing about: the scale's midpoint.

A generated hostile's block centres on it (``floors.curves.ATTRIBUTE_BASE``), the
balance sim's neutral body is it (``balance.stats.NEUTRAL_ATTRIBUTE_VALUE``), the
game reads it for a body with no attribute (``ActorAttributes.NEUTRAL``), and an
untrained player reports it (``domain.vitals.attribute_on_neutral_scale``)."""
RESIST_MIN = -1.0
RESIST_MAX = 1.0
"""A body's resistance range per damage type, closed (RFC 0012 S2): -1 is a full
weakness, 1 full resistance, and damage is multiplied by ``1 - resist``. Written
in the same three places as the attribute scale."""
ATTRIBUTE_OUTSIDE_SCALE = "attribute_outside_scale"
"""The pydantic error type an attribute off the scale raises, distinct from a resist's."""
RESIST_OUTSIDE_RANGE = "resist_outside_range"
"""The pydantic error type a resist out of range raises, distinct from an attribute's."""
AMBIENT_INTENSITY_OUTSIDE_SCALE = "ambient_intensity_outside_scale"
"""The pydantic error type an ambient intensity off the 1..100 world scale raises (RFC 0012 proposal).

Raised in this module only, as ``ATTRIBUTE_OUTSIDE_SCALE`` is: a Skill cannot
carry a floor, so the skill validator has nothing to map.
"""
RESILIENCE_OUTSIDE_SCALE = "resilience_outside_scale"
"""The pydantic error type a resilience off the 0..100 world scale raises, distinct from an ambient's."""
DEFEAT_SHARE_MIN = 0.0
DEFEAT_SHARE_MAX = 1.0
"""A defeat share's closed range (RFC 0015 S2): 0 is a legal share, 1 is the whole pool."""
DEFEAT_SHARE_OUTSIDE_RANGE = "defeat_share_outside_range"
"""The pydantic error type a defeat share off its 0..1 range raises, distinct from the scale codes.

Raised in this module only, as ``AMBIENT_INTENSITY_OUTSIDE_SCALE`` is: a Skill
cannot carry a floor, so the skill validator has nothing to map.
"""
SPAWN_POINT_FIELDS = ("encounter", "rank", "spends", "speed", "name")
"""What only a hostile spawn may carry (RFC 0021 S1), each optional and never null."""
POINT_TOTAL_FIELD = "point_total"
POINT_TOTAL_MISMATCH = "point_total_mismatch"
"""The pydantic error type a ``point_total`` that is not the ranked spawns' sum raises (RFC 0021 S1).

Raised in this module only, as ``AMBIENT_INTENSITY_OUTSIDE_SCALE`` is. JSON
Schema cannot compute the sum, so no fixture carries this one.
"""

Edge = Annotated[list[NonEmptyStr], Field(min_length=EDGE_LEN, max_length=EDGE_LEN)]


def _within_attribute_scale(value: int) -> int:
    """Inclusive at both ends; written as a negated range, the way ``_within_resist_range`` is."""
    if not (ATTRIBUTE_SCALE_MIN <= value <= ATTRIBUTE_SCALE_MAX):
        msg = "attribute {value} is outside the {minimum}..{maximum} scale"
        raise PydanticCustomError(
            ATTRIBUTE_OUTSIDE_SCALE,
            msg,
            {"value": value, "minimum": ATTRIBUTE_SCALE_MIN, "maximum": ATTRIBUTE_SCALE_MAX},
        )
    return value


def _within_resist_range(value: float) -> float:
    """Written as a negated range so NaN, which no comparison holds for, is refused."""
    if not (RESIST_MIN <= value <= RESIST_MAX):
        msg = "resist {value} is outside the closed {minimum}..{maximum} range"
        raise PydanticCustomError(
            RESIST_OUTSIDE_RANGE, msg, {"value": value, "minimum": RESIST_MIN, "maximum": RESIST_MAX}
        )
    return value


def _within_ambient_scale(value: int) -> int:
    """Inclusive at both ends of the 1..100 world scale; 0 would be a second way to say absent."""
    if not (WORLD_INTENSITY_MIN <= value <= WORLD_SCALE_MAX):
        msg = "ambient intensity {value} is outside the {minimum}..{maximum} world scale"
        raise PydanticCustomError(
            AMBIENT_INTENSITY_OUTSIDE_SCALE,
            msg,
            {"value": value, "minimum": WORLD_INTENSITY_MIN, "maximum": WORLD_SCALE_MAX},
        )
    return value


def _within_resilience_scale(value: int) -> int:
    """Inclusive at both ends of the 0..100 world scale; 0 is legal."""
    if not (WORLD_SCALE_MIN <= value <= WORLD_SCALE_MAX):
        msg = "resilience {value} is outside the {minimum}..{maximum} world scale"
        raise PydanticCustomError(
            RESILIENCE_OUTSIDE_SCALE,
            msg,
            {"value": value, "minimum": WORLD_SCALE_MIN, "maximum": WORLD_SCALE_MAX},
        )
    return value


def _within_defeat_share(value: float) -> float:
    """Inclusive at both ends of 0..1; written as a negated range so NaN is refused."""
    if not (DEFEAT_SHARE_MIN <= value <= DEFEAT_SHARE_MAX):
        msg = "defeat share {value} is outside the closed {minimum}..{maximum} range"
        raise PydanticCustomError(
            DEFEAT_SHARE_OUTSIDE_RANGE,
            msg,
            {"value": value, "minimum": DEFEAT_SHARE_MIN, "maximum": DEFEAT_SHARE_MAX},
        )
    return value


AttributeScore = Annotated[int, AfterValidator(_within_attribute_scale)]
ResistValue = Annotated[float, AfterValidator(_within_resist_range)]
AmbientIntensity = Annotated[int, Field(strict=True), AfterValidator(_within_ambient_scale)]
"""Strict, because the oracle writes it and the schema refuses a bool or a numeric string."""
Resilience = Annotated[int, Field(strict=True), AfterValidator(_within_resilience_scale)]
"""Strict for the same reason as ``AmbientIntensity``."""
DefeatShare = Annotated[float, Field(strict=True), AfterValidator(_within_defeat_share)]
"""Strict, so a bool or a numeric string is refused as the schema refuses it; an int 0 or 1 is a float share."""


class AttributeBlock(ContractModel):
    """The six attributes a spawn, persona or boss carries so a gap has another side (RFC 0012 S2, D-GAP).

    All six together, for ``link_growth.Attributes``'s reason: a block naming
    only some could not be told apart from one reporting the rest as zero.
    Absolute whole numbers on the 0..100 scale, not bonuses over a base.
    """

    dex: AttributeScore
    str: AttributeScore
    wis: AttributeScore
    cha: AttributeScore
    con: AttributeScore
    lck: AttributeScore


Resist = dict[DamageType, ResistValue]
"""A body's signed resistance per damage type (D-TYPE); a type left out is 0, and ``{}`` means the same as absent."""


class Ambient(ContractModel):
    """A floor's standing type and intensity (RFC 0012 proposal).

    Both keys together: a partial, an empty or an over-full object is refused.
    ``damage_type`` is one of the closed five, reserved ``dark`` and ``light``
    included, as a ``resist`` key is; ``intensity`` is a whole number on the
    1..100 world scale. Nothing generates it yet.
    """

    damage_type: DamageType
    intensity: AmbientIntensity


class PoolOnDefeat(ContractModel):
    """A floor's defeat shares (RFC 0015 S2, proposal D-DEFEATPAY).

    Both keys together: a partial, an empty or an extra-keyed object is refused,
    and each share is a number on the closed 0..1 range. The oracle's
    ``floors/curves.pool_on_defeat`` generates it; nothing in this contract
    applies it, and the game reads it in B2.
    """

    body: DefeatShare
    mana: DefeatShare


def _reject_null_stat_block(value: object) -> object:
    """The schema has no null branch for either; ``Vitals.calm_bonus``'s reason, and its fix."""
    if value is None:
        msg = "attributes and resist must be omitted, not null: absent means neutral and no resistance"
        raise ValueError(msg)
    return value


class Room(ContractModel):
    id: NonEmptyStr
    kind: RoomKind
    depth: Annotated[int, Field(ge=0)]
    w: Annotated[int, Field(ge=1)]
    h: Annotated[int, Field(ge=1)]


PersonaName = Annotated[str, Field(min_length=1, max_length=PERSONA_NAME_MAX_LEN)]

Rank = Literal["grunt", "heavy", "rare", "unique"]
"""What a hostile spawn's bodies are worth (RFC 0021 S1); absent means unranked, as before."""
RANK_POINTS: dict[Rank, int] = {"grunt": 1, "heavy": 2, "rare": 3, "unique": 3}
"""Each rank's points, which are also how many ``spends`` it may list. Written in
``floor.json`` and ``contract_floor_checks.gd`` too; a test on each side ties
its copy to the schema's."""
Spend = Literal["might", "speed", "guard", "big_blow"]
"""What one point buys (RFC 0021 S1)."""
SPEND_CAPS: dict[Spend, int] = {"speed": 2, "big_blow": 1}
"""How often one body may buy a spend; one with no entry is bounded by its rank's points alone.
Written in the same three places as ``RANK_POINTS``."""
SpawnSpeed = Annotated[float, Field(strict=True, gt=0, allow_inf_nan=False)]
"""Strict for ``DefeatShare``'s reason; the schema cannot say finite, so only the readers do."""


class Spawn(ContractModel):
    room: NonEmptyStr
    actor_kind: ActorKind
    archetype: NonEmptyStr
    telegraph_tier: Annotated[int, Field(ge=0)]
    count: Annotated[int, Field(ge=1)]
    persona_id: NonEmptyStr | None
    hp_max: Annotated[int, Field(ge=0)]
    strike_power: Annotated[int, Field(ge=0)]
    attributes: AttributeBlock | None = None
    """The six attributes this body carries (RFC 0012 S2); absent means none, exactly as before."""
    resist: Resist | None = None
    """This body's signed resistance per damage type (RFC 0012 S2); absent means none in any type."""

    blow_type: DamageType | None = None
    """The type this spawn's blows carry (RFC 0014 S2, D-BLOWTYPE proposal); absent means untyped, as before."""
    encounter: NonEmptyStr | None = None
    """The encounter this entry belongs to (RFC 0021 S1), present exactly when ``rank`` is."""
    rank: Rank | None = None
    """What each body is worth (RFC 0021 S1), present exactly when ``encounter`` is."""
    spends: list[Spend] | None = None
    """What the rank's points bought (RFC 0021 S1); ``[]`` and a partial list are legal and kept as sent."""
    speed: SpawnSpeed | None = None
    """How fast this body acts (RFC 0021 S1), ranked or not, and never checked against ``spends``."""
    name: PersonaName | None = None
    """A unique's own name (RFC 0021 S1). ``floors.encounters`` writes all five under ``ISEKAI_FLOOR_POINTS``
    (A1, default off); the game applies ``rank`` and ``speed`` and keeps the rest on the body (B1)."""

    @field_validator("attributes", "resist", mode="before")
    @classmethod
    def _stat_block_is_absent_not_null(cls, value: object) -> object:
        return _reject_null_stat_block(value)

    @field_validator(BLOW_TYPE_FIELD, mode="before")
    @classmethod
    def _blow_type_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; omitted is the only untyped form."""
        if value is None:
            msg = f"{BLOW_TYPE_FIELD} must be omitted, not null: absent means an untyped blow"
            raise ValueError(msg)
        return value

    @field_validator(*SPAWN_POINT_FIELDS, mode="before")
    @classmethod
    def _point_field_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch for any of the five; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "encounter, rank, spends, speed and name must be omitted, not null: absent means as before"
            raise ValueError(msg)
        return value

    @model_validator(mode="after")
    def _point_fields_ride_a_hostile(self) -> Spawn:
        if self.actor_kind is ActorKind.HOSTILE:
            return self
        carried = [field for field in SPAWN_POINT_FIELDS if getattr(self, field) is not None]
        if carried:
            msg = f"{', '.join(carried)}: only a hostile spawn carries encounter, rank, spends, speed or name"
            raise ValueError(msg)
        return self

    @model_validator(mode="after")
    def _point_fields_agree(self) -> Spawn:
        """The rules between the fields: the pair, the name's rank, and what the rank's points pay for."""
        if (self.rank is None) != (self.encounter is None):
            msg = "rank and encounter appear together or not at all"
            raise ValueError(msg)
        if self.name is not None and self.rank != "unique":
            msg = "only a unique spawn carries a name"
            raise ValueError(msg)
        if self.spends is None:
            return self
        if self.rank is None:
            msg = "spends needs a rank, whose points pay for them"
            raise ValueError(msg)
        if len(self.spends) > RANK_POINTS[self.rank]:
            msg = f"{len(self.spends)} spends on a {self.rank}, worth {RANK_POINTS[self.rank]}"
            raise ValueError(msg)
        for spend, cap in SPEND_CAPS.items():
            if self.spends.count(spend) > cap:
                msg = f"{spend} is bought {self.spends.count(spend)} times, at most {cap}"
                raise ValueError(msg)
        return self


PersonaTextSource = Literal["recorded", "model"]
"""Where a persona's text came from (RFC 0010); absent means ``recorded``.

Named apart from ``floors.persona_source.PersonaSource``, the protocol that
produces that text, which this only labels.
"""

PersonaKind = Literal["adventurer", "lost"]
"""Who a persona is (RFC 0019 S1).

Absent means written before the field; the oracle generates ``lost`` (RFC 0019
A2) and ``adventurer`` (RFC 0019 A3, on base adventurers and kin), and the
game's wanderer roster reads ``kind`` (RFC 0019 B2). A persona that carries a
``kind`` is a wanderer: the oracle never backfills it.
"""


class Persona(ContractModel):
    id: NonEmptyStr
    """Minted by the oracle: ``persona:{floor}:{index}`` at rotation zero, and
    ``persona:r{rotation}:{floor}:{index}`` from rotation one on (RFC 0010)."""
    name: Annotated[str, Field(min_length=1, max_length=PERSONA_NAME_MAX_LEN)]
    room: NonEmptyStr
    archetype: NonEmptyStr
    text: Annotated[str, Field(min_length=1, max_length=PERSONA_TEXT_MAX_LEN)]
    rumors: list[NonEmptyStr]
    disposition: Annotated[float, Field(ge=-1, le=1)]
    will_max: Annotated[int, Field(ge=0)]
    hp_max: Annotated[int, Field(ge=0)]
    retired: bool | None = None
    """Killed and replaced (C4). Retired in place rather than dropped, so a rumor naming
    them still has someone to name -- and so the floor document a player already holds
    does not lose an entry out from under it."""
    lineage: PersonaName | None = None
    """The name of a persona who died on this floor in the previous rotation, whom this
    one is kin to (RFC 0010). Whether it names anyone in the record is checked
    against the record, not here."""
    source: PersonaTextSource | None = None
    """Where this persona's text came from; absent means written before the field,
    treated as ``recorded``."""
    kind: PersonaKind | None = None
    """Who this persona is (RFC 0019 S1): ``adventurer`` or ``lost``. Absent means written before
    the field, a static persona the oracle still backfills. A ``lost`` persona's record facts ride its
    existing ``rumors``; the oracle generates ``lost`` for the run that turned the wheel (RFC 0019 A2)
    and stamps ``adventurer`` on every base adventurer and kin persona it generates (RFC 0019 A3)."""
    attributes: AttributeBlock | None = None
    """The six attributes this persona carries (RFC 0012 S2). Her neutral spawn may
    carry its own; which governs is A2/B3's call, not the contract's."""
    resist: Resist | None = None
    """This persona's signed resistance per damage type (RFC 0012 S2)."""

    @field_validator("attributes", "resist", mode="before")
    @classmethod
    def _stat_block_is_absent_not_null(cls, value: object) -> object:
        return _reject_null_stat_block(value)

    @field_validator("lineage", "source", "kind", mode="before")
    @classmethod
    def _rotation_field_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch for any of them; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = (
                "lineage, source and kind must be omitted, not null: absent means no lineage, "
                "a recorded text, and no kind"
            )
            raise ValueError(msg)
        return value


class Boss(ContractModel):
    name: PersonaName | None = None
    """The boss's own name, a pure function of ``(seed, floor)`` (D-TAUNT, RFC 0008), so floor
    five can name the boss below before floor ten is generated. Optional, and never null: absent
    means a document written before the boss had one."""

    room: NonEmptyStr
    archetype: NonEmptyStr
    telegraph_tier: Annotated[int, Field(ge=0)]
    hp_max: Annotated[int, Field(ge=0)]
    will_max: Annotated[int, Field(ge=0)]
    attributes: AttributeBlock | None = None
    """The six attributes the boss carries (RFC 0012 S2)."""
    resist: Resist | None = None
    """The boss's signed resistance per damage type (RFC 0012 S2)."""

    @field_validator("attributes", "resist", mode="before")
    @classmethod
    def _stat_block_is_absent_not_null(cls, value: object) -> object:
        return _reject_null_stat_block(value)

    @field_validator("name", mode="before")
    @classmethod
    def _name_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "name must be omitted, not null: absent means a boss written before it had one"
            raise ValueError(msg)
        return value


class FloorEvent(ContractModel):
    """A non-combat opportunity or complication on a generated floor.

    ``name``, ``will_max`` and ``motif_id`` describe floor five's bravest
    (D-BRAVEST, RFC 0008) and ride only a ``miniboss`` event. Each is optional
    even there -- the generator fills none of them yet -- and never null, so a
    document written before the bravest had them keeps validating.
    """

    id: NonEmptyStr
    room: NonEmptyStr
    kind: FloorEventKind
    title: Annotated[str, Field(min_length=1, max_length=60)]
    text: Annotated[str, Field(min_length=1, max_length=280)]
    name: PersonaName | None = None
    """A miniboss's name, drawn from the shared persona name pool."""
    will_max: Annotated[int, Field(ge=0)] | None = None
    """A miniboss's will pool: the figure a social verb depletes to best it without a strike."""
    motif_id: NonEmptyStr | None = None
    """The shipped-catalogue motif a miniboss's rite is invented from when it is bested."""

    @field_validator("name", "will_max", "motif_id", mode="before")
    @classmethod
    def _miniboss_field_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch for any of the three; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "name, will_max and motif_id must be omitted, not null: absent means the miniboss has none"
            raise ValueError(msg)
        return value

    @model_validator(mode="after")
    def _miniboss_fields_ride_a_miniboss(self) -> FloorEvent:
        if self.kind is FloorEventKind.MINIBOSS:
            return self
        named = [field for field in ("name", "will_max", "motif_id") if getattr(self, field) is not None]
        if named:
            msg = f"{', '.join(named)}: only a miniboss event carries a name, a will_max or a motif_id"
            raise ValueError(msg)
        return self


__all__ = [
    "DEFEAT_SHARE_OUTSIDE_RANGE",
    "POINT_TOTAL_MISMATCH",
    "RANK_POINTS",
    "SPEND_CAPS",
    "Ambient",
    "AttributeBlock",
    "Boss",
    "Edge",
    "Floor",
    "FloorEvent",
    "Persona",
    "PoolOnDefeat",
    "Rank",
    "Room",
    "Rumor",
    "Spawn",
    "Spend",
]


class Floor(ContractModel):
    id: NonEmptyStr
    world: NonEmptyStr
    floor: Annotated[int, Field(ge=0)]
    seed: Annotated[int, Field(ge=0)]
    rotation: Annotated[int, Field(ge=0)] | None = None
    """Which turn of the wheel generated this floor (RFC 0010). ``None``, not
    ``0``, at rotation zero: the serializer drops only ``None``, so a rotation-zero floor
    dumps byte-identical to one written before the field existed."""
    name: PersonaName | None = None
    """The floor's own name, written by the world (RFC 0010)."""
    rooms: Annotated[list[Room], Field(min_length=1)]
    edges: list[Edge]
    spawns: list[Spawn]
    personas: list[Persona]
    rumors: list[Rumor]
    boss: Boss | None = None
    """Present only on a boss floor (D-CADENCE); elsewhere the descent ends at ``stairs_room``."""

    checkpoint: NonEmptyStr
    heal_on_kill: Annotated[float, Field(ge=0, le=1)]
    stairs_room: NonEmptyStr
    respawn_after_ticks: Annotated[int, Field(ge=0)] | None = None
    """Ticks a cleared floor waits before its hostiles stand again (D-ASCENT).

    Optional and never null (RFC 0019 S1): absent means the floor arms no left-floor timer, and no
    consumer may require it. A reader that finds it still honours it until RFC 0019 B1 removes the
    refill, and the oracle's writers keep emitting it until the writer stop (``contract/README.md``)."""
    events: list[FloorEvent] = Field(default_factory=list)
    ambient: Ambient | None = None
    """A standing type and intensity (RFC 0012 proposal); absent means none, exactly as before."""
    resilience: Resilience | None = None
    """One whole number on the 0..100 world scale (RFC 0012 proposal), not a per-type map. ``0`` is
    present, not absent: the serializer drops only ``None``, so a resilience of 0 survives a dump."""
    pool_on_defeat: PoolOnDefeat | None = None
    """The floor's defeat shares (RFC 0015 S2): absent means no refund, and ``0`` is a legal present share.
    The oracle's ``floors/curves.pool_on_defeat`` generates it; nothing in this
    contract applies it, and the game reads it in B2."""
    point_total: Annotated[int, Field(strict=True, ge=0)] | None = None
    """The points the ranked spawns sum to (RFC 0021 S1); absent means the floor states none, and ``0``
    is a present total. Strict for ``AmbientIntensity``'s reason. The oracle writes it under
    ``ISEKAI_FLOOR_POINTS`` (A1, default off), on every floor but a boss floor."""

    @field_validator("boss", mode="before")
    @classmethod
    def _boss_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "boss must be omitted, not null: absent means the floor ends at stairs_room instead"
            raise ValueError(msg)
        return value

    @field_validator("rotation", "name", mode="before")
    @classmethod
    def _rotation_field_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch for either; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "rotation and name must be omitted, not null: absent means rotation zero, and an unnamed floor"
            raise ValueError(msg)
        return value

    @field_validator(RESPAWN_AFTER_TICKS_FIELD, mode="before")
    @classmethod
    def _respawn_after_ticks_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = (
                f"{RESPAWN_AFTER_TICKS_FIELD} must be omitted, not null: "
                "absent means the floor arms no left-floor timer"
            )
            raise ValueError(msg)
        return value

    @field_validator("ambient", "resilience", POOL_ON_DEFEAT_FIELD, mode="before")
    @classmethod
    def _world_block_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch for any of them; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = (
                "ambient, resilience and pool_on_defeat must be omitted, not null: absent means the floor carries none"
            )
            raise ValueError(msg)
        return value

    @field_validator(POINT_TOTAL_FIELD, mode="before")
    @classmethod
    def _point_total_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = f"{POINT_TOTAL_FIELD} must be omitted, not null: absent means the floor states no total"
            raise ValueError(msg)
        return value

    @model_validator(mode="after")
    def _point_total_is_the_ranked_sum(self) -> Floor:
        """An unranked spawn counts nothing, and an absent total is not inferred."""
        if self.point_total is None:
            return self
        placed = sum(RANK_POINTS[spawn.rank] * spawn.count for spawn in self.spawns if spawn.rank is not None)
        if placed != self.point_total:
            msg = "point_total states {stated}, the ranked spawns sum to {placed}"
            raise PydanticCustomError(POINT_TOTAL_MISMATCH, msg, {"stated": self.point_total, "placed": placed})
        return self

    def persona(self, persona_id: str) -> Persona | None:
        """The persona named ``persona_id``, or ``None`` if this document has none by that id."""
        return next((persona for persona in self.personas if persona.id == persona_id), None)

    def event(self, event_id: str) -> FloorEvent | None:
        """The event named ``event_id``, or ``None`` if this document has none by that id."""
        return next((event for event in self.events if event.id == event_id), None)
