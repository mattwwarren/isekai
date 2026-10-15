"""The budget over every recorded effect list: what netting must and must not move (D-BUDGET).

RFC 0012 proposal D-NET (not yet in ARCHITECTURE.md) nets a skill's priced
total by a per-target good-direction table. A skill with no drawback must price
and resolve byte-identically to before. ``fixtures/budget/pre_net_resolutions.json``
holds, one JSON line per recorded fixture, what the *un-netted* budget priced
and resolved for it at every budget below; it was captured at the commit before
netting landed, so it is evidence of the old behaviour and never regenerated
from the code under test. The three rows for the RFC 0012 S3 typed-condition
fixtures (``effect/10`` to ``effect/12``) were appended after netting, by this
module's ``snapshot()``: they carry no drawback, so the netted and the
un-netted budget agree on them, and no existing row was regenerated.

The five rows for the RFC 0012 proposal S4 shape fixtures (``effect/13`` to
``effect/17``) were appended the same way, and they bake in the placeholder
price: a shape normalizes to ``inf`` and resolves unreachable at every budget.
A7 (#695) replaces that price, and when it does it appends a new golden
deliberately rather than regenerating one of these.

The set is the committed contract skill and effect fixtures, the recorded
invention replies that are bare JSON with an ``effects`` array, and the
2026-10-14 sweep sample rows (keyed ``case/phase``, since ``case`` alone repeats
across the ``capture`` and ``rerun-1024`` phases). The link-message frames and
the 2026-09-19 schema captures are not in it: nothing prices them through the
validator.
"""

from __future__ import annotations

import json
from collections.abc import Sequence
from pathlib import Path
from typing import Any

import pytest
from pydantic import TypeAdapter

from isekai_oracle.contract import validate as contract_validate
from isekai_oracle.contract.effect import Effect
from isekai_oracle.invention import client as invention_client
from isekai_oracle.invention.evaluation import read_rows
from isekai_oracle.skills import budget

BUDGETS = (0.1, 0.25, 0.5, 1.0, 1.5, 3.5)

GOLDENS_PATH = Path(__file__).resolve().parents[2] / "fixtures" / "budget" / "pre_net_resolutions.json"
SWEEP_ROWS_PATH = (
    Path(__file__).resolve().parents[5] / "docs" / "evaluations" / "2026-10-14-invention-sweep" / "sample-rows.jsonl"
)

_EFFECTS = TypeAdapter(list[Effect])

# Enumerated literally, so a loader that silently finds fewer fixtures fails the count.
SKILL_IDS = (
    "skill/01_basic",
    "skill/02_with_lineage",
    "skill/03_social",
    "skill/04_taught",
    "skill/05_lent",
)
EFFECT_IDS = (
    "effect/01_simple_add",
    "effect/02_simple_mul_conditional",
    "effect/03_simple_set_while",
    "effect/04_chain",
    "effect/05_convert",
    "effect/06_aura",
    "effect/07_attr_con",
    "effect/08_attr_lck",
    "effect/09_simple_typed",
    "effect/10_when_every_event_field",
    "effect/11_when_world_fields",
    "effect/12_aura_when_world_field",
    "effect/13_shape_at_lower_bounds",
    "effect/14_shape_at_upper_bounds",
    "effect/15_shape_shock",
    "effect/16_shape_dark_reserved",
    "effect/17_shape_light_reserved",
)
INVENTION_IDS = (
    "invention/8fc4d9ce6f05830d",
    "invention/be5906c01baecd64",
    "invention/by_motif/dodge_burst",
    "invention/by_motif/dodge_then_strike",
    "invention/eb15d87e24de8510",
)
SWEEP_IDS = (
    "sweep/A-1/capture",
    "sweep/A-2/capture",
    "sweep/A-3/capture",
    "sweep/B-1/capture",
    "sweep/B-2/rerun-1024",
    "sweep/B-3/capture",
    "sweep/C-1/capture",
    "sweep/C-2/capture",
    "sweep/C-3/capture",
)
RECORDED_IDS = (*SKILL_IDS, *EFFECT_IDS, *INVENTION_IDS, *SWEEP_IDS)

# Each is `verb.dodge.cooldown_turns add +1`: a drawback under the good-direction table.
DRAWBACK_IDS = frozenset({"skill/01_basic", "skill/04_taught", "skill/05_lent", "effect/01_simple_add"})
NO_DRAWBACK_IDS = tuple(fixture_id for fixture_id in RECORDED_IDS if fixture_id not in DRAWBACK_IDS)


def _effects_of_reply(reply: object) -> list[Effect] | None:
    """The effect list of a recorded model reply, or ``None`` when the reply is not a bare skill draft."""
    if not isinstance(reply, str):
        return None
    try:
        draft = json.loads(reply)
    except json.JSONDecodeError:
        return None
    if not isinstance(draft, dict) or not isinstance(draft.get("effects"), list):
        return None
    return _EFFECTS.validate_python(draft["effects"])


def load_recorded_effects() -> dict[str, list[Effect]]:
    """Every recorded effect list by fixture id."""
    recorded: dict[str, list[Effect]] = {}
    for path in contract_validate.iter_fixtures("skill", "valid"):
        document = contract_validate.strip_underscore_keys(json.loads(path.read_text()))
        assert isinstance(document, dict)
        recorded[f"skill/{path.stem}"] = _EFFECTS.validate_python(document["effects"])
    for path in contract_validate.iter_fixtures("effect", "valid"):
        document = contract_validate.strip_underscore_keys(json.loads(path.read_text()))
        recorded[f"effect/{path.stem}"] = _EFFECTS.validate_python([document])
    for path in sorted(invention_client.FIXTURE_DIR.rglob("*.json")):
        effects = _effects_of_reply(json.loads(path.read_text()).get("response"))
        if effects is not None:
            recorded[f"invention/{path.relative_to(invention_client.FIXTURE_DIR).with_suffix('').as_posix()}"] = (
                effects
            )
    for row in read_rows(SWEEP_ROWS_PATH):
        effects = _effects_of_reply(row.get("response"))
        if effects is not None:
            recorded[f"sweep/{row['case']}/{row['phase']}"] = effects
    return recorded


def snapshot(effects: Sequence[Effect]) -> dict[str, Any]:
    """What the budget prices and resolves for these effects, floats as exact hex."""
    resolutions: dict[str, Any] = {}
    for allowance in BUDGETS:
        resolution = budget.resolve_budget(effects, allowance)
        resolutions[str(allowance)] = {
            "scaled_by": float(resolution.scaled_by).hex(),
            "power_total": float(resolution.power_total).hex(),
            "unreachable": resolution.unreachable,
            "effects": [effect.model_dump(by_alias=True, mode="json") for effect in resolution.effects],
        }
    return {
        "normalized": [float(budget.normalize_effect(effect)).hex() for effect in effects],
        "resolutions": resolutions,
    }


def _goldens() -> dict[str, dict[str, Any]]:
    lines = GOLDENS_PATH.read_text(encoding="utf-8").splitlines()
    rows = [json.loads(line) for line in lines if line.strip()]
    return {row["id"]: row for row in rows}


def test_the_recorded_fixture_set_is_exactly_the_known_ids() -> None:
    assert len(RECORDED_IDS) == len(set(RECORDED_IDS)) == 36
    assert set(load_recorded_effects()) == set(RECORDED_IDS)
    assert set(_goldens()) == set(RECORDED_IDS)


class TestNoDrawbackIsByteIdentical:
    @pytest.mark.parametrize("fixture_id", NO_DRAWBACK_IDS)
    def test_no_drawback_fixtures_price_and_resolve_byte_identically(self, fixture_id: str) -> None:
        effects = load_recorded_effects()[fixture_id]
        assert not any(budget.is_drawback(effect) for effect in effects)

        fresh = json.loads(json.dumps({"id": fixture_id, **snapshot(effects)}))

        assert fresh == _goldens()[fixture_id]


def test_exactly_the_known_fixtures_carry_a_drawback() -> None:
    carrying = {
        fixture_id
        for fixture_id, effects in load_recorded_effects().items()
        if any(budget.is_drawback(effect) for effect in effects)
    }

    assert carrying == DRAWBACK_IDS


@pytest.mark.parametrize("fixture_id", sorted(DRAWBACK_IDS))
def test_a_pure_drawback_fixture_now_prices_zero_and_is_unscaled(fixture_id: str) -> None:
    effects = load_recorded_effects()[fixture_id]
    assert all(budget.is_drawback(effect) for effect in effects)

    assert budget.power_total(effects) == 0.0
    for allowance in BUDGETS:
        resolution = budget.resolve_budget(effects, allowance)

        assert resolution.scaled_by == 1.0
        assert resolution.power_total == 0.0
        assert resolution.unreachable is False
        assert resolution.effects == effects
