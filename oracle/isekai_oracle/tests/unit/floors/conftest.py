"""Shared fixtures for the floor-generation unit tests.

``_build`` and its seed/world live here rather than in one test module because
more than one module now asserts over whole assembled documents, and two
private copies of the same builder would let the two modules quietly disagree
about which floor they were describing.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract.floor import Floor, Persona
from isekai_oracle.floors.document import build_floor_document
from isekai_oracle.floors.persona_source import RecordedPersonaSource

SEED = 20260905
WORLD = "world-1"


@pytest.fixture
def source() -> RecordedPersonaSource:
    return RecordedPersonaSource()


def _build(floor: int, source: RecordedPersonaSource, seed: int = SEED, rotation: int = 0) -> Floor:
    return build_floor_document(WORLD, floor, seed, source, rotation)


def _persona(persona_id: str, *, name: str = "Filler") -> Persona:
    return Persona(
        id=persona_id,
        name=name,
        room="room-a",
        archetype="lamplighter",
        text="filler",
        rumors=[],
        disposition=0.0,
        will_max=1,
        hp_max=1,
    )
