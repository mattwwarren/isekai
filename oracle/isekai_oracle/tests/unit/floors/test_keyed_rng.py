"""One entity's derived values must not move when the floor around it changes.

``keyed_random`` exists so a per-entity draw never comes out of a floor's
shared structural stream: a draw inserted into a shared stream shifts every
later draw, which would reroll rooms and personas a player is already standing
near. Keying on the entity's own identity makes that structurally impossible,
so these tests pin the key's identity rather than any particular value.
"""

from __future__ import annotations

from isekai_oracle.floors.keyed_rng import keyed_random

SEED = 20260906
FLOOR = 4


def test_the_same_key_always_produces_the_same_stream() -> None:
    assert keyed_random(SEED, FLOOR, "room", "room:0").random() == keyed_random(SEED, FLOOR, "room", "room:0").random()


def test_a_different_entity_id_produces_a_different_stream() -> None:
    assert keyed_random(SEED, FLOOR, "room", "room:0").random() != keyed_random(SEED, FLOOR, "room", "room:1").random()


def test_a_different_kind_produces_a_different_stream() -> None:
    """Two entity kinds sharing an id must not share a stream."""
    assert keyed_random(SEED, FLOOR, "room", "x").random() != keyed_random(SEED, FLOOR, "persona", "x").random()


def test_a_different_seed_produces_a_different_stream() -> None:
    assert (
        keyed_random(SEED, FLOOR, "room", "room:0").random()
        != keyed_random(SEED + 1, FLOOR, "room", "room:0").random()
    )


def test_a_different_floor_produces_a_different_stream() -> None:
    assert (
        keyed_random(SEED, FLOOR, "room", "room:0").random()
        != keyed_random(SEED, FLOOR + 1, "room", "room:0").random()
    )


def test_construction_order_does_not_matter() -> None:
    """Asserted explicitly: order independence is the whole point of the helper."""
    first_then_second = (
        keyed_random(SEED, FLOOR, "room", "room:0").random(),
        keyed_random(SEED, FLOOR, "room", "room:1").random(),
    )
    second = keyed_random(SEED, FLOOR, "room", "room:1").random()
    first = keyed_random(SEED, FLOOR, "room", "room:0").random()

    assert first_then_second == (first, second)
