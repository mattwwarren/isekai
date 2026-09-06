"""A persona's disposition is keyed on the persona, not on the floor's stream.

Disposition is the one genuinely random per-persona field, so it is the one
that could have been drawn from ``generate_personas``'s shared ``rng``. Drawing
it there would shift every later draw on any floor with two or more personas,
rerolling personas a player may already have spoken to. These tests pin the
independence rather than the values.
"""

from __future__ import annotations

import pytest

from isekai_oracle.floors import curves, layout, rumors
from isekai_oracle.floors import personas as personas_module
from isekai_oracle.floors.persona_source import RecordedPersonaSource

SEED = 20260906
FLOOR = 7

WARDEN_DISPOSITION = -0.4
PILGRIM_DISPOSITION = 0.3
VARIANCE = 0.2


@pytest.mark.parametrize(
    ("archetype", "expected"),
    [("warden", WARDEN_DISPOSITION), ("hermit", 0.0), ("pilgrim", PILGRIM_DISPOSITION)],
)
def test_an_anchored_archetype_always_gets_its_documented_disposition(archetype: str, expected: float) -> None:
    assert personas_module.persona_disposition(SEED, FLOOR, "persona:x", archetype) == expected


def test_an_unanchored_archetype_stays_inside_the_documented_variance() -> None:
    value = personas_module.persona_disposition(SEED, FLOOR, "persona:x", "lamplighter")

    assert -VARIANCE <= value <= VARIANCE


def test_an_unanchored_archetype_is_deterministic_for_the_same_key() -> None:
    first = personas_module.persona_disposition(SEED, FLOOR, "persona:x", "lamplighter")
    second = personas_module.persona_disposition(SEED, FLOOR, "persona:x", "lamplighter")

    assert first == second


def test_two_personas_on_one_floor_do_not_share_a_disposition() -> None:
    """Otherwise the field would be a floor-level constant wearing a per-persona name."""
    first = personas_module.persona_disposition(SEED, FLOOR, "persona:7:0", "lamplighter")
    second = personas_module.persona_disposition(SEED, FLOOR, "persona:7:1", "lamplighter")

    assert first != second


@pytest.mark.parametrize("count", [1, 3, 5])
def test_disposition_does_not_depend_on_how_many_other_personas_the_floor_has(
    monkeypatch: pytest.MonkeyPatch, count: int
) -> None:
    """The direct regression test for drawing from the shared stream.

    Changing ``persona_count`` moves every draw in ``generate_personas``'s
    shared stream, so a persona's room and archetype legitimately differ
    between these builds. Disposition must not: it has to stay exactly what
    the public keyed function returns for that persona's own identity, which
    is only true if the draw never touched the shared stream. This is also the
    equality ``service._fill_missing_fields`` relies on to fill a stored
    document without rebuilding it.
    """
    monkeypatch.setattr(curves, "persona_count", lambda _floor: count)
    source = RecordedPersonaSource()
    graph = layout.generate_layout(FLOOR, SEED)
    pool = rumors.generate_rumor_pool(FLOOR, SEED, "the-warden", graph.rooms)

    people, _ = personas_module.generate_personas(FLOOR, SEED, graph.rooms, source, pool)

    assert len(people) == count
    for persona in people:
        expected = personas_module.persona_disposition(SEED, FLOOR, persona.id, persona.archetype)
        assert persona.disposition == expected


def test_generated_personas_carry_the_floors_stat_curves() -> None:
    source = RecordedPersonaSource()
    graph = layout.generate_layout(FLOOR, SEED)
    pool = rumors.generate_rumor_pool(FLOOR, SEED, "the-warden", graph.rooms)

    people, _ = personas_module.generate_personas(FLOOR, SEED, graph.rooms, source, pool)

    assert people
    assert all(persona.will_max == curves.persona_will_max(FLOOR) for persona in people)
    assert all(persona.hp_max == curves.persona_hp_max(FLOOR) for persona in people)
