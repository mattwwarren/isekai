"""The budget over every recorded effect list: what netting must and must not move (D-BUDGET).

D-NET (ARCHITECTURE.md) nets a skill's priced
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
price S4 shipped: a shape normalized to ``inf`` and resolved unreachable at
every budget. Those rows stay as they are, evidence of the placeholder, and no
longer pin anything. RFC 0012 A7 replaced that price with a finite one, and
``fixtures/budget/post_a7_resolutions.json`` holds the five shape ids at tiers
0 and 3, one JSON line per ``(id, tier)``, generated once through
``post_a5_row`` and never regenerated. A shape has no ``when``, so its two tier
rows agree apart from ``tier``.

The set is the committed contract skill and effect fixtures, the recorded
invention replies that are bare JSON with an ``effects`` array, and the
2026-10-14 sweep sample rows (keyed ``case/phase``, since ``case`` alone repeats
across the ``capture`` and ``rerun-1024`` phases). The link-message frames and
the 2026-09-19 schema captures are not in it: nothing prices them through the
validator.

RFC 0012 A5 (D-NET in ARCHITECTURE.md) prices an effect's
``when`` by how often the condition holds in a baseline fight, so the 19
fixtures that carry one no longer price as they did. The old file stays
immutable and kept pinning the 8 that carry neither a drawback, a ``when`` nor
a shape (13 before RFC 0012 A7 took the five shape ids out, 6 since A6 below,
5 since RFC 0014 A1 below).
``fixtures/budget/post_a5_resolutions.json`` holds the 19 conditional ids at
tiers 0 and 3, one JSON line per ``(id, tier)``, priced under the pinned
synthetic ``GOLDEN_HISTORY`` (Decisions R-C), never under the live sim: those
rows are a function of the pricing code and that literal only.

RFC 0012 A6 (#686; D-TICKS in ARCHITECTURE.md) counts a
chain's window and a timed duration in turns, so a chain prices 0.667 at its
one-turn neutral where 100 ms priced 0.453. The nine chain-bearing ids leave
both frozen files' pins, and so do ``effect/02`` and ``effect/11``, whose frozen
``post_a5`` rows carry a millisecond ``duration`` the contract now refuses: their
prices do not move, which a derived test checks against the frozen rows. The
three re-keyed invention ids keep their old hashes in the frozen files
(``REKEYED``). ``fixtures/budget/post_a6_resolutions.json`` holds the nine chain
ids and the two new duration fixtures (``effect/18`` and ``effect/19``, whose
only golden it is) at tiers 0 and 3, one JSON line per ``(id, tier)``,
generated once through ``post_a5_row`` under ``GOLDEN_HISTORY`` and never
regenerated. The frozen files then pinned 6 unconditional ids and 10
conditional ones; since RFC 0014 A1 (below) they pin 5 unconditional ones.

RFC 0012 A6, then #776, moved every skill-invention prompt hash: #776's
steering paragraph re-keyed the three invention ids once more without changing
their replies, so their prices do not move. ``post_a6_resolutions.json`` stays
byte-immutable and keeps the A6 ids; its loader maps them to the current ones
(``A6_REKEYED``), as ``REKEYED`` does for the older frozen files. #795 (D-PCT)
re-keyed the three ids again, by a response-schema change alone; the map values
are always the current ids, so only they moved. The attribute-scale fix moved
them once more (the prompt's derived-attributes figures, 1.7124 to 50.0, with
no change to any reply), and the map values moved with them. RFC 0015 S1
(#971) re-keyed four ids (``1290b87d690f9ca0`` to ``4d6f6a0a2da4f985``,
``af2772d6ded0fbe0`` to ``4bf6d9c3d903fc28``, ``b77f1418b8b5cbd8`` to
``eed7c30ebd3e3b25``, and the stored-prompt ``dea7eefe25655ccc`` to
``2169c2b6ea556233``) by a response-schema change that adds ``resource.body.max``,
``RedRoll.pool`` and ``$defs.RedPool``, with the matching clamp-group line in the
system prompt; no model was called.

RFC 0014 A1 (#944; D-RIDERPRICE, an RFC 0014 proposal not yet in
ARCHITECTURE.md) charges ``budget.RIDER_SURCHARGE`` per effect whose
``damage_type`` has a rider-table row, so the four fixtures carrying one
(``RIDER_IDS``: ``effect/09`` and the heat, chill and shock shapes ``effect/13``
to ``effect/15``) no longer price as their frozen rows say. Their per-effect
``normalized`` does not move. ``fixtures/budget/post_rider_resolutions.json``
holds the four ids at tiers 0 and 3, one JSON line per ``(id, tier)``, derived
by hand from the planned formula (``0.3 + bare_shape_price`` and ``ln(1.05) +
0.3``, resolved through the bisection) with a script outside the code under
test, and never regenerated. ``TestRiderFixturesPostA1`` also re-derives each
row from its ``dark`` twin, which carries no rider. The
``post_a7_resolutions.json`` rows for ids 13, 14 and 15 are orphaned reference
data after RFC 0014 A1: current code no longer reproduces them (a typed shape
now carries the rider surcharge), no test pins them, and the file stays
byte-immutable. Only 16 and 17, which carry no rider, are still pinned from it
(``POST_A7_PINNED_IDS``).

The one sim-to-fraction pin is ``EXPECTED_HOLD_FRACTIONS``, asserted against
the live ``check.hold_fraction``. Its values depend on ``stats.ENEMY_BASE_POWER``,
``stats.ENEMY_POWER_PER_TIER``, ``fight.DODGE_WINDOW_REFERENCE_MS``,
``fight.MAX_ROUNDS``, ``clash.DEFAULT_BASE_RATES``,
``clash.BLOCK_DAMAGE_MULTIPLIER``, ``clash.OPENING_ROUNDS``, ``check.CHECK_SEED``
and ``fight.DEFAULT_TRIALS`` (and on the policies themselves): regenerate ``EXPECTED_HOLD_FRACTIONS`` in the same
change as a sim retune, and nothing else here.
"""

from __future__ import annotations

import json
from collections.abc import Iterator, Sequence
from pathlib import Path
from typing import Any

import pytest
from pydantic import TypeAdapter

from isekai_oracle.balance import check, modeled
from isekai_oracle.contract import rider
from isekai_oracle.contract import validate as contract_validate
from isekai_oracle.contract.common import DamageType, DurationTurns, Verb, condition_leaves
from isekai_oracle.contract.effect import (
    AuraEffect,
    ChainEffect,
    Effect,
    ShapeEffect,
    SimpleEffect,
)
from isekai_oracle.invention import client as invention_client
from isekai_oracle.invention.evaluation import read_rows
from isekai_oracle.skills import budget
from isekai_oracle.tests.helpers.effects import bare_shape_price
from isekai_oracle.tests.helpers.legacy_effects import ms_to_turns, upgrade_legacy_reply
from isekai_oracle.tests.helpers.sim_history import History, make_round_context, patch_history

BUDGETS = (0.1, 0.25, 0.5, 1.0, 1.5, 3.5)
POST_A5_TIERS = (0, 3)

GOLDENS_PATH = Path(__file__).resolve().parents[2] / "fixtures" / "budget" / "pre_net_resolutions.json"
POST_A5_GOLDENS_PATH = Path(__file__).resolve().parents[2] / "fixtures" / "budget" / "post_a5_resolutions.json"
POST_A7_GOLDENS_PATH = Path(__file__).resolve().parents[2] / "fixtures" / "budget" / "post_a7_resolutions.json"
POST_A6_GOLDENS_PATH = Path(__file__).resolve().parents[2] / "fixtures" / "budget" / "post_a6_resolutions.json"
POST_RIDER_GOLDENS_PATH = Path(__file__).resolve().parents[2] / "fixtures" / "budget" / "post_rider_resolutions.json"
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
    "effect/18_simple_duration_turns",
    "effect/19_simple_duration_turns_at_contract_max",
)
INVENTION_IDS = (
    "invention/4d6f6a0a2da4f985",
    "invention/4bf6d9c3d903fc28",
    "invention/eed7c30ebd3e3b25",
    "invention/by_motif/dodge_burst",
    "invention/by_motif/dodge_then_strike",
)
# RFC 0012 A6, then #776 and #795, moved every skill-invention prompt hash; the frozen goldens keep the pre-A6 ids.
REKEYED: dict[str, str] = {
    "invention/8fc4d9ce6f05830d": "invention/4d6f6a0a2da4f985",
    "invention/be5906c01baecd64": "invention/4bf6d9c3d903fc28",
    "invention/eb15d87e24de8510": "invention/eed7c30ebd3e3b25",
}
FROZEN_IDS: dict[str, str] = {new: old for old, new in REKEYED.items()}
"""New id to the id a frozen golden file keys it by."""
# #776 and #795 moved the three hashes again after ``post_a6_resolutions.json`` was generated; it keeps the A6 ids.
A6_REKEYED: dict[str, str] = {
    "invention/44b9ee98c3cebbbe": "invention/4d6f6a0a2da4f985",
    "invention/5bfa30be27b6b7a5": "invention/eed7c30ebd3e3b25",
    "invention/f5cd6e2da586cec6": "invention/4bf6d9c3d903fc28",
}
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

# The fixtures carrying a non-null ``when`` on some effect, and the rest.
CONDITIONAL_IDS = (
    "skill/02_with_lineage",
    "skill/03_social",
    "effect/02_simple_mul_conditional",
    "effect/03_simple_set_while",
    "effect/06_aura",
    "effect/10_when_every_event_field",
    "effect/11_when_world_fields",
    "effect/12_aura_when_world_field",
    "invention/eed7c30ebd3e3b25",
    "invention/4bf6d9c3d903fc28",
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
UNCONDITIONAL_IDS = (
    "skill/01_basic",
    "skill/04_taught",
    "skill/05_lent",
    "effect/01_simple_add",
    "effect/04_chain",
    "effect/05_convert",
    "effect/07_attr_con",
    "effect/08_attr_lck",
    "effect/09_simple_typed",
    "effect/13_shape_at_lower_bounds",
    "effect/14_shape_at_upper_bounds",
    "effect/15_shape_shock",
    "effect/16_shape_dark_reserved",
    "effect/17_shape_light_reserved",
    "effect/18_simple_duration_turns",
    "effect/19_simple_duration_turns_at_contract_max",
    "invention/4d6f6a0a2da4f985",
    "invention/by_motif/dodge_burst",
    "invention/by_motif/dodge_then_strike",
)
# The S4 shape fixtures, priced ``inf`` in the old file and finitely since RFC 0012 A7.
SHAPE_IDS = (
    "effect/13_shape_at_lower_bounds",
    "effect/14_shape_at_upper_bounds",
    "effect/15_shape_shock",
    "effect/16_shape_dark_reserved",
    "effect/17_shape_light_reserved",
)
# The fixtures carrying a rider (RFC 0014 A1): a heat, chill or shock simple or shape effect.
RIDER_IDS = (
    "effect/09_simple_typed",
    "effect/13_shape_at_lower_bounds",
    "effect/14_shape_at_upper_bounds",
    "effect/15_shape_shock",
)
# The shape ids the frozen post_a7 file still pins: dark and light have no rider row (RFC 0014 A1).
POST_A7_PINNED_IDS = ("effect/16_shape_dark_reserved", "effect/17_shape_light_reserved")
# The fixtures carrying a chain, repriced by RFC 0012 A6's turns (0.667 at the one-turn neutral, was 0.453).
CHAIN_IDS = (
    "effect/04_chain",
    "skill/02_with_lineage",
    "invention/4d6f6a0a2da4f985",
    "invention/eed7c30ebd3e3b25",
    "invention/4bf6d9c3d903fc28",
    "sweep/A-2/capture",
    "sweep/B-1/capture",
    "sweep/B-2/rerun-1024",
    "sweep/B-3/capture",
)
# The two A6 duration fixtures: no pre-A6 golden, so ``post_a6_resolutions.json`` is their only one.
POST_A6_ONLY_IDS = ("effect/18_simple_duration_turns", "effect/19_simple_duration_turns_at_contract_max")
POST_A6_IDS = (*CHAIN_IDS, *POST_A6_ONLY_IDS)
# Conditional ids whose frozen post_a5 rows carry a millisecond ``duration``: unmatched byte for byte, prices unmoved.
DURATION_ONLY_IDS = ("effect/02_simple_mul_conditional", "effect/11_when_world_fields")
# Neither a drawback, a ``when``, a shape, a rider nor anything A6 moved: priced as the pre-netting golden says (C1).
BYTE_IDENTICAL_IDS = tuple(
    fixture_id
    for fixture_id in NO_DRAWBACK_IDS
    if fixture_id not in CONDITIONAL_IDS
    and fixture_id not in SHAPE_IDS
    and fixture_id not in POST_A6_IDS
    and fixture_id not in RIDER_IDS
)
# The conditional ids the frozen post_a5 file still pins byte for byte.
POST_A5_PINNED_IDS = tuple(
    fixture_id
    for fixture_id in CONDITIONAL_IDS
    if fixture_id not in POST_A6_IDS and fixture_id not in DURATION_ONLY_IDS
)
# The conditional fixtures whose ``when`` reads ``last_verbs`` somewhere.
LAST_VERBS_IDS = (
    "effect/10_when_every_event_field",
    "invention/eed7c30ebd3e3b25",
    "invention/4bf6d9c3d903fc28",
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

# Decisions R-C: the priced post-A5 goldens come from this pinned synthetic
# history, never from the live sim. Each context differs from a fresh fight's
# in one field, and the counts are out of 100 so every fraction is exact.
FRESH = make_round_context()
DODGE_STRIKE_STRIKE = make_round_context(last_verbs=(Verb.DODGE, Verb.STRIKE, Verb.STRIKE))
LOW_HP = make_round_context(hp_pct=30.0)
MID_HP = make_round_context(hp_pct=50.0)
TIRED = make_round_context(exhaustion=50.0)
LOW_WILL = make_round_context(target_will_pct=30.0)

GOLDEN_HISTORY: dict[str, History] = {
    "dodge_strike": {FRESH: 15, DODGE_STRIKE_STRIKE: 30, LOW_HP: 10, MID_HP: 40, TIRED: 5},
    "talker": {FRESH: 60, LOW_WILL: 40},
}
GOLDEN_HISTORY_BY_TIER: dict[int, dict[str, History]] = {
    # At tier 3 no baseline round sits under 40% hp: ``hp_pct lt 40`` flips from floored to unmeasured.
    3: {"dodge_strike": {FRESH: 25, DODGE_STRIKE_STRIKE: 30, MID_HP: 40, TIRED: 5}},
}

# The live sim's fractions behind every modeled ``when`` in the recorded set:
# ``{fixture id: {effect index: (tier 0, tier 1, tier 2, tier 3) as float.hex()}}``.
# The only artifact a sim retune regenerates (see the module docstring).
_NEVER = ("0x0.0p+0", "0x0.0p+0", "0x0.0p+0", "0x0.0p+0")
# Regenerated for RFC 0015 A1 (#975): the body pool of 150 lengthens and reshapes the baseline fights.
# Regenerated again for #1171 (D-EXHAUST): a landed enemy attack no longer adds exhaustion.
# Regenerated again for #1258 (D-BODYFILL): every round refills the body, which reshapes the baseline fights.
# Regenerated again for RFC 0020 A2 (#1226): the enemy may answer a strike, so fights run longer.
_DODGE_STRIKE_STRIKE_HELD = (
    "0x1.3be01ff8fb4bfp-2",
    "0x1.351d593344487p-2",
    "0x1.2668dafa3afe8p-2",
    "0x1.17b2ec296f2fdp-2",
)
EXPECTED_HOLD_FRACTIONS: dict[str, dict[int, tuple[str, str, str, str]]] = {
    "skill/02_with_lineage": {
        1: ("0x1.259a165efde14p-4", "0x1.7875f5594d8c5p-3", "0x1.5b78c6e8d188ap-2", "0x1.ca54133c228a4p-3"),
    },
    "invention/4bf6d9c3d903fc28": {2: _NEVER},
    "invention/eed7c30ebd3e3b25": {1: _DODGE_STRIKE_STRIKE_HELD},
    "sweep/A-1/capture": {0: _DODGE_STRIKE_STRIKE_HELD},
    "sweep/A-2/capture": {0: _NEVER},
    "sweep/A-3/capture": {0: _DODGE_STRIKE_STRIKE_HELD},
    "sweep/B-1/capture": {0: _NEVER},
    "sweep/B-2/rerun-1024": {
        0: _NEVER,
        1: _NEVER,
        3: ("0x1.2f1b1f8272f98p-2", "0x1.6a7faf835e5bfp-2", "0x1.1d42ccc844597p-1", "0x1.ebe73fed3f68ep-2"),
    },
    "sweep/B-3/capture": {
        2: _NEVER,
        3: ("0x1.127f0fd0d2295p-10", "0x1.a480afc1c9760p-15", "0x0.0p+0", "0x0.0p+0"),
    },
    "sweep/C-1/capture": {0: _NEVER, 1: _NEVER},
    "sweep/C-2/capture": {1: _NEVER, 2: _NEVER},
    "sweep/C-3/capture": {
        1: _NEVER,
        2: ("0x1.ec1fa97e47603p-3", "0x1.ec1fa97e47603p-3", "0x1.ec1fa97e47603p-3", "0x1.b979366184230p-3"),
    },
}

# ``(id, tier, budget)`` rows the post-A5 golden resolves ``unreachable`` and the pre-netting one did not (R-D).
NEWLY_UNREACHABLE: frozenset[tuple[str, int, float]] = frozenset(
    {
        ("effect/06_aura", 0, 0.5),
        ("effect/06_aura", 3, 0.5),
        ("effect/12_aura_when_world_field", 0, 0.5),
        ("effect/12_aura_when_world_field", 3, 0.5),
        ("sweep/C-2/capture", 0, 0.5),
        ("sweep/C-2/capture", 3, 0.5),
    }
)

# ``(id, tier, budget)`` chain rows the post-A6 golden resolves ``unreachable`` and the frozen one did not (A6).
CHAIN_NEWLY_UNREACHABLE: frozenset[tuple[str, int, float]] = frozenset(
    {
        ("effect/04_chain", 0, 0.5),
        ("effect/04_chain", 3, 0.5),
        ("invention/4d6f6a0a2da4f985", 0, 0.5),
        ("invention/4d6f6a0a2da4f985", 3, 0.5),
        ("invention/eed7c30ebd3e3b25", 0, 0.5),
        ("invention/eed7c30ebd3e3b25", 3, 0.5),
        ("skill/02_with_lineage", 0, 0.5),
        ("skill/02_with_lineage", 3, 0.5),
        ("sweep/A-2/capture", 0, 0.5),
        ("sweep/A-2/capture", 3, 0.5),
        ("sweep/B-1/capture", 0, 0.5),
        ("sweep/B-1/capture", 3, 0.5),
    }
)


# ``(id, tier, budget)`` rows the post-rider golden resolves ``unreachable`` and the frozen one did not (RFC 0014 A1):
# every rider id at the two budgets under ``RIDER_SURCHARGE`` plus its neutral price.
RIDER_NEWLY_UNREACHABLE: frozenset[tuple[str, int, float]] = frozenset(
    (fixture_id, tier, allowance) for fixture_id in RIDER_IDS for tier in POST_A5_TIERS for allowance in (0.1, 0.25)
)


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
        # Dated evidence keeps its model's millisecond spelling; read it in turns (RFC 0012 A6).
        response = row.get("response")
        effects = _effects_of_reply(upgrade_legacy_reply(response) if isinstance(response, str) else response)
        if effects is not None:
            recorded[f"sweep/{row['case']}/{row['phase']}"] = effects
    return recorded


def snapshot(effects: Sequence[Effect], tier: int | None = None) -> dict[str, Any]:
    """What the budget prices and resolves for these effects at ``tier``, floats as exact hex."""
    resolutions: dict[str, Any] = {}
    for allowance in BUDGETS:
        resolution = budget.resolve_budget(effects, allowance, tier=tier)
        resolutions[str(allowance)] = {
            "scaled_by": float(resolution.scaled_by).hex(),
            "power_total": float(resolution.power_total).hex(),
            "unreachable": resolution.unreachable,
            "effects": [effect.model_dump(by_alias=True, mode="json") for effect in resolution.effects],
        }
    return {
        "normalized": [float(budget.normalize_effect(effect, tier=tier)).hex() for effect in effects],
        "resolutions": resolutions,
    }


def post_a5_row(fixture_id: str, effects: Sequence[Effect], tier: int) -> dict[str, Any]:
    """One post-A5 golden line, as it round-trips through JSON."""
    loaded: dict[str, Any] = json.loads(json.dumps({"id": fixture_id, "tier": tier, **snapshot(effects, tier=tier)}))
    return loaded


def _goldens() -> dict[str, dict[str, Any]]:
    lines = GOLDENS_PATH.read_text(encoding="utf-8").splitlines()
    rows = [json.loads(line) for line in lines if line.strip()]
    return {row["id"]: row for row in rows}


def _keyed_goldens(path: Path) -> dict[tuple[str, int], dict[str, Any]]:
    """A golden file of one JSON line per ``(id, tier)``, keyed by that pair."""
    lines = path.read_text(encoding="utf-8").splitlines()
    rows = [json.loads(line) for line in lines if line.strip()]
    keyed = {(row["id"], row["tier"]): row for row in rows}
    assert len(keyed) == len(rows), "a duplicate (id, tier) line would silently overwrite another"
    return keyed


def _post_a5_goldens() -> dict[tuple[str, int], dict[str, Any]]:
    return _keyed_goldens(POST_A5_GOLDENS_PATH)


def _post_a7_goldens() -> dict[tuple[str, int], dict[str, Any]]:
    return _keyed_goldens(POST_A7_GOLDENS_PATH)


def _post_rider_goldens() -> dict[tuple[str, int], dict[str, Any]]:
    return _keyed_goldens(POST_RIDER_GOLDENS_PATH)


def _post_a6_goldens() -> dict[tuple[str, int], dict[str, Any]]:
    """The post-A6 rows, with the three ids #776 re-keyed mapped to their current ids (``A6_REKEYED``)."""
    lines = POST_A6_GOLDENS_PATH.read_text(encoding="utf-8").splitlines()
    rows = [json.loads(line) for line in lines if line.strip()]
    rows = [{**row, "id": A6_REKEYED.get(row["id"], row["id"])} for row in rows]
    keyed = {(row["id"], row["tier"]): row for row in rows}
    assert len(keyed) == len(rows), "a duplicate (id, tier) line would silently overwrite another"
    return keyed


def _frozen(fixture_id: str) -> str:
    """The id a frozen pre-A6 golden file keys ``fixture_id`` by (RFC 0012 A6 re-keyed three)."""
    return FROZEN_IDS.get(fixture_id, fixture_id)


def _old_row(fixture_id: str, tier: int) -> dict[str, Any]:
    """The frozen pre-A6 row: the post_a5 row for a conditional id, the tier-free pre-netting row for the rest."""
    if fixture_id in CONDITIONAL_IDS:
        return _post_a5_goldens()[(_frozen(fixture_id), tier)]
    return _goldens()[_frozen(fixture_id)]


def _priced_under_golden_history(fixture_ids: Sequence[str]) -> dict[tuple[str, int], dict[str, Any]]:
    """Each id at tiers 0 and 3, priced once under ``GOLDEN_HISTORY``.

    The root ``monkeypatch`` is function-scoped, so the patch is a
    ``MonkeyPatch.context()`` of its own, and the caches are cleared after it
    exits so no synthetic fraction reaches the next test.
    """
    recorded = load_recorded_effects()
    try:
        with pytest.MonkeyPatch.context() as patch:
            patch_history(patch, GOLDEN_HISTORY, by_tier=GOLDEN_HISTORY_BY_TIER)
            return {
                (fixture_id, tier): post_a5_row(fixture_id, recorded[fixture_id], tier)
                for fixture_id in fixture_ids
                for tier in POST_A5_TIERS
            }
    finally:
        check.clear_hold_fraction_caches()


def _whens(effects: Sequence[Effect]) -> Iterator[tuple[int, SimpleEffect | AuraEffect]]:
    for index, effect in enumerate(effects):
        if isinstance(effect, SimpleEffect | AuraEffect) and effect.when is not None:
            yield index, effect


def _reads_last_verbs(effect: SimpleEffect | AuraEffect) -> bool:
    assert effect.when is not None
    return any(leaf.field == "last_verbs" for leaf in condition_leaves(effect.when))


def test_the_recorded_fixture_set_is_exactly_the_known_ids() -> None:
    assert len(RECORDED_IDS) == len(set(RECORDED_IDS)) == 38
    assert set(load_recorded_effects()) == set(RECORDED_IDS)
    pre_net = {REKEYED.get(row_id, row_id) for row_id in _goldens()}
    assert pre_net == set(RECORDED_IDS) - set(POST_A6_ONLY_IDS)
    post = _post_a5_goldens()
    post_a6 = _post_a6_goldens()
    assert pre_net | {REKEYED.get(row_id, row_id) for row_id, _ in post} | {row_id for row_id, _ in post_a6} == set(
        RECORDED_IDS
    )
    assert {(REKEYED.get(row_id, row_id), tier) for row_id, tier in post} == {
        (row_id, tier) for row_id in CONDITIONAL_IDS for tier in POST_A5_TIERS
    }
    assert set(_post_a7_goldens()) == {(row_id, tier) for row_id in SHAPE_IDS for tier in POST_A5_TIERS}
    assert set(_post_rider_goldens()) == {(row_id, tier) for row_id in RIDER_IDS for tier in POST_A5_TIERS}
    assert set(post_a6) == {(row_id, tier) for row_id in POST_A6_IDS for tier in POST_A5_TIERS}


def test_the_post_a6_only_ids_are_exactly_the_two_duration_fixtures() -> None:
    """No other id lacks a pre-A6 golden, and the two are unconditional timed simple effects (RFC 0012 A6)."""
    recorded = load_recorded_effects()

    assert set(RECORDED_IDS) - {REKEYED.get(row_id, row_id) for row_id in _goldens()} == set(POST_A6_ONLY_IDS)
    assert set(POST_A6_ONLY_IDS) <= set(UNCONDITIONAL_IDS)
    for group in (CONDITIONAL_IDS, DRAWBACK_IDS, SHAPE_IDS, BYTE_IDENTICAL_IDS, CHAIN_IDS):
        assert set(POST_A6_ONLY_IDS).isdisjoint(group)
    for fixture_id, turns in zip(POST_A6_ONLY_IDS, (3, 100), strict=True):
        (effect,) = recorded[fixture_id]
        assert isinstance(effect, SimpleEffect)
        assert effect.when is None
        assert effect.duration == DurationTurns(turns=turns)


def test_the_conditional_and_unconditional_ids_partition_the_set() -> None:
    recorded = load_recorded_effects()
    carrying = {fixture_id for fixture_id, effects in recorded.items() if any(True for _ in _whens(effects))}

    assert set(UNCONDITIONAL_IDS) == set(recorded) - carrying
    assert set(CONDITIONAL_IDS) == carrying
    assert (len(CONDITIONAL_IDS), len(UNCONDITIONAL_IDS), len(BYTE_IDENTICAL_IDS)) == (19, 19, 5)
    assert len(POST_A5_PINNED_IDS) == 10
    assert {
        fixture_id for fixture_id, effects in recorded.items() if any(isinstance(e, ChainEffect) for e in effects)
    } == set(CHAIN_IDS)
    assert {
        fixture_id
        for fixture_id, effects in recorded.items()
        if any(isinstance(effect, ShapeEffect) for effect in effects)
    } == set(SHAPE_IDS)
    assert set(SHAPE_IDS) <= set(UNCONDITIONAL_IDS)
    assert {
        fixture_id for fixture_id, effects in recorded.items() if any(rider.carries_rider(e) for e in effects)
    } == set(RIDER_IDS)
    assert set(POST_A7_PINNED_IDS) == set(SHAPE_IDS) - set(RIDER_IDS)
    assert {
        fixture_id
        for fixture_id in CONDITIONAL_IDS
        if any(_reads_last_verbs(e) for _, e in _whens(recorded[fixture_id]))
    } == set(LAST_VERBS_IDS)
    assert DRAWBACK_IDS.isdisjoint(CONDITIONAL_IDS)


class TestNoDrawbackIsByteIdentical:
    @pytest.mark.parametrize("fixture_id", BYTE_IDENTICAL_IDS)
    def test_unconditional_no_drawback_fixtures_price_and_resolve_byte_identically(self, fixture_id: str) -> None:
        effects = load_recorded_effects()[fixture_id]
        assert not any(budget.is_drawback(effect) for effect in effects)

        fresh = json.loads(json.dumps({"id": fixture_id, **snapshot(effects)}))

        assert fresh == _goldens()[fixture_id]


@pytest.fixture(scope="module")
def post_a5_rows() -> dict[tuple[str, int], dict[str, Any]]:
    """Every conditional fixture A6 did not move, at tiers 0 and 3, priced once under ``GOLDEN_HISTORY``."""
    return _priced_under_golden_history(POST_A5_PINNED_IDS)


@pytest.fixture(scope="module")
def post_a6_rows() -> dict[tuple[str, int], dict[str, Any]]:
    """The A6 ids, chain-bearing and new, plus the two duration-only ids, priced once under ``GOLDEN_HISTORY``."""
    return _priced_under_golden_history((*POST_A6_IDS, *DURATION_ONLY_IDS))


class TestConditionalFixturesPostA5:
    @pytest.mark.parametrize("tier", POST_A5_TIERS)
    @pytest.mark.parametrize("fixture_id", POST_A5_PINNED_IDS)
    def test_a_conditional_fixture_prices_as_its_post_a5_golden(
        self, post_a5_rows: dict[tuple[str, int], dict[str, Any]], fixture_id: str, tier: int
    ) -> None:
        assert post_a5_rows[(fixture_id, tier)] == _post_a5_goldens()[(fixture_id, tier)]

    def test_the_golden_history_covers_every_branch_of_r_a(self, monkeypatch: pytest.MonkeyPatch) -> None:
        """Never-held (full), rare (floored), common (unfloored) and a tier-dependent flip, each priced."""
        patch_history(monkeypatch, GOLDEN_HISTORY, by_tier=GOLDEN_HISTORY_BY_TIER)
        recorded = load_recorded_effects()

        def fraction(fixture_id: str, index: int, tier: int) -> float:
            effect = recorded[fixture_id][index]
            assert isinstance(effect, SimpleEffect | AuraEffect)
            assert effect.when is not None
            return check.hold_fraction(effect.when, tier)

        # (a) never held, so unmeasured and priced at full
        assert fraction("invention/4bf6d9c3d903fc28", 2, 0) == 0.0
        # (b) 0 < f < floor, so floored
        assert fraction("skill/02_with_lineage", 1, 0) == 0.10
        assert fraction("sweep/B-3/capture", 3, 0) == 0.05
        # (c) f >= floor, so priced unfloored
        assert fraction("invention/eed7c30ebd3e3b25", 1, 0) == 0.30
        assert fraction("sweep/B-2/rerun-1024", 3, 0) == 0.50
        # (d) a tier-dependent flip: floored at tier 0, unmeasured at tier 3
        assert fraction("skill/02_with_lineage", 1, 3) == 0.0

    def test_an_unmeasured_condition_prices_as_its_unconditional_twin_and_credits_nothing(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Derived, not frozen: whatever the golden says, these rows must equal the twin."""
        patch_history(monkeypatch, GOLDEN_HISTORY, by_tier=GOLDEN_HISTORY_BY_TIER)
        goldens = _post_a5_goldens()
        unmeasured = 0
        for fixture_id in CONDITIONAL_IDS:
            for index, effect in _whens(load_recorded_effects()[fixture_id]):
                for tier in POST_A5_TIERS:
                    assert effect.when is not None
                    if check.is_measured(effect.when, tier):
                        continue
                    unmeasured += 1
                    twin = effect.model_copy(update={"when": None})
                    normalized = goldens[(_frozen(fixture_id), tier)]["normalized"][index]
                    assert normalized == float(budget.normalize_effect(twin, tier=tier)).hex()
                    assert budget._credit(effect, tier) == 0.0

        assert unmeasured > 0


def _the_shape(fixture_id: str) -> ShapeEffect:
    effects = load_recorded_effects()[fixture_id]
    assert len(effects) == 1
    shape = effects[0]
    assert isinstance(shape, ShapeEffect)
    return shape


class TestShapeFixturesPostA7:
    """RFC 0012 A7: every S4 shape fixture is priced finitely and reachable (proposal D-NET).

    Pinned from the frozen file for the two shapes with no rider only
    (``POST_A7_PINNED_IDS``); the three that carry one are ``TestRiderFixturesPostA1``'s.
    """

    @pytest.mark.parametrize("tier", POST_A5_TIERS)
    @pytest.mark.parametrize("fixture_id", POST_A7_PINNED_IDS)
    def test_a_shape_fixture_prices_as_its_post_a7_golden(self, fixture_id: str, tier: int) -> None:
        fresh = post_a5_row(fixture_id, load_recorded_effects()[fixture_id], tier)

        assert fresh == _post_a7_goldens()[(fixture_id, tier)]

    @pytest.mark.parametrize("tier", POST_A5_TIERS)
    @pytest.mark.parametrize("fixture_id", POST_A7_PINNED_IDS)
    def test_the_golden_normalized_price_is_the_bare_formula(self, fixture_id: str, tier: int) -> None:
        golden = _post_a7_goldens()[(fixture_id, tier)]

        assert golden["normalized"] == [bare_shape_price(_the_shape(fixture_id)).hex()]

    @pytest.mark.parametrize("tier", POST_A5_TIERS)
    @pytest.mark.parametrize("fixture_id", POST_A7_PINNED_IDS)
    def test_every_shape_row_is_reachable_at_every_budget(self, fixture_id: str, tier: int) -> None:
        resolutions = _post_a7_goldens()[(fixture_id, tier)]["resolutions"]

        assert set(resolutions) == {str(allowance) for allowance in BUDGETS}
        assert not any(resolution["unreachable"] for resolution in resolutions.values())

    @pytest.mark.parametrize("fixture_id", POST_A7_PINNED_IDS)
    def test_the_two_tier_rows_agree_apart_from_the_tier(self, fixture_id: str) -> None:
        goldens = _post_a7_goldens()
        low = {key: value for key, value in goldens[(fixture_id, 0)].items() if key != "tier"}
        high = {key: value for key, value in goldens[(fixture_id, 3)].items() if key != "tier"}

        assert low == high


def _without_type(effects: Sequence[dict[str, Any]]) -> list[dict[str, Any]]:
    return [{key: value for key, value in effect.items() if key != "damage_type"} for effect in effects]


def _rider_fixture(fixture_id: str) -> SimpleEffect | ShapeEffect:
    effects = load_recorded_effects()[fixture_id]
    assert len(effects) == 1
    effect = effects[0]
    assert isinstance(effect, SimpleEffect | ShapeEffect)
    assert rider.carries_rider(effect)
    return effect


def _frozen_rider_row(fixture_id: str, tier: int) -> dict[str, Any]:
    """The frozen row the id priced as before RFC 0014 A1: pre-netting for ``effect/09``, post-A7 for a shape."""
    if fixture_id in SHAPE_IDS:
        return _post_a7_goldens()[(fixture_id, tier)]
    return _goldens()[fixture_id]


class TestRiderFixturesPostA1:
    """RFC 0014 A1: each fixture that carries a rider is its frozen price plus ``RIDER_SURCHARGE`` (D-RIDERPRICE).

    "Plus the surcharge" holds row for row only where the row neither scales nor
    floors; elsewhere the row is the untyped twin resolved at the budget less the
    surcharge, plus the surcharge, which (c) derives from a ``dark`` twin.
    """

    @pytest.mark.parametrize("tier", POST_A5_TIERS)
    @pytest.mark.parametrize("fixture_id", RIDER_IDS)
    def test_a_rider_fixture_prices_as_its_post_rider_golden(self, fixture_id: str, tier: int) -> None:
        fresh = post_a5_row(fixture_id, load_recorded_effects()[fixture_id], tier)

        assert fresh == _post_rider_goldens()[(fixture_id, tier)]

    @pytest.mark.parametrize("tier", POST_A5_TIERS)
    @pytest.mark.parametrize("fixture_id", RIDER_IDS)
    def test_the_per_effect_price_is_the_frozen_one(self, fixture_id: str, tier: int) -> None:
        """``normalize_effect`` never reads the type, so ``normalized`` is the frozen row's."""
        golden = _post_rider_goldens()[(fixture_id, tier)]

        assert golden["normalized"] == _frozen_rider_row(fixture_id, tier)["normalized"]

    @pytest.mark.parametrize("tier", POST_A5_TIERS)
    @pytest.mark.parametrize("fixture_id", RIDER_IDS)
    def test_each_row_is_its_riderless_twin_at_the_budget_less_the_surcharge(self, fixture_id: str, tier: int) -> None:
        """Derived, not frozen: a ``dark`` twin carries no rider (no table row), so it prices the bare effect."""
        effect = _rider_fixture(fixture_id)
        twin = effect.model_copy(update={"damage_type": DamageType.DARK})
        assert not rider.carries_rider(twin)
        golden = _post_rider_goldens()[(fixture_id, tier)]

        for allowance in BUDGETS:
            row = golden["resolutions"][str(allowance)]
            resolved = budget.resolve_budget([twin], allowance - budget.RIDER_SURCHARGE, tier=tier)

            assert float.fromhex(row["scaled_by"]) == resolved.scaled_by
            assert row["unreachable"] is resolved.unreachable
            assert float.fromhex(row["power_total"]) == pytest.approx(resolved.power_total + budget.RIDER_SURCHARGE)
            twin_effects = [item.model_dump(by_alias=True, mode="json") for item in resolved.effects]
            assert _without_type(row["effects"]) == _without_type(twin_effects)
            assert {item["damage_type"] for item in row["effects"]} == {effect.damage_type}

    def test_a_row_is_unreachable_exactly_under_the_surcharge_plus_the_neutral_price(self) -> None:
        unreachable: set[tuple[str, int, float]] = set()
        for (fixture_id, tier), golden in _post_rider_goldens().items():
            neutral = budget.normalize_effect(budget.scale_toward_neutral(_rider_fixture(fixture_id), 0.0), tier=tier)
            frozen = _frozen_rider_row(fixture_id, tier)["resolutions"]
            for allowance in BUDGETS:
                is_unreachable = golden["resolutions"][str(allowance)]["unreachable"]
                assert is_unreachable is (allowance < budget.RIDER_SURCHARGE + neutral)
                assert frozen[str(allowance)]["unreachable"] is False
                if is_unreachable:
                    unreachable.add((fixture_id, tier, allowance))

        assert unreachable == RIDER_NEWLY_UNREACHABLE
        assert len(RIDER_NEWLY_UNREACHABLE) == 16

    def test_the_contract_upper_bound_shape_is_priced_though_outside_the_clamps(self) -> None:
        """``effect/14`` is contract-valid and clamp-illegal; ``resolve_budget`` prices it regardless."""
        shape = _the_shape("effect/14_shape_at_upper_bounds")
        assert (shape.radius, shape.intensity, shape.duration_ticks) == (12, 100, 14000)

        golden = _post_rider_goldens()[("effect/14_shape_at_upper_bounds", 0)]

        assert float.fromhex(golden["normalized"][0]) == pytest.approx(16.0)
        assert golden["resolutions"]["3.5"]["unreachable"] is False

    @pytest.mark.parametrize("fixture_id", RIDER_IDS)
    def test_the_two_tier_rows_agree_apart_from_the_tier(self, fixture_id: str) -> None:
        goldens = _post_rider_goldens()
        low = {key: value for key, value in goldens[(fixture_id, 0)].items() if key != "tier"}
        high = {key: value for key, value in goldens[(fixture_id, 3)].items() if key != "tier"}

        assert low == high


def test_the_hold_fractions_behind_the_goldens_are_pinned() -> None:
    """The one sim-to-fraction pin (Decisions R-C), read off the live sim at every tier."""
    live: dict[str, dict[int, tuple[str, str, str, str]]] = {}
    for fixture_id in CONDITIONAL_IDS:
        for index, effect in _whens(load_recorded_effects()[fixture_id]):
            assert effect.when is not None
            if not modeled.is_modeled(effect.when):
                continue
            t0, t1, t2, t3 = (check.hold_fraction(effect.when, tier).hex() for tier in range(4))
            live.setdefault(fixture_id, {})[index] = (t0, t1, t2, t3)

    assert live == EXPECTED_HOLD_FRACTIONS


def test_the_unexercised_last_verbs_class_is_read_off_the_pin() -> None:
    """Of the 12 ``last_verbs`` fixtures, those carrying a ``last_verbs`` effect no shipped bot holds at any tier.

    Read from ``EXPECTED_HOLD_FRACTIONS``, so it moves only when the pin does;
    the count is the one the PR body reports (Decisions R-A).
    """
    recorded = load_recorded_effects()
    zero = _NEVER[0]
    unexercised = {
        fixture_id
        for fixture_id in LAST_VERBS_IDS
        for index, fractions in EXPECTED_HOLD_FRACTIONS.get(fixture_id, {}).items()
        if _reads_last_verbs(_when_effect(recorded, fixture_id, index)) and set(fractions) == {zero}
    }

    assert unexercised == {
        "invention/4bf6d9c3d903fc28",
        "sweep/A-2/capture",
        "sweep/B-1/capture",
        "sweep/B-2/rerun-1024",
        "sweep/B-3/capture",
        "sweep/C-1/capture",
        "sweep/C-2/capture",
        "sweep/C-3/capture",
    }


def _when_effect(recorded: dict[str, list[Effect]], fixture_id: str, index: int) -> SimpleEffect | AuraEffect:
    effect = recorded[fixture_id][index]
    assert isinstance(effect, SimpleEffect | AuraEffect)
    return effect


def test_newly_unreachable_rows_are_pinned() -> None:
    """Decisions R-D: full pricing can newly resolve ``unreachable``; the count is the PR body's."""
    old = _goldens()
    newly = {
        (fixture_id, tier, allowance)
        for (fixture_id, tier), row in _post_a5_goldens().items()
        for allowance in BUDGETS
        if row["resolutions"][str(allowance)]["unreachable"]
        and not old[fixture_id]["resolutions"][str(allowance)]["unreachable"]
    }

    assert newly == NEWLY_UNREACHABLE
    assert ("effect/06_aura", 0, 0.5) in newly


def _in_turns(row: dict[str, Any]) -> dict[str, Any]:
    """A frozen row with every millisecond ``effects[].duration`` read as ``{"turns": ceil(ms / 700)}``."""
    converted: dict[str, Any] = json.loads(json.dumps(row))
    for resolution in converted["resolutions"].values():
        for effect in resolution["effects"]:
            if isinstance(effect.get("duration"), int):
                effect["duration"] = {"turns": ms_to_turns(effect["duration"])}
    return converted


def _without_id_and_durations(row: dict[str, Any]) -> dict[str, Any]:
    stripped: dict[str, Any] = json.loads(json.dumps(row))
    del stripped["id"]
    for resolution in stripped["resolutions"].values():
        for effect in resolution["effects"]:
            effect.pop("duration", None)
    return stripped


class TestTimeInTurnsPostA6:
    """RFC 0012 A6 (proposal D-TICKS): what turns moved, read against the frozen rows where one exists."""

    @pytest.mark.parametrize("tier", POST_A5_TIERS)
    @pytest.mark.parametrize("fixture_id", POST_A6_IDS)
    def test_an_a6_fixture_prices_as_its_post_a6_golden(
        self, post_a6_rows: dict[tuple[str, int], dict[str, Any]], fixture_id: str, tier: int
    ) -> None:
        assert post_a6_rows[(fixture_id, tier)] == _post_a6_goldens()[(fixture_id, tier)]

    @pytest.mark.parametrize("tier", POST_A5_TIERS)
    @pytest.mark.parametrize("fixture_id", DURATION_ONLY_IDS)
    def test_a_millisecond_duration_fixture_prices_as_its_frozen_row(
        self, post_a6_rows: dict[tuple[str, int], dict[str, Any]], fixture_id: str, tier: int
    ) -> None:
        """Acceptance 3: only ``effects[].duration`` differs, and it is the frozen milliseconds in turns."""
        frozen = _post_a5_goldens()[(fixture_id, tier)]
        fresh = post_a6_rows[(fixture_id, tier)]

        assert fresh["normalized"] == frozen["normalized"]
        for allowance in BUDGETS:
            for field in ("scaled_by", "power_total", "unreachable"):
                assert fresh["resolutions"][str(allowance)][field] == frozen["resolutions"][str(allowance)][field]
        assert fresh != frozen
        assert fresh == _in_turns(frozen)

    @pytest.mark.parametrize("tier", POST_A5_TIERS)
    @pytest.mark.parametrize("fixture_id", CHAIN_IDS)
    def test_every_effect_but_the_chain_prices_as_its_frozen_row(self, fixture_id: str, tier: int) -> None:
        effects = load_recorded_effects()[fixture_id]
        old = _old_row(fixture_id, tier)["normalized"]
        new = _post_a6_goldens()[(fixture_id, tier)]["normalized"]
        chains = [index for index, effect in enumerate(effects) if isinstance(effect, ChainEffect)]

        assert chains
        assert [new[i] for i in range(len(effects)) if i not in chains] == [
            old[i] for i in range(len(effects)) if i not in chains
        ]
        for index in chains:
            chain = effects[index]
            assert isinstance(chain, ChainEffect)
            assert float.fromhex(new[index]) == pytest.approx(0.4 + 0.8 * chain.window_turns / 3)

    @pytest.mark.parametrize("tier", POST_A5_TIERS)
    @pytest.mark.parametrize(("fixture_id", "turns"), list(zip(POST_A6_ONLY_IDS, (3, 100), strict=True)))
    def test_a_duration_fixture_prices_at_the_timed_discount_of_its_instant_twin(
        self, fixture_id: str, turns: int, tier: int
    ) -> None:
        """No pre-A6 golden exists for these two, so the formula is the pin: the turn count is unpriced."""
        golden = _post_a6_goldens()[(fixture_id, tier)]
        (effect,) = load_recorded_effects()[fixture_id]
        instant = effect.model_copy(update={"duration": "instant"})

        assert float.fromhex(golden["normalized"][0]) == pytest.approx(
            budget.TIMED_DISCOUNT * budget.normalize_effect(instant, tier=tier)
        )
        for resolution in golden["resolutions"].values():
            assert [effect["duration"] for effect in resolution["effects"]] == [{"turns": turns}]

    @pytest.mark.parametrize("tier", POST_A5_TIERS)
    def test_the_two_duration_fixtures_agree_apart_from_id_and_duration(self, tier: int) -> None:
        three, hundred = (_post_a6_goldens()[(fixture_id, tier)] for fixture_id in POST_A6_ONLY_IDS)

        assert _without_id_and_durations(three) == _without_id_and_durations(hundred)


def test_chain_newly_unreachable_rows_are_pinned() -> None:
    """RFC 0012 A6: a chain's neutral rose 0.453 -> 0.667, so a chain skill can newly resolve unreachable.

    The old verdict is the post_a5 row for a conditional id and the pre-netting
    row for the rest; the count is the PR body's. Nothing goes the other way:
    every chain's neutral price rose, and no other effect's price moved.
    """
    new = _post_a6_goldens()
    flipped = {
        (fixture_id, tier, allowance, new_verdict)
        for fixture_id in CHAIN_IDS
        for tier in POST_A5_TIERS
        for allowance in BUDGETS
        if (new_verdict := new[(fixture_id, tier)]["resolutions"][str(allowance)]["unreachable"])
        != _old_row(fixture_id, tier)["resolutions"][str(allowance)]["unreachable"]
    }
    newly = {(fixture_id, tier, allowance) for fixture_id, tier, allowance, verdict in flipped if verdict}
    print("chain newly unreachable:", len(newly), sorted(newly))

    assert newly == CHAIN_NEWLY_UNREACHABLE
    assert newly
    assert len(newly) == len(flipped), "no chain row became reachable"


def test_a_reply_that_is_not_bare_json_text_is_skipped_even_upgraded() -> None:
    """The sweep loader upgrades a reply before reading it; a fenced or missing reply is still no draft."""
    chain = {"form": "chain", "from": "dodge", "to": "strike", "window_ms": 600}
    fenced = "```json\n" + json.dumps({"effects": [chain]}) + "\n```"

    assert _effects_of_reply(None) is None
    assert _effects_of_reply(upgrade_legacy_reply(fenced)) is None
    assert _effects_of_reply(upgrade_legacy_reply(json.dumps({"effects": [chain]}))) == [
        ChainEffect.model_validate({"form": "chain", "from": "dodge", "to": "strike", "window_turns": 1})
    ]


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

    assert budget.power_total(effects, tier=None) == 0.0
    for allowance in BUDGETS:
        resolution = budget.resolve_budget(effects, allowance, tier=None)

        assert resolution.scaled_by == 1.0
        assert resolution.power_total == 0.0
        assert resolution.unreachable is False
        assert resolution.effects == effects
