"""Every recorded fixture's balance verdict across the two-pool split (RFC 0015 A1, #975).

``fixtures/balance/pre_pools_verdicts.json`` holds, for every recorded effect
list with a sim-visible effect (a ``SimpleEffect`` on a ``stats.PLAYER_STATS``
key), ``check.check_balance``'s verdict at the gate tiers 1 and 2, captured
once at the commit before the sim's one mana pool split into body and mana. It
is evidence of the old behaviour and never regenerated. Each row names the
crossing's motif (``policy``) and the decay class the skill was judged with,
read off the fixture document where it had one and ``normal`` otherwise, so
nothing here recomputes either.

The pin is per row, not only on the accepted ones: a row's code after the split
must equal its frozen code unless ``(id, tier)`` is in ``NAMED_MOVES``, and
every named row must actually have moved. The PR names exactly those rows.

A fixture with no sim-visible effect moves nothing in the sim before or after,
so its delta is exactly zero; that is asserted directly instead of simulated
into the golden.
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest

from isekai_oracle.balance import check, stats
from isekai_oracle.contract.effect import Effect, SimpleEffect
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.invention import make_crossing
from isekai_oracle.tests.unit.skills.test_budget_recorded_fixtures import RECORDED_IDS, load_recorded_effects

GOLDEN_PATH = Path(__file__).resolve().parents[2] / "fixtures" / "balance" / "pre_pools_verdicts.json"
GOLDEN_N = 300
"""The trials each frozen verdict was simulated at, deterministic under ``check.CHECK_SEED``."""

NAMED_MOVES: frozenset[tuple[str, int]] = frozenset(
    {
        # balance_accepted -> balance_dominant. Each carries a small verb.strike.power buff
        # (mul 1.05 to 1.15, or add 2 to 3: one strike fewer to the kill) judged at the normal
        # band: on the gentler body economy that buff swings dodge_strike's win rate further.
        # At head (RFC 0020 A2) their deltas are 0.163 to 0.203 at tier 1 and 0.163 to 0.170
        # at tier 2, over the normal ceiling of 0.15.
        ("effect/02_simple_mul_conditional", 1),
        ("effect/02_simple_mul_conditional", 2),
        ("effect/09_simple_typed", 1),
        ("effect/10_when_every_event_field", 1),
        ("effect/11_when_world_fields", 1),
        ("effect/11_when_world_fields", 2),
        ("effect/18_simple_duration_turns", 1),
        ("effect/18_simple_duration_turns", 2),
        ("effect/19_simple_duration_turns_at_contract_max", 1),
        ("effect/19_simple_duration_turns_at_contract_max", 2),
        ("sweep/A-2/capture", 2),
        ("sweep/A-3/capture", 2),
        ("sweep/B-2/rerun-1024", 1),
        # balance_accepted -> balance_harmful, delta -0.027 against a floor of -0.02 (RFC 0020
        # A2). It is a GOLDEN_N reading: at the grant gate's 1000 trials the delta is 0.024 and
        # the row is balance_accepted.
        ("invention/by_motif/dodge_burst", 1),
        # Dropped for RFC 0020 A2, balance_accepted again, their frozen code: effect/09 tier 2
        # (0.120), effect/10 tier 2 (0.133), eed7 tier 2 (0.140), A-1 tier 2 (0.117), B-2 tier 2
        # (0.120) and B-3 tier 2 (0.120).
    }
)
"""``(id, tier)`` rows whose verdict code differs from the frozen golden, each named in the PR.

The two-pool sim (RFC 0015 A1) moved the first group, and #1171 and #1181 moved
others that have since returned to their frozen code. The clash (RFC 0020 A2, #1226)
returned six rows and moved one: the enemy answers some strikes, so a small strike
buff swings the win rate less at tier 2. These are rerun at ``GOLDEN_N`` trials, not
the grant gate's 1000, at which the clash changed no row's code.

Measured from the finished implementation against the frozen golden. ``ENEMY_BASE_POWER``
is not retuned here; RFC 0015's E1 tuning ticket owns that.
"""


def _golden() -> dict[str, Any]:
    loaded: dict[str, Any] = json.loads(GOLDEN_PATH.read_text(encoding="utf-8"))
    return loaded


def _sim_visible(effects: list[Effect]) -> bool:
    return any(isinstance(effect, SimpleEffect) and effect.target in stats.PLAYER_STATS for effect in effects)


def _rerun(row: dict[str, Any], effects: list[Effect]) -> check.BalanceVerdict:
    skill = make_skill(effects, decay_class=row["decay_class"])
    return check.check_balance(skill, make_crossing(motif_id=row["policy"], difficulty_tier=row["tier"]), n=GOLDEN_N)


def test_the_golden_was_captured_at_this_modules_trial_count() -> None:
    assert _golden()["n"] == GOLDEN_N


def test_the_golden_covers_every_recorded_id() -> None:
    recorded = load_recorded_effects()
    visible = {fixture_id for fixture_id in RECORDED_IDS if _sim_visible(recorded[fixture_id])}
    rows = _golden()["rows"]

    assert len(rows) == 2 * len(visible) == 38
    assert {(row["id"], row["tier"]) for row in rows} == {
        (fixture_id, tier) for fixture_id in visible for tier in (1, 2)
    }
    assert {(row["id"], row["tier"]) for row in rows} >= NAMED_MOVES


@pytest.mark.slow
def test_every_recorded_fixture_keeps_its_code() -> None:
    recorded = load_recorded_effects()
    unnamed: list[tuple[str, int, str, str]] = []
    unmoved: list[tuple[str, int]] = []
    for row in _golden()["rows"]:
        key = (row["id"], row["tier"])
        code = _rerun(row, recorded[row["id"]]).code
        if key in NAMED_MOVES:
            if code == row["code"]:
                unmoved.append(key)
        elif code != row["code"]:
            unnamed.append((*key, row["code"], code))

    assert unnamed == []
    assert unmoved == []


@pytest.mark.slow
def test_unseen_fixtures_are_exactly_inert() -> None:
    recorded = load_recorded_effects()
    unseen = [fixture_id for fixture_id in RECORDED_IDS if not _sim_visible(recorded[fixture_id])]
    assert unseen

    for fixture_id in unseen:
        for tier in (1, 2):
            verdict = check.check_balance(
                make_skill(recorded[fixture_id]), make_crossing(difficulty_tier=tier), n=GOLDEN_N
            )
            assert verdict.delta == 0.0, (fixture_id, tier)
