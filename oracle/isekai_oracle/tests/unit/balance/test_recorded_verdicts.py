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
        # band: on the gentler body economy that buff swings dodge_strike's win rate further
        # (measured for RFC 0015 A1). At head (RFC 0020 A2 over #1258) their deltas are 0.153 at
        # tier 1 and 0.177 to 0.193 at tier 2, over the normal ceiling of 0.15.
        ("effect/02_simple_mul_conditional", 1),
        ("effect/02_simple_mul_conditional", 2),
        ("effect/10_when_every_event_field", 2),
        ("effect/11_when_world_fields", 1),
        ("effect/11_when_world_fields", 2),
        ("effect/18_simple_duration_turns", 1),
        ("effect/18_simple_duration_turns", 2),
        ("effect/19_simple_duration_turns_at_contract_max", 1),
        ("effect/19_simple_duration_turns_at_contract_max", 2),
        ("sweep/A-1/capture", 2),
        ("sweep/A-2/capture", 2),
        ("sweep/A-3/capture", 2),
        # balance_dominant -> balance_accepted. #1258 (D-BODYFILL): every round refills the body,
        # so the tier 1 baseline wins more and leaves a small strike buff less to add (0.123 at
        # head).
        ("sweep/A-1/capture", 1),
        # Dropped for RFC 0020 A2, their frozen code again: effect/09_simple_typed and
        # sweep/B-2/rerun-1024 at tier 2 (balance_accepted, both 0.103), and sweep/A-2 (0.163) and
        # sweep/A-3 (0.153) at tier 1 (balance_dominant), which #1258 had moved.
        # Dropped for #1258, balance_accepted, their frozen code: tier 1 of effect/09, effect/10
        # and sweep/B-2/rerun-1024, and both rows #1171 had named,
        # ("invention/eed7c30ebd3e3b25", 2) and ("sweep/B-3/capture", 2).
        # Dropped for #1171: ("invention/by_motif/dodge_burst", 1) was balance_accepted ->
        # balance_harmful under RFC 0015 A1 (delta -0.043); with the hits-taken channel
        # gone it is balance_accepted again (0.080 at head), its frozen code.
    }
)
"""``(id, tier)`` rows whose verdict code differs from the frozen golden, each named in the PR.

The two-pool sim (RFC 0015 A1) moved the first group; removing the hits-taken
exhaustion channel (#1171) moved the second and returned one RFC 0015 A1 move, and
the slow ceiling of 0.25 (#1181) returned three of the second group's five to their
frozen code. The in-fight body refill (#1258) returned nine rows to their frozen code,
the second group's last two among them, and moved the three ``sweep/A-*`` tier 1 rows.
The clash (RFC 0020 A2, #1226) lowered the baseline: it returned two of those three and
two tier 2 rows to their frozen code, and moved four ``effect/*`` tier 1 rows out again.
These are rerun at ``GOLDEN_N`` trials, not the grant gate's 1000, at which the clash
changed two codes: ``effect/09`` and ``sweep/B-2`` at tier 2, dominant to accepted.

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
