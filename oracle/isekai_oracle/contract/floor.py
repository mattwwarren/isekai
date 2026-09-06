"""The Floor document the oracle generates and Godot instantiates (D-FLOOR)."""

from __future__ import annotations

from typing import Annotated

from pydantic import Field

from isekai_oracle.contract.common import ActorKind, ContractModel, NonEmptyStr, RoomKind, RumorAbout

PERSONA_NAME_MAX_LEN = 40
PERSONA_TEXT_MAX_LEN = 400
RUMOR_TEXT_MAX_LEN = 280
EDGE_LEN = 2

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


class Persona(ContractModel):
    id: NonEmptyStr
    name: Annotated[str, Field(min_length=1, max_length=PERSONA_NAME_MAX_LEN)]
    room: NonEmptyStr
    archetype: NonEmptyStr
    text: Annotated[str, Field(min_length=1, max_length=PERSONA_TEXT_MAX_LEN)]
    rumors: list[NonEmptyStr]
    disposition: Annotated[float, Field(ge=-1, le=1)]
    will_max: Annotated[int, Field(ge=0)]
    hp_max: Annotated[int, Field(ge=0)]


class Rumor(ContractModel):
    id: NonEmptyStr
    about: RumorAbout
    subject: NonEmptyStr
    text: Annotated[str, Field(min_length=1, max_length=RUMOR_TEXT_MAX_LEN)]


class Boss(ContractModel):
    room: NonEmptyStr
    archetype: NonEmptyStr
    telegraph_tier: Annotated[int, Field(ge=0)]
    hp_max: Annotated[int, Field(ge=0)]
    will_max: Annotated[int, Field(ge=0)]


class Floor(ContractModel):
    id: NonEmptyStr
    world: NonEmptyStr
    floor: Annotated[int, Field(ge=0)]
    seed: Annotated[int, Field(ge=0)]
    rooms: Annotated[list[Room], Field(min_length=1)]
    edges: list[Edge]
    spawns: list[Spawn]
    personas: list[Persona]
    rumors: list[Rumor]
    boss: Boss
    checkpoint: NonEmptyStr
