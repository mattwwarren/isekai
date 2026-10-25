"""The one rounding both runtimes agree on, and the displayed percent it defines (#784).

``round_half_away_from_zero`` is Godot's ``roundi`` over the non-negative
domain. The depth curves use it (``tests/unit/floors/test_curves.py`` pins the
tie floors 5, 9 and 13), and so does the link's proficiency push rule: the
displayed percent of a skill is this figure, held equal to the game's by the
shared golden vectors in ``contract/fixtures/proficiency_percent/``, as D-GAP
holds the gap curve.
"""

from __future__ import annotations

import json

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.domain.rounding import round_half_away_from_zero

PROFICIENCY_PERCENT_DIR = validate.FIXTURE_DIR / "proficiency_percent"
PROFICIENCY_PERCENT_FILE = "01_vectors.json"


def _cases() -> list[tuple[float, int]]:
    document = validate.strip_underscore_keys(
        json.loads((PROFICIENCY_PERCENT_DIR / PROFICIENCY_PERCENT_FILE).read_text())
    )
    assert isinstance(document, dict)
    cases = document["cases"]
    assert isinstance(cases, list)
    pairs: list[tuple[float, int]] = []
    for case in cases:
        assert isinstance(case, dict)
        proficiency, percent = case["proficiency"], case["percent"]
        assert isinstance(proficiency, int | float)
        assert isinstance(percent, int)
        pairs.append((float(proficiency), percent))
    return pairs


def test_the_directory_holds_exactly_the_one_file() -> None:
    assert sorted(p.name for p in PROFICIENCY_PERCENT_DIR.iterdir()) == [PROFICIENCY_PERCENT_FILE]


@pytest.mark.parametrize(("proficiency", "percent"), _cases())
def test_every_golden_vector_is_the_oracle_value(proficiency: float, percent: int) -> None:
    assert round_half_away_from_zero(proficiency) == percent


@pytest.mark.parametrize(("value", "expected"), [(0.5, 1), (2.5, 3), (90.5, 91)])
def test_an_exact_half_rounds_away_from_zero_where_the_builtin_rounds_to_even(value: float, expected: int) -> None:
    assert round_half_away_from_zero(value) == expected
    assert round(value) == expected - 1


@pytest.mark.parametrize(("value", "expected"), [(0.2, 0), (0.49, 0), (99.5, 100), (100.0, 100)])
def test_the_edges_of_the_percent_range(value: float, expected: int) -> None:
    assert round_half_away_from_zero(value) == expected
