"""The held cap curve against its golden vectors (RFC 0017 S2, proposal D-HELDCAP).

``contract/fixtures/held_cap/01_vectors.json`` is held by this oracle and by the
game's twin (``game/tests/test_held_cap.gd``). Integers only, so every row is
asserted for exact equality. A retune that forgets the file or either twin fails
on one of the three.
"""

from __future__ import annotations

import json
from itertools import pairwise
from typing import Any

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.domain.held_cap import HELD_CAP_BASE, HELD_CAP_FLAT_FLOORS, HELD_CAP_STEP_FLOORS, held_cap

HELD_CAP_DIR = validate.FIXTURE_DIR / "held_cap"
VECTORS_FILE = "01_vectors.json"
RETUNE = "retune: update contract/fixtures/held_cap/, game/run/held_cap.gd and domain/held_cap.py in the same change"


def _vectors() -> dict[str, Any]:
    loaded: dict[str, Any] = json.loads((HELD_CAP_DIR / VECTORS_FILE).read_text(encoding="utf-8"))
    return loaded


def test_directory_holds_exactly_the_one_file() -> None:
    assert sorted(path.name for path in HELD_CAP_DIR.iterdir()) == [VECTORS_FILE], RETUNE


def test_declared_constants_match_the_oracle() -> None:
    vectors = _vectors()
    assert vectors["base"] == HELD_CAP_BASE, RETUNE
    assert vectors["flat_floors"] == HELD_CAP_FLAT_FLOORS, RETUNE
    assert vectors["step_floors"] == HELD_CAP_STEP_FLOORS, RETUNE


def test_every_vector_row_is_the_oracles() -> None:
    rows = _vectors()["vectors"]
    assert len(rows) >= 20, RETUNE
    for row in rows:
        floor, cap = row["floor"], row["cap"]
        assert isinstance(floor, int), f"floor not integer: {row}"
        assert isinstance(cap, int), f"cap not integer: {row}"
        assert held_cap(floor) == cap, f"held_cap({floor}) != {cap} (row {row}); {RETUNE}"


def test_vectors_include_every_floor_through_ten_and_a_floor_of_a_thousand() -> None:
    floors = {row["floor"] for row in _vectors()["vectors"]}
    assert floors >= set(range(11)), RETUNE
    assert max(floors) >= 1000, RETUNE


def test_the_cap_is_three_through_floor_ten_and_four_at_floor_eleven() -> None:
    for floor in range(11):
        assert held_cap(floor) == 3, f"floor {floor}"
    assert held_cap(11) == 4


def test_the_cap_never_falls_and_rises_by_at_most_one_a_floor() -> None:
    caps = [held_cap(floor) for floor in range(401)]
    for previous, current in pairwise(caps):
        assert current - previous in (0, 1), f"step {previous} -> {current}"


@pytest.mark.parametrize("floor", [-1, -100])
def test_a_floor_below_zero_raises(floor: int) -> None:
    with pytest.raises(ValueError, match="deepest floor"):
        held_cap(floor)


def test_a_bool_is_refused() -> None:
    with pytest.raises(ValueError, match="deepest floor"):
        held_cap(True)
