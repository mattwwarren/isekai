"""The sim's twin of the clash odds and draw (RFC 0020 A2, D-ODDS).

The shared vectors in ``contract/fixtures/clash_vectors/`` run through the
production functions here. The base rates, the block column and the opening's
length are tuning the contract does not carry, so they are held to the game's
own files, read from the checkout as ``test_offline_record_parity.py`` does
(D-SPLIT: two copies, never free to differ).
"""

from __future__ import annotations

import re
from pathlib import Path

import pytest

from isekai_oracle.balance import clash, stats
from isekai_oracle.contract.common import MetBy
from isekai_oracle.contract.validate import CONTRACT_ROOT
from isekai_oracle.floors import roster
from isekai_oracle.tests.helpers.contract_fixtures import ClashChanceCase, ClashPickCase, clash_vectors

VECTORS = clash_vectors()

GAME_ROOT = CONTRACT_ROOT.parent / "game"
CLASH_GD = GAME_ROOT / "combat" / "clash.gd"
VERB_PARAMS_GD = GAME_ROOT / "resources" / "verb_params.gd"
OPENING_GD = GAME_ROOT / "actors" / "opening_component.gd"

_RATE = re.compile(r"(DODGE|BLOCK|COUNTER): ([\d.]+)")
_ROW = re.compile(r'^\t"([\w-]+)": \{(.*)\},$', re.MULTILINE)

_QUOTED = re.compile(r'"([\w-]+)"')

APPROVED_RARE = {
    "husk": (0.03, 0.05, 0.14),
    "pikeman": (0.03, 0.16, 0.04),
    "censer-bearer": (0.04, 0.14, 0.04),
    "kennel-hound": (0.16, 0.02, 0.05),
    "stitched-choir": (0.14, 0.03, 0.05),
    "lamp-thief": (0.18, 0.02, 0.04),
    "no-such-archetype": (0.05, 0.05, 0.05),
}
"""A rare or unique ordinary body's row, as (dodge, block, counter): the game's ``APPROVED_RARE``."""


def _read(path: Path) -> str:
    # Fails rather than skips: a missing file is a moved twin, which is the drift.
    assert path.is_file(), f"{path} is missing: the game's twin moved or was renamed"
    return path.read_text(encoding="utf-8")


def _captured(pattern: str, path: Path) -> str:
    found = re.search(pattern, _read(path), re.MULTILINE | re.DOTALL)
    assert found is not None, f"{path.name} no longer matches {pattern!r}"
    return found.group(1)


def _rates(body: str) -> dict[str, float]:
    return {name.lower(): float(value) for name, value in _RATE.findall(body)}


def test_the_factor_ceiling_and_order_are_the_vectors() -> None:
    assert VECTORS.factor == clash.GAP_FACTOR
    assert VECTORS.ceiling == clash.CEILING
    assert VECTORS.order == clash.REACTIONS


@pytest.mark.parametrize("case", VECTORS.chance_cases, ids=lambda case: case.id)
def test_every_chance_row_through_chances(case: ClashChanceCase) -> None:
    odds = clash.chances(case.base_rates, case.target, case.striker)

    assert odds == pytest.approx(case.expect, abs=VECTORS.tolerance, rel=0)


@pytest.mark.parametrize("case", VECTORS.pick_cases, ids=lambda case: case.id)
def test_every_pick_row(case: ClashPickCase) -> None:
    assert clash.pick(case.odds, case.sample) == case.expect


def test_a_body_with_no_block_is_a_neutral_body() -> None:
    rates = clash.base_rates("the-warden")
    striker = {**stats.NEUTRAL_ATTRIBUTES, "dex": 70.0, "str": 30.0}

    neutral = clash.chances(rates, stats.NEUTRAL_ATTRIBUTES, striker)

    assert clash.chances(rates, None, striker) == neutral
    assert clash.chances(rates, {}, striker) == neutral
    assert clash.chances(rates, stats.NEUTRAL_ATTRIBUTES, {}) == clash.chances(rates, None, stats.NEUTRAL_ATTRIBUTES)


def test_equal_attributes_give_exactly_the_base_rates() -> None:
    for rates in (*clash.BASE_RATES.values(), clash.DEFAULT_BASE_RATES):
        odds = clash.chances(rates, stats.NEUTRAL_ATTRIBUTES, stats.NEUTRAL_ATTRIBUTES)

        assert {reaction: odds[reaction] for reaction in clash.REACTIONS} == dict(rates)
        assert odds[MetBy.NONE] == pytest.approx(1.0 - sum(rates.values()))


def test_a_negative_base_rate_never_reacts() -> None:
    """The lower clamp of the game's ``clampf``."""
    assert clash.chance(-0.1, 50.0, 50.0) == 0.0


def test_an_archetype_with_no_row_reacts_at_the_default_rates() -> None:
    assert clash.base_rates("") == clash.DEFAULT_BASE_RATES
    assert clash.base_rates("no-such-archetype") == clash.DEFAULT_BASE_RATES
    assert clash.base_rates("husk") == clash.BASE_RATES["husk"] != clash.DEFAULT_BASE_RATES


def test_the_base_rates_are_the_games() -> None:
    table = _captured(r"^const BASE_RATES := \{\n(.*?)^\}$", CLASH_GD)
    rows = {name: _rates(body) for name, body in _ROW.findall(table)}

    assert len(rows) == len(table.splitlines()) == 11
    assert {name: dict(rates) for name, rates in clash.BASE_RATES.items()} == rows
    assert dict(clash.DEFAULT_BASE_RATES) == _rates(_captured(r"^const DEFAULT_BASE_RATES := (\{[^\n]*\})$", CLASH_GD))


def test_the_block_multiplier_and_opening_length_are_the_games() -> None:
    # ``VerbSpec.make(cost, range, cooldown_turns, power)``: the fourth argument.
    power = _captured(r"^@export var block: VerbSpec = VerbSpec\.make\((?:[^,)]*, ){3}([\d.]+)\)$", VERB_PARAMS_GD)
    turns = _captured(r"^const OPENING_TURNS := (\d+)$", OPENING_GD)

    assert float(power) == clash.BLOCK_DAMAGE_MULTIPLIER
    assert int(turns) == clash.OPENING_ROUNDS


@pytest.mark.parametrize("rank", ["rare", "unique"])
@pytest.mark.parametrize("archetype", APPROVED_RARE)
def test_a_rare_or_unique_ordinary_body_leans_harder(archetype: str, rank: str) -> None:
    rates = clash.base_rates(archetype, rank)

    assert tuple(rates[reaction] for reaction in clash.REACTIONS) == pytest.approx(APPROVED_RARE[archetype])
    assert sum(rates.values()) <= 0.5


@pytest.mark.parametrize("rank", ["rare", "unique"])
def test_a_flat_row_has_no_lean_to_raise(rank: str) -> None:
    assert clash.base_rates("no-such-archetype", rank) == clash.DEFAULT_BASE_RATES


def test_every_ordinary_archetype_has_an_approved_rare_row() -> None:
    assert set(APPROVED_RARE) == {*roster.HOSTILE_ARCHETYPES, "no-such-archetype"}


@pytest.mark.parametrize("rank", [None, "", "grunt", "heavy"])
def test_any_other_rank_keeps_the_archetypes_row(rank: str | None) -> None:
    for archetype in (*clash.BASE_RATES, "no-such-archetype"):
        assert clash.base_rates(archetype, rank) == clash.base_rates(archetype)


def test_the_bravest_and_the_bosses_keep_their_rows_at_any_rank() -> None:
    assert set(clash.UNSCALED_ROWS) == {"the-bravest", *roster.BOSS_ARCHETYPES}
    for archetype in clash.UNSCALED_ROWS:
        for rank in clash.RARE_RANKS:
            assert clash.base_rates(archetype, rank) == clash.BASE_RATES[archetype]


def test_the_rare_factors_are_the_games() -> None:
    lead = _captured(r"^const RARE_LEAD_FACTOR := ([\d.]+)$", CLASH_GD)
    other = _captured(r"^const RARE_OTHER_FACTOR := ([\d.]+)$", CLASH_GD)
    ranks = _captured(r"^const RARE_RANKS := \[([^\]]*)\]$", CLASH_GD)

    assert float(lead) == clash.RARE_LEAD_FACTOR
    assert float(other) == clash.RARE_OTHER_FACTOR
    assert tuple(_QUOTED.findall(ranks)) == clash.RARE_RANKS
