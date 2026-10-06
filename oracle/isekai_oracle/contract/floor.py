"""The Floor document the oracle generates and Godot instantiates (D-FLOOR)."""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import Field, field_validator, model_validator

from isekai_oracle.contract.common import (
    ActorKind,
    ContractModel,
    FloorEventKind,
    NonEmptyStr,
    RoomKind,
)
from isekai_oracle.contract.rumor import Rumor

PERSONA_NAME_MAX_LEN = 40
PERSONA_TEXT_MAX_LEN = 400
EDGE_LEN = 2
RESPAWN_AFTER_TICKS_FIELD = "respawn_after_ticks"

Edge = Annotated[list[NonEmptyStr], Field(min_length=EDGE_LEN, max_length=EDGE_LEN)]


class Room(ContractModel):
    id: NonEmptyStr
    kind: RoomKind
    depth: Annotated[int, Field(ge=0)]
    w: Annotated[int, Field(ge=1)]
    h: Annotated[int, Field(ge=1)]


class Spawn(ContractModel):
    room: NonEmptyStr
    actor_kind: ActorKind
    archetype: NonEmptyStr
    telegraph_tier: Annotated[int, Field(ge=0)]
    count: Annotated[int, Field(ge=1)]
    persona_id: NonEmptyStr | None
    hp_max: Annotated[int, Field(ge=0)]
    strike_power: Annotated[int, Field(ge=0)]


PersonaName = Annotated[str, Field(min_length=1, max_length=PERSONA_NAME_MAX_LEN)]

PersonaTextSource = Literal["recorded", "model"]
"""Where a persona's text came from (RFC 0010 (proposed)); absent means ``recorded``.

Named apart from ``floors.persona_source.PersonaSource``, the protocol that
produces that text, which this only labels.
"""


class Persona(ContractModel):
    id: NonEmptyStr
    """Minted by the oracle: ``persona:{floor}:{index}`` at rotation zero, and
    ``persona:r{rotation}:{floor}:{index}`` from rotation one on (RFC 0010 (proposed))."""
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
    one is kin to (RFC 0010 (proposed)). Whether it names anyone in the record is checked
    against the record, not here."""
    source: PersonaTextSource | None = None
    """Where this persona's text came from; absent means written before the field,
    treated as ``recorded``."""

    @field_validator("lineage", "source", mode="before")
    @classmethod
    def _rotation_field_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch for either; ``Vitals.calm_bonus``'s reason, and its fix."""
        if value is None:
            msg = "lineage and source must be omitted, not null: absent means no lineage, and a recorded text"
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


__all__ = ["Boss", "Edge", "Floor", "FloorEvent", "Persona", "Room", "Rumor", "Spawn"]


class Floor(ContractModel):
    id: NonEmptyStr
    world: NonEmptyStr
    floor: Annotated[int, Field(ge=0)]
    seed: Annotated[int, Field(ge=0)]
    rotation: Annotated[int, Field(ge=0)] | None = None
    """Which turn of the wheel generated this floor (RFC 0010 (proposed)). ``None``, not
    ``0``, at rotation zero: the serializer drops only ``None``, so a rotation-zero floor
    dumps byte-identical to one written before the field existed."""
    name: PersonaName | None = None
    """The floor's own name, written by the world (RFC 0010 (proposed))."""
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
    respawn_after_ticks: Annotated[int, Field(ge=0)]
    """Ticks a cleared floor waits before its hostiles stand again (D-ASCENT)."""
    events: list[FloorEvent] = Field(default_factory=list)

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

    def persona(self, persona_id: str) -> Persona | None:
        """The persona named ``persona_id``, or ``None`` if this document has none by that id."""
        return next((persona for persona in self.personas if persona.id == persona_id), None)

    def event(self, event_id: str) -> FloorEvent | None:
        """The event named ``event_id``, or ``None`` if this document has none by that id."""
        return next((event for event in self.events if event.id == event_id), None)
