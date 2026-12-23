"""Shared fixtures for the floor-generation unit tests.

``_build`` and its seed/world live here rather than in one test module because
more than one module now asserts over whole assembled documents, and two
private copies of the same builder would let the two modules quietly disagree
about which floor they were describing. ``_build_remembered`` is its sibling for
a rotation that reads the previous run's record.
"""

from __future__ import annotations

from typing import cast

import pytest

from isekai_oracle.contract.common import FloorEventKind
from isekai_oracle.contract.floor import Floor, Persona
from isekai_oracle.domain import run_record
from isekai_oracle.floors import document, personas
from isekai_oracle.floors.lost import StoredLost
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.floors.rotation_moves import NO_MOVES, FloorMoves
from isekai_oracle.tests.helpers.persona_allotment import fixed_persona_count

SEED = 20260905
WORLD = "world-1"
SEED_CORPUS = (20260905, 1, 424242, 99991, 7)
FLOOR_CORPUS = tuple(range(31))


@pytest.fixture
def source() -> RecordedPersonaSource:
    return RecordedPersonaSource()


def _build(
    floor: int,
    source: RecordedPersonaSource,
    seed: int = SEED,
    rotation: int = 0,
    **gates: bool,
) -> Floor:
    """``gates`` are the producer gates by keyword, ``stat_blocks`` and ``floor_points``, each off when left out."""
    stat_blocks = gates.pop("stat_blocks", False)
    floor_points = gates.pop("floor_points", False)
    assert not gates, f"unknown gates {sorted(gates)}"
    return document.build_floor_document(
        WORLD, floor, seed, source, rotation, stat_blocks=stat_blocks, floor_points=floor_points
    )


def _build_remembered(
    floor: int,
    source: RecordedPersonaSource,
    previous: run_record.PreviousRun | None,
    **options: object,
) -> Floor:
    seed = cast(int, options.pop("seed", SEED))
    rotation = cast(int, options.pop("rotation", 1))
    stat_blocks = cast(bool, options.pop("stat_blocks", False))
    moves = cast(FloorMoves, options.pop("moves", NO_MOVES))
    lost = cast(StoredLost | None, options.pop("lost", None))
    floor_points = cast(bool, options.pop("floor_points", False))
    context = personas.MintContext(floor, seed, rotation, stat_blocks, lost, floor_points=floor_points)
    return document.build_remembered_floor_document(context, WORLD, source, previous, moves=moves)


@pytest.fixture
def two_personas_per_floor(monkeypatch: pytest.MonkeyPatch) -> None:
    """Force two personas on every floor, for tests that need a persona to exist (#1045)."""
    fixed_persona_count(monkeypatch, 2)


def _first_seed_with_a_miniboss(floor: int, source: RecordedPersonaSource) -> int:
    """The roll is probabilistic, so sweep seeds the way the events-module reachability test does."""
    for seed in range(40):
        if any(event.kind is FloorEventKind.MINIBOSS for event in _build(floor, source, seed=seed).events):
            return seed
    pytest.fail(f"no seed in range(40) rolled a miniboss on floor {floor}")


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
