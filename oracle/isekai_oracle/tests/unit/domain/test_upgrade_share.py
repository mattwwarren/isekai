"""The upgrade share curve against its golden vectors (RFC 0017 S2, proposal D-HELDCAP).

``contract/fixtures/upgrade_share/01_vectors.json`` is held by this oracle and by
the game's twin (``game/tests/test_upgrade_share.gd``). The share is a float, so
each row is asserted to within the file's declared tolerance, and the rows at
``held == cap`` and ``held == 0`` for exact equality. A retune that forgets the
file or either twin fails on one of the three.
"""

from __future__ import annotations

import json
from itertools import pairwise
from typing import Any

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.domain.upgrade_share import upgrade_share

UPGRADE_SHARE_DIR = validate.FIXTURE_DIR / "upgrade_share"
VECTORS_FILE = "01_vectors.json"
RETUNE = (
    "retune: update contract/fixtures/upgrade_share/, game/run/upgrade_share.gd and domain/upgrade_share.py "
    "in the same change"
)


def _vectors() -> dict[str, Any]:
    loaded: dict[str, Any] = json.loads((UPGRADE_SHARE_DIR / VECTORS_FILE).read_text(encoding="utf-8"))
    return loaded


def test_directory_holds_exactly_the_one_file() -> None:
    assert sorted(path.name for path in UPGRADE_SHARE_DIR.iterdir()) == [VECTORS_FILE], RETUNE


def test_every_vector_row_is_the_oracles_within_the_tolerance() -> None:
    vectors = _vectors()
    tolerance, decimals = vectors["tolerance"], vectors["decimals"]
    assert tolerance > 0, RETUNE
    rows = vectors["vectors"]
    assert len(rows) >= 20, RETUNE
    for row in rows:
        held, cap = row["held"], row["cap"]
        assert isinstance(held, int), f"held not integer: {row}"
        assert isinstance(cap, int), f"cap not integer: {row}"
        share = upgrade_share(held, cap)
        assert abs(share - row["share"]) <= tolerance, f"upgrade_share({held}, {cap}) != {row['share']}; {RETUNE}"
        assert round(share, decimals) == row["share"], f"row {row} is not rounded to {decimals} places; {RETUNE}"


def test_the_rows_at_the_cap_and_at_zero_are_exact() -> None:
    checked = 0
    for row in _vectors()["vectors"]:
        held, cap = row["held"], row["cap"]
        if held == cap:
            assert upgrade_share(held, cap) == 1.0
            assert row["share"] == 1.0, RETUNE
            checked += 1
        elif held == 0:
            assert upgrade_share(held, cap) == 0.0
            assert row["share"] == 0.0, RETUNE
            checked += 1
    assert checked >= 8, RETUNE


def test_a_full_body_is_exactly_one_for_every_cap() -> None:
    for cap in range(1, 51):
        assert upgrade_share(cap, cap) == 1.0, f"cap {cap}"
        assert upgrade_share(0, cap) == 0.0, f"cap {cap}"


@pytest.mark.parametrize("cap", [1, 3, 4, 5, 10, 102])
def test_the_share_never_falls_as_held_rises_and_stays_in_the_unit_interval(cap: int) -> None:
    shares = [upgrade_share(held, cap) for held in range(cap + 4)]
    for previous, current in pairwise(shares):
        assert current >= previous
    assert all(0.0 <= share <= 1.0 for share in shares)


@pytest.mark.parametrize("cap", [1, 3, 4, 102])
def test_a_body_over_its_cap_saturates_at_exactly_one(cap: int) -> None:
    assert upgrade_share(cap + 1, cap) == 1.0
    assert upgrade_share(cap * 3, cap) == 1.0


@pytest.mark.parametrize(("held", "cap"), [(-1, 3), (0, 0), (3, -1)])
def test_bad_input_raises(held: int, cap: int) -> None:
    with pytest.raises(ValueError, match="held >= 0 and cap >= 1"):
        upgrade_share(held, cap)


@pytest.mark.parametrize(("held", "cap"), [(True, 3), (1, True)])
def test_a_bool_is_refused(held: int, cap: int) -> None:
    with pytest.raises(ValueError, match="held >= 0 and cap >= 1"):
        upgrade_share(held, cap)
