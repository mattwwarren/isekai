"""The armed cap curve against its golden vectors (RFC 0016 S1, proposal D-ARMCAP).

``contract/fixtures/armed_cap/01_vectors.json`` is held by this oracle and by the
game's twin (``game/tests/test_armed_cap.gd``). Integers only, so every row is
asserted for exact equality. A retune that forgets the file or either twin fails
on one of the three.
"""

from __future__ import annotations

import json
from itertools import pairwise
from typing import Any

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.domain.armed_cap import ARMED_CAP_BASE, ARMED_CAP_STEP, armed_cap

ARMED_CAP_DIR = validate.FIXTURE_DIR / "armed_cap"
VECTORS_FILE = "01_vectors.json"
RETUNE = (
    "retune: update contract/fixtures/armed_cap/, game/run/armed_cap.gd and domain/armed_cap.py in the same change"
)
BOUNDARY_LEVELS = {1, 5, 6, 10, 11, 15, 16, 20, 21, 25, 26}


def _vectors() -> dict[str, Any]:
    loaded: dict[str, Any] = json.loads((ARMED_CAP_DIR / VECTORS_FILE).read_text(encoding="utf-8"))
    return loaded


def test_directory_holds_exactly_the_one_file() -> None:
    assert sorted(path.name for path in ARMED_CAP_DIR.iterdir()) == [VECTORS_FILE], RETUNE


def test_declared_base_and_step_match_the_oracle() -> None:
    vectors = _vectors()
    assert vectors["base"] == ARMED_CAP_BASE, RETUNE
    assert vectors["step"] == ARMED_CAP_STEP, RETUNE


def test_every_vector_row_is_the_oracles() -> None:
    rows = _vectors()["vectors"]
    assert len(rows) >= 20, RETUNE
    for row in rows:
        level, cap = row["level"], row["cap"]
        assert isinstance(level, int), f"level not integer: {row}"
        assert isinstance(cap, int), f"cap not integer: {row}"
        assert armed_cap(level) == cap, f"armed_cap({level}) != {cap} (row {row}); {RETUNE}"


def test_vectors_include_level_one_and_a_level_at_least_a_thousand() -> None:
    levels = {row["level"] for row in _vectors()["vectors"]}
    assert 1 in levels, RETUNE
    assert max(levels) >= 1000, RETUNE


def test_vectors_cover_each_step_boundary() -> None:
    levels = {row["level"] for row in _vectors()["vectors"]}
    assert levels >= BOUNDARY_LEVELS, RETUNE


def test_armed_cap_of_one_is_two_and_rises_by_one_every_five_levels() -> None:
    assert armed_cap(1) == 2
    for level in range(1, 201):
        assert armed_cap(level) == 2 + (level - 1) // 5, f"level {level}"


def test_cap_never_falls() -> None:
    caps = [armed_cap(level) for level in range(1, 401)]
    for previous, current in pairwise(caps):
        assert current - previous in (0, 1), f"step {previous} -> {current}"


@pytest.mark.parametrize("level", [0, -1, -100])
def test_a_level_below_one_raises(level: int) -> None:
    with pytest.raises(ValueError, match="level"):
        armed_cap(level)


def test_a_bool_is_refused() -> None:
    with pytest.raises(ValueError, match="level"):
        armed_cap(True)
