"""The aggregate and the report over evaluation rows (#659).

Rows here are built by hand or read from the committed 2026-10-05 capture; no
test reaches a model (D-LLM). Synthetic offer and play-export rows exercise
those sections' formats only and are never presented as evidence.
"""

from __future__ import annotations

import inspect
import json
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any

import pytest

from isekai_oracle.balance import check
from isekai_oracle.contract.effect import Effect
from isekai_oracle.core.config import Settings, settings
from isekai_oracle.invention import evaluation, evaluation_report, evaluation_stats, evaluation_traits, service
from isekai_oracle.invention.client import SKILL_MODEL_OPTIONS
from isekai_oracle.invention.evaluation import Scrubber
from isekai_oracle.invention.evaluation_report import (
    BATCH_DEADLINE_S,
    aggregate,
    near_duplicate,
    offer_metrics,
    skill_signature,
)
from isekai_oracle.skills.budget import compute_budget
from isekai_oracle.tests.helpers.contract_fixtures import doc_fixture
from isekai_oracle.tests.helpers.effects import (
    make_aura,
    make_chain,
    make_convert,
    make_shape,
    make_simple,
    make_skill_doc,
)
from isekai_oracle.tests.helpers.evaluation_rows import (
    IDENTITY,
    IPV4,
    MOTIF_A,
    MOTIF_B,
    engine_rejected,
    judged_row,
    named,
    offer_row,
    walk_keys,
)
from isekai_oracle.tests.helpers.invention import verdict
from isekai_oracle.tests.helpers.legacy_effects import upgrade_legacy_rows

REPO_ROOT = Path(__file__).resolve().parents[5]
CAPTURE = REPO_ROOT / "docs" / "evaluations" / "2026-10-05-completion-budget" / "capture.jsonl"
ADDRESS = "192.0.2.10"
BASE_URL = f"http://{ADDRESS}:1234/v1"


class TestStatistics:
    def test_percentile_is_nearest_rank(self) -> None:
        values = [float(value) for value in range(1, 11)]

        assert evaluation_report.percentile(values, 50) == 5.0
        assert evaluation_report.percentile(values, 90) == 9.0
        assert evaluation_report.percentile(values, 95) == 10.0

    def test_percentile_of_nothing_is_none_and_of_one_is_that_one(self) -> None:
        assert evaluation_report.percentile([], 50) is None
        assert evaluation_report.percentile([3.5], 95) == 3.5

    @pytest.mark.parametrize(
        ("passed", "evaluated", "expected"),
        [(0, 9, (0.0, 0.29915)), (9, 9, (0.70085, 1.0)), (3, 10, (0.10779, 0.60322))],
    )
    def test_wilson_interval(self, passed: int, evaluated: int, expected: tuple[float, float]) -> None:
        interval = evaluation_stats.wilson_interval(passed, evaluated)

        assert interval == pytest.approx(list(expected), abs=1e-4)

    def test_wilson_interval_of_nothing_is_none(self) -> None:
        assert evaluation_stats.wilson_interval(0, 0) is None


class TestLayers:
    def test_each_layer_reports_passed_evaluated_and_all_calls(self) -> None:
        agg = aggregate([judged_row(), judged_row(MOTIF_B, balance_accepted=False)])

        for layer in ("generation_schema", "engine", "simulation"):
            overall = agg[layer]["overall"]
            assert {"passed", "evaluated", "rate", "wilson_95", "of_all_calls"} <= set(overall)
            assert overall["of_all_calls"]["calls"] == 2

    def test_layers_are_stratified_by_motif(self) -> None:
        agg = aggregate([judged_row(), judged_row(), judged_row(MOTIF_B, balance_accepted=False)])

        simulation = agg["simulation"]
        assert simulation["overall"]["passed"] == 2
        assert simulation["per_motif"][MOTIF_A]["passed"] == 2
        assert simulation["per_motif"][MOTIF_B]["passed"] == 0
        assert simulation["per_motif"][MOTIF_B]["evaluated"] == 1

    def test_an_engine_rejection_never_raises_engine_or_balance_counts(self) -> None:
        agg = aggregate([engine_rejected()])

        assert agg["generation_schema"]["overall"]["passed"] == 1
        assert agg["engine"]["overall"] == agg["engine"]["overall"] | {"passed": 0, "evaluated": 1}
        assert agg["simulation"]["overall"]["evaluated"] == 0
        assert agg["simulation"]["overall"]["rate"] is None


def _denominator_rows() -> list[dict[str, Any]]:
    return [
        judged_row(seconds=20.0),
        judged_row(
            transport_completed=False,
            seconds=0.001,
            finish_reason=None,
            usage=None,
            prompt_tokens=None,
            completion_tokens=None,
            tokens_per_second=None,
        ),
        {
            "motif_id": MOTIF_A,
            "transport_completed": False,
            "reply_received": False,
            "timed_out": True,
            "seconds": 900.0,
        },
        {
            "motif_id": MOTIF_A,
            "transport_completed": True,
            "reply_received": False,
            "error_type": "ModelOutputError",
            "finish_reason": "length",
            "usage": {"prompt_tokens": 100, "completion_tokens": 512},
            "completion_tokens": 512,
            "tokens_per_second": 9.0,
            "seconds": 30.0,
        },
        {
            "motif_id": MOTIF_A,
            "response": "{}",
            "generation_schema_valid": False,
            "parse_ok": True,
            "engine_accepted": False,
        },
        judged_row(
            source="play-export",
            outcome="ok",
            seconds=12.5,
            finish_reason=None,
            usage=None,
            prompt_tokens=None,
            completion_tokens=None,
            tokens_per_second=None,
        ),
    ]


class TestDenominators:
    """Each figure names its denominator (R9, R31)."""

    def test_latency_uses_transport_completed_rows_only(self) -> None:
        latency = aggregate(_denominator_rows())["latency"]["overall"]

        assert latency["n"] == 3
        assert latency["max"] == 30.0
        assert latency["p50"] == 20.0

    def test_finish_reasons_and_tokens_count_only_recorded_values(self) -> None:
        transport = aggregate(_denominator_rows())["transport"]

        assert transport["finish_reasons"]["counts"] == {"stop": 1, "length": 1}
        assert transport["finish_reasons"]["unrecorded"] == 4
        assert transport["tokens"]["n"] == 2
        assert transport["tokens"]["completion_tokens"] == 562
        assert transport["tokens"]["unrecorded"] == 4
        assert transport["tokens_per_second"]["n"] == 2
        assert transport["tokens_per_second"]["unrecorded"] == 4

    def test_layer_denominators_use_received_replies(self) -> None:
        agg = aggregate(_denominator_rows())

        assert agg["generation_schema"]["overall"]["evaluated"] == 4
        assert agg["generation_schema"]["overall"]["of_all_calls"]["calls"] == 6
        assert agg["engine"]["overall"]["evaluated"] == 4
        assert agg["simulation"]["overall"]["evaluated"] == 3

    def test_no_reply_is_split_and_never_a_schema_failure(self) -> None:
        transport = aggregate(_denominator_rows())["transport"]

        assert transport["no_reply"] == {"count": 2, "no_usable_reply": 1, "transport_failure": 1}
        assert transport["reply_received"] == 4
        assert transport["transport_completed"] == 3

    def test_a_legacy_row_without_reply_received_is_read_from_its_response(self) -> None:
        legacy = {"motif_id": MOTIF_A, "response": "{}", "generation_schema_valid": True, "parse_ok": False}
        partial = {"motif_id": MOTIF_A, "partial_response": "{", "error_type": "ModelOutputError"}

        transport = aggregate([legacy, partial])["transport"]

        assert transport["reply_received"] == 1
        assert transport["no_reply"]["no_usable_reply"] == 1


class TestMalformedLabel:
    """The DB stores two different failures as ``malformed`` and cannot separate them (R20)."""

    ROWS = (
        {"source": "play-export", "outcome": "malformed", "reply_received": False, "transport_completed": True},
        {"source": "play-export", "outcome": "malformed", "reply_received": False, "transport_completed": True},
    )

    def test_both_shapes_land_in_one_labelled_bucket(self) -> None:
        agg = aggregate(
            [dict(row, response=text) for row, text in zip(self.ROWS, ['{"name": "Trunc', "no json"], strict=True)]
        )

        assert agg["play_export"]["malformed"] == {"count": 2, "label": evaluation_report.MALFORMED_LABEL}
        assert agg["transport"]["no_reply"]["no_usable_reply"] == 2

    def test_the_label_names_both_possibilities_and_no_production_claim(self) -> None:
        label = evaluation_report.MALFORMED_LABEL

        assert "ModelOutputError" in label
        assert "did not parse" in label
        assert "cannot tell" in label
        assert "never judged" not in label

    def test_the_report_prints_the_label_before_the_count(self) -> None:
        report = evaluation_report.render_markdown(aggregate([dict(row) for row in self.ROWS]))

        section = report.split("## Play export", 1)[1]
        assert section.index(evaluation_report.MALFORMED_LABEL) < section.index("malformed rows: 2")


def _forms_row(effects: Sequence[Effect], **keys: object) -> dict[str, Any]:
    return judged_row() | evaluation.shape_counts(make_skill_doc(effects)) | keys


class TestEffectForms:
    def test_effects_are_counted_per_form_and_by_what_balance_reads(self) -> None:
        rows = [
            _forms_row(
                [make_simple(), make_chain()],
                balance_effects_interpreted=1,
                balance_effects_condition_ignored=0,
                balance_effects_condition_unmodeled=0,
                balance_effects_form_ignored=1,
            ),
            _forms_row(
                [make_simple(when={"field": "hp_pct", "op": "lt", "value": 40}), make_convert(), make_aura()],
                balance_effects_interpreted=1,
                balance_effects_condition_ignored=1,
                balance_effects_condition_unmodeled=0,
                balance_effects_form_ignored=2,
            ),
            _forms_row(
                [make_simple(when={"field": "terrain", "op": "eq", "value": "heat"})],
                balance_effects_interpreted=1,
                balance_effects_condition_ignored=1,
                balance_effects_condition_unmodeled=1,
                balance_effects_form_ignored=0,
            ),
        ]

        forms = aggregate(rows)["effect_forms"]

        assert forms["effects_by_form"] == {"simple": 3, "chain": 1, "convert": 1, "aura": 1}
        assert forms["rows_with_form"] == {"simple": 3, "chain": 1, "convert": 1, "aura": 1}
        assert forms["balance_effects_seen"] == 6
        assert forms["balance_interpreted"] == 3
        assert forms["balance_condition_ignored"] == 2
        assert forms["balance_condition_unmodeled"] == 1
        assert forms["balance_form_ignored"] == 3
        assert forms["balance_not_interpreted"] == 0

    def test_a_shape_is_counted_as_its_own_form(self) -> None:
        """RFC 0012 A7: a shape is a fifth form and is never interpreted by balance."""
        rows = [
            _forms_row(
                [make_simple(), make_shape(), make_shape(verb="soothe")],
                balance_effects_interpreted=1,
                balance_effects_condition_ignored=0,
                balance_effects_condition_unmodeled=0,
                balance_effects_form_ignored=2,
            ),
            _forms_row(
                [make_simple()],
                balance_effects_interpreted=1,
                balance_effects_condition_ignored=0,
                balance_effects_condition_unmodeled=0,
                balance_effects_form_ignored=0,
            ),
        ]

        forms = aggregate(rows)["effect_forms"]

        assert forms["effects_by_form"] == {"simple": 2, "shape": 2}
        assert forms["rows_with_form"] == {"simple": 2, "shape": 1}
        assert forms["balance_form_ignored"] == 2
        assert "simulator" in forms

    def test_a_row_from_before_a5_counts_no_unmodeled_condition(self) -> None:
        """Committed pre-A5 rows carry no ``balance_effects_condition_unmodeled``; they read as zero."""
        rows = [
            _forms_row(
                [make_simple(when={"field": "hp_pct", "op": "lt", "value": 40})],
                balance_effects_interpreted=1,
                balance_effects_condition_ignored=1,
                balance_effects_form_ignored=0,
            )
        ]

        forms = aggregate(rows)["effect_forms"]

        assert forms["balance_condition_ignored"] == 1
        assert forms["balance_condition_unmodeled"] == 0

    def test_the_report_no_longer_says_when_is_ignored_wholesale(self) -> None:
        """D-NET (ARCHITECTURE.md): a modeled ``when`` is evaluated per round."""
        prose = " ".join([evaluation_report.SIMULATOR_NOTE, *evaluation_report.NOT_CLAIMED])

        assert "when and duration are ignored" not in prose
        assert "It ignores when and duration" not in prose
        assert "applied always" in evaluation_report.SIMULATOR_NOTE
        assert "unmodeled" in evaluation_report.SIMULATOR_NOTE

    def test_the_forms_section_labels_carried_and_unmodeled_conditions(self) -> None:
        rows = [
            _forms_row(
                [make_simple(when={"field": "terrain", "op": "eq", "value": "heat"})],
                balance_effects_interpreted=1,
                balance_effects_condition_ignored=1,
                balance_effects_condition_unmodeled=1,
                balance_effects_form_ignored=0,
            )
        ]

        report = evaluation_report.render_markdown(aggregate(rows))

        assert "condition carried on 1, unmodeled and applied always on 1" in report


def _typed_rows() -> list[dict[str, Any]]:
    """A typed row the engine rejects, a typed row balance accepts, an untyped row, and a row from before A3."""
    return [
        engine_rejected(motif_id=MOTIF_A, typed_effect_count=1, typed_effect_types={"heat": 1}),
        judged_row(MOTIF_A, typed_effect_count=2, typed_effect_types={"heat": 1, "shock": 1}),
        judged_row(MOTIF_B, typed_effect_count=0, typed_effect_types={}),
        judged_row(MOTIF_B),
    ]


class TestTypedEffects:
    """RFC 0012 A3: the typed-effect rate at each rubric layer, from the two judge keys."""

    def test_each_layer_counts_typed_rows_over_rows_with_a_recorded_count(self) -> None:
        block = aggregate(_typed_rows())["typed_effects"]

        assert block["not_recorded"] == 1
        schema, engine, simulation = (
            block[layer]["overall"] for layer in ("generation_schema", "engine", "simulation")
        )
        assert (schema["passed"], schema["evaluated"]) == (2, 3)
        assert (engine["passed"], engine["evaluated"]) == (2, 3)
        assert (simulation["passed"], simulation["evaluated"]) == (1, 2)
        assert schema["rate"] == pytest.approx(2 / 3)
        assert simulation["rate"] == pytest.approx(0.5)
        assert schema["wilson_95"] == evaluation_stats.wilson_interval(2, 3)
        assert simulation["wilson_95"] == evaluation_stats.wilson_interval(1, 2)
        assert schema["of_all_calls"]["calls"] == 4

    def test_rates_are_stratified_by_motif(self) -> None:
        per_motif = aggregate(_typed_rows())["typed_effects"]["simulation"]["per_motif"]

        assert (per_motif[MOTIF_A]["passed"], per_motif[MOTIF_A]["evaluated"]) == (1, 1)
        assert (per_motif[MOTIF_B]["passed"], per_motif[MOTIF_B]["evaluated"]) == (0, 1)

    def test_effects_are_counted_by_type(self) -> None:
        assert aggregate(_typed_rows())["typed_effects"]["by_type"] == {"heat": 2, "shock": 1}

    def test_rows_without_the_keys_are_not_recorded_never_zero(self) -> None:
        block = aggregate([judged_row(), judged_row(MOTIF_B)])["typed_effects"]

        assert block["not_recorded"] == 2
        assert block["generation_schema"]["overall"]["evaluated"] == 0
        assert block["generation_schema"]["overall"]["rate"] is None
        assert block["by_type"] == {}

    def test_the_report_has_a_typed_effects_section(self) -> None:
        report = evaluation_report.render_markdown(aggregate(_typed_rows()))
        section = report.split("## Typed effects\n", 1)[1].split("\n\n## ", 1)[0]

        assert "2/3 evaluated" in section
        assert "1/2 evaluated" in section
        assert "not recorded: 1" in section
        assert "heat 2, shock 1" in section
        assert evaluation_report.TYPED_EFFECTS_NOTE in section
        assert "a shape is not a typed effect" in evaluation_report.TYPED_EFFECTS_NOTE
        assert "shape:<verb>:<damage_type>" in evaluation_report.TYPED_EFFECTS_NOTE

    def test_the_simulator_note_says_how_the_sim_reads_a_type(self) -> None:
        note = evaluation_report.SIMULATOR_NOTE

        assert "damage_type" in note
        assert "verb.strike.power" in note
        assert "#700" in note
        assert "chain, convert, aura and shape effects are never interpreted" in note
        assert "A shape's damage_type is not read by the simulator and is not counted as a typed effect." in note
        assert "rider" in note


def _trait_rows() -> list[dict[str, Any]]:
    """A balanced row with every trait, an engine rejection, and a row from before E1."""
    return [
        judged_row(
            MOTIF_A,
            typed_effect_count=1,
            condition_count=1,
            drawback_effect_count=1,
            balance_unmodeled=True,
        ),
        engine_rejected(motif_id=MOTIF_A, typed_effect_count=0, condition_count=0, drawback_effect_count=0),
        judged_row(MOTIF_B),
    ]


def _traits_section(agg: Mapping[str, Any]) -> str:
    report = evaluation_report.render_markdown(agg)
    return report.split("## Skill traits\n", 1)[1].split("\n\n## ", 1)[0]


class TestSkillTraits:
    """RFC 0012 E1: the traits block of the aggregate and its report section."""

    def test_the_aggregate_carries_the_traits_block_after_typed_effects(self) -> None:
        agg = aggregate(_trait_rows())

        keys = list(agg)
        assert keys.index("traits") == keys.index("typed_effects") + 1
        traits = agg["traits"]
        assert set(traits) == {
            "note",
            "strata",
            "balance_split",
            "dominant_with_condition",
            "offer_candidates",
            "offer_choice",
        }
        assert list(traits["strata"]) == [
            "schema_valid",
            "engine_valid",
            "balanced",
            "balanced_non_inert",
            "granted_in_play",
        ]
        assert traits["note"] == evaluation_traits.TRAITS_NOTE

    def test_the_schema_version_is_still_one(self) -> None:
        assert aggregate(_trait_rows())["schema_version"] == 1
        assert evaluation_report.SCHEMA_VERSION == 1

    def test_the_traits_block_carries_no_identity_key(self) -> None:
        keys = set(walk_keys(aggregate(_trait_rows())["traits"]))

        assert not {"response", "actor", "player", "skill_json"} & keys

    def test_the_report_has_a_traits_section_after_typed_effects(self) -> None:
        report = evaluation_report.render_markdown(aggregate(_trait_rows()))

        assert report.index("## Typed effects") < report.index("## Skill traits") < report.index("## Latency")

    def test_the_section_prints_the_note_and_unmodeled_na_on_schema_valid(self) -> None:
        section = _traits_section(aggregate(_trait_rows()))

        assert evaluation_traits.TRAITS_NOTE in section
        assert evaluation_traits.UNMODELED_NA in section
        assert "### Implemented-or-reachable (proxy)" in section

    def test_a_sweep_input_prints_granted_na(self) -> None:
        section = _traits_section(aggregate(_trait_rows()))

        assert evaluation_traits.GRANTED_NA in section
        assert evaluation_traits.GRANTED_LABEL in section

    def test_a_play_input_prints_the_granted_block(self) -> None:
        rows = [
            judged_row(job_status="granted", final_attempt=True, typed_effect_count=0, condition_count=1),
            judged_row(job_status="declined", final_attempt=True),
        ]

        section = _traits_section(aggregate(rows))
        granted = section.split("### Implemented-or-reachable (proxy)", 1)[1]

        assert evaluation_traits.GRANTED_LABEL in granted
        assert evaluation_traits.GRANTED_NA not in granted
        assert "rows: 1; engine_ok: 1" in granted
        assert "conditioned: 1/1 evaluated" in granted
        assert "not recorded 1" in granted

    def test_not_claimed_names_the_traits_and_the_proxy(self) -> None:
        sentence = evaluation_report.NOT_CLAIMED[-1]

        assert evaluation_report.NOT_CLAIMED[0] == (
            "Nothing here shows a skill is implemented, reachable in play, or useful in play: those layers are not "
            "measured."
        )
        assert "simulator-measurable result, not gameplay usefulness" in sentence
        assert "proxy for implemented-or-reachable" in sentence
        assert aggregate([])["not_claimed"][-1] == sentence


class TestFlavorAtCap:
    """#767: the share of parsed replies whose flavor reached the schema cap, from the one judge key."""

    @staticmethod
    def _rows() -> list[dict[str, Any]]:
        return [
            judged_row(MOTIF_A, flavor_at_cap=True),
            judged_row(MOTIF_A, flavor_at_cap=False),
            judged_row(MOTIF_B, flavor_at_cap=False),
            judged_row(MOTIF_B),
            judged_row(MOTIF_B, flavor_at_cap=None),
            {"motif_id": MOTIF_A, "response": "nope", "generation_schema_valid": False, "parse_ok": False},
        ]

    def test_the_rate_counts_only_parsed_rows_that_recorded_a_boolean(self) -> None:
        rate = aggregate(self._rows())["engine"]["flavor_at_cap"]

        assert (rate["passed"], rate["evaluated"]) == (1, 3)
        assert rate["rate"] == pytest.approx(1 / 3)
        assert rate["wilson_95"] == evaluation_stats.wilson_interval(1, 3)
        assert rate["of_all_calls"]["calls"] == 6

    def test_rows_without_the_key_are_not_recorded_never_zero(self) -> None:
        rate = aggregate([judged_row(), judged_row(MOTIF_B, flavor_at_cap=None)])["engine"]["flavor_at_cap"]

        assert rate["evaluated"] == 0
        assert rate["passed"] == 0
        assert rate["rate"] is None

    def test_the_report_has_the_line_and_the_note(self) -> None:
        report = evaluation_report.render_markdown(aggregate(self._rows()))
        section = report.split("## Engine contract\n", 1)[1].split("\n\n## ", 1)[0]

        assert "- flavor at the cap (a possible cut-off): 1/3 evaluated, rate 0.3333" in section
        assert "of all calls" in section
        assert f"- {evaluation_report.FLAVOR_CAP_NOTE}" in section
        assert "not proof of a cut" in evaluation_report.FLAVOR_CAP_NOTE
        assert "never zero" in evaluation_report.FLAVOR_CAP_NOTE

    def test_the_schema_version_is_unchanged(self) -> None:
        assert aggregate(self._rows())["schema_version"] == 1


def _power_rows() -> list[dict[str, Any]]:
    return [
        judged_row(engine_power_total=0.4, engine_budget=1.5, engine_scaled_by=1.0),
        judged_row(engine_power_total=1.2, engine_budget=1.5, engine_scaled_by=1.0),
        judged_row(engine_power_total=1.9, engine_budget=2.0, engine_scaled_by=0.6),
        engine_rejected(),
        engine_rejected(engine_power_total=2.3, engine_scaled_by=0.0, engine_errors={"budget_unreachable": ["e"]}),
        {"motif_id": MOTIF_A, "response": "nope", "generation_schema_valid": False, "parse_ok": False},
    ]


class TestEnginePowerSpread:
    """Power is spread over accepted rows only; rejections are counted by code (R27)."""

    def test_the_spread_is_over_accepted_rows(self) -> None:
        engine = aggregate(_power_rows())["engine"]

        assert engine["power_total"] == {"n": 3, "min": 0.4, "median": 1.2, "max": 1.9}

    def test_rejections_are_counted_by_code(self) -> None:
        engine = aggregate(_power_rows())["engine"]

        assert engine["rejected_by_code"] == {"schema": 1, "budget_unreachable": 1}
        assert engine["parse_failed"] == 1

    def test_the_scaled_share_is_beside_it(self) -> None:
        scaled = aggregate(_power_rows())["engine"]["scaled_by"]

        assert scaled["n"] == 3
        assert scaled["below_one"] == 1
        assert scaled["share_below_one"] == pytest.approx(1 / 3)
        assert scaled["min"] == 0.6
        assert scaled["median"] == 1.0

    def test_an_accepted_zero_power_row_is_in_the_spread(self) -> None:
        engine = aggregate([*_power_rows(), judged_row(engine_power_total=0.0)])["engine"]

        assert engine["power_total"]["n"] == 4
        assert engine["power_total"]["min"] == 0.0

    def test_the_report_says_what_the_total_is_bounded_by(self) -> None:
        report = evaluation_report.render_markdown(aggregate(_power_rows()))

        assert evaluation_report.POWER_NOTE in report
        assert "compute_budget(tier, lineage_depth)" in evaluation_report.POWER_NOTE


def test_committed_capture_power_within_budget() -> None:
    rows = evaluation.rejudge_rows(upgrade_legacy_rows(evaluation.read_rows(CAPTURE)))
    accepted = [row for row in rows if row.get("engine_accepted")]

    assert accepted
    for row in accepted:
        assert row["engine_budget"] == compute_budget(1, len(row["lineage"]))
        assert row["engine_power_total"] <= row["engine_budget"] + 1e-9
    assert {len(row["lineage"]) for row in accepted} == {0, 2}


class TestSimulation:
    def test_harsher_rates_count_each_row_once(self) -> None:
        harsher = service.harsher_verdict(verdict(check.DOMINANT, 0.4), verdict(check.HARMFUL, -0.1)).code
        rows = [
            judged_row(),
            judged_row(
                balance_accepted=False,
                balance_code=check.HARMFUL,
                balance_tier_codes=[check.ACCEPTED, check.HARMFUL],
                balance_harmful=True,
                balance_delta=-0.1,
            ),
            judged_row(
                balance_accepted=False,
                balance_code=harsher,
                balance_tier_codes=[check.DOMINANT, check.HARMFUL],
                balance_dominant=harsher == check.DOMINANT,
                balance_harmful=harsher == check.HARMFUL,
                balance_delta=0.4,
            ),
        ]

        simulation = aggregate(rows)["simulation"]

        dominant = simulation["dominant_rate"]["overall"]["passed"]
        harmful = simulation["harmful_rate"]["overall"]["passed"]
        assert dominant + harmful == 2
        assert simulation["dominant_rate"]["overall"]["evaluated"] == 3
        assert simulation["tier_codes"] == {
            "earned_tier": {check.ACCEPTED: 2, check.DOMINANT: 1},
            "deeper_tier": {check.ACCEPTED: 1, check.HARMFUL: 2},
        }

    def test_the_delta_spread_and_inert_passes(self) -> None:
        rows = [judged_row(balance_delta=0.0, balance_inert_pass=True), judged_row(balance_delta=0.1)]

        simulation = aggregate(rows)["simulation"]

        assert simulation["delta"] == {"n": 2, "min": 0.0, "median": 0.05, "max": 0.1}
        assert simulation["inert_passes"] == 1


def _input_rows() -> list[dict[str, Any]]:
    return [
        judged_row(case="A-1", request_options={"max_tokens": 512}, phase="capture", widening="more effects"),
        judged_row(case="B-2", request_options={"max_tokens": 512}, phase="capture", widening="more effects"),
        judged_row(case="B-2", request_options={"max_tokens": 1024}, phase="rerun-1024"),
        {k: v for k, v in judged_row(case="C-1", phase="capture").items() if k != "request_options"},
    ]


class TestInputBlock:
    """The conditions of the sample, read off the rows (R30)."""

    def test_caps_phases_widening_and_duplicate_names(self) -> None:
        block = aggregate(_input_rows())["input"]

        assert block["request_max_tokens"] == {"512": 2, "1024": 1, evaluation.NOT_RECORDED: 1}
        assert block["phases"] == {"capture": 3, "rerun-1024": 1}
        assert block["widened_rows"] == 2
        assert block["duplicate_case_names"] == {"B-2": {"count": 2, "phases": ["capture", "rerun-1024"]}}
        assert block["production_max_tokens"] == SKILL_MODEL_OPTIONS["max_tokens"]
        assert block["differs_from_production"] is True

    def test_the_report_names_the_conditions_in_one_line(self) -> None:
        labelled = evaluation_report.render_markdown(aggregate(_input_rows(), input_label="#1 harness"))
        unlabelled = evaluation_report.render_markdown(aggregate(_input_rows()))

        cap = SKILL_MODEL_OPTIONS["max_tokens"]
        line = f"This sample reflects the #1 harness conditions, not the production prompt or cap ({cap})."
        assert labelled.count("This sample reflects") == 1
        assert line in labelled
        assert "This sample reflects the recorded harness conditions" in unlabelled

    def test_a_production_shaped_sample_carries_no_conditions_line(self) -> None:
        report = evaluation_report.render_markdown(aggregate([judged_row(), judged_row(MOTIF_B)]))

        assert "This sample reflects" not in report


class TestSkillSignature:
    def test_magnitudes_names_and_conditions_are_ignored(self) -> None:
        first = make_skill_doc([make_simple(value=1.1), make_chain(window_turns=1)], name="One")
        second = make_skill_doc(
            [make_simple(value=1.3, when={"field": "hp_pct", "op": "lt", "value": 40}), make_chain(window_turns=2)],
            name="Two",
        )

        assert skill_signature(first) == skill_signature(second)

    @pytest.mark.parametrize(
        "effects",
        [
            [make_simple(target="verb.dodge.cost", op="add", value=-1.0), make_chain()],
            [make_simple(), make_chain(**{"from": "strike", "to": "dodge"})],
            [make_simple(), make_chain(), make_aura()],
        ],
    )
    def test_a_different_target_chain_or_extra_form_differs(self, effects: list[Effect]) -> None:
        assert skill_signature(make_skill_doc(effects)) != skill_signature(
            make_skill_doc([make_simple(), make_chain()])
        )

    def test_a_shape_facet_is_its_verb_and_type_not_its_magnitudes(self) -> None:
        """RFC 0012 A7: ``shape:<verb>:<damage_type>``."""
        base = make_skill_doc([make_simple(), make_shape()])

        assert "shape:strike:heat" in skill_signature(base)
        assert skill_signature(base) == skill_signature(
            make_skill_doc([make_simple(), make_shape(radius=1, intensity=5, duration_ticks=700)])
        )
        assert skill_signature(base) != skill_signature(make_skill_doc([make_simple(), make_shape(verb="soothe")]))
        assert skill_signature(base) != skill_signature(
            make_skill_doc([make_simple(), make_shape(damage_type="chill")])
        )

    def test_two_shapes_differing_only_in_magnitudes_are_near_duplicates(self) -> None:
        first = make_skill_doc([make_shape()], name="One")

        assert near_duplicate(first, make_skill_doc([make_shape(radius=6)], name="Two")) is True
        assert near_duplicate(first, make_skill_doc([make_shape(verb="block")], name="Two")) is False
        assert near_duplicate(first, make_skill_doc([make_shape(damage_type="shock")], name="Two")) is False

    def test_the_decay_class_is_part_of_it(self) -> None:
        assert skill_signature(make_skill_doc(None, decay_class="fast")) != skill_signature(make_skill_doc(None))


class TestNearDuplicate:
    def test_equal_signature_or_equal_casefolded_name(self) -> None:
        base = make_skill_doc(None, name="Answering Step")

        assert near_duplicate(base, make_skill_doc(None, name="Other")) is True
        assert near_duplicate(base, make_skill_doc([make_aura()], name="answering step")) is True
        assert near_duplicate(base, make_skill_doc([make_aura()], name="Other")) is False

    def test_there_is_no_score_or_threshold(self) -> None:
        assert list(inspect.signature(near_duplicate).parameters) == ["first", "second"]


@pytest.fixture
def default_window(monkeypatch: pytest.MonkeyPatch) -> float:
    """The aggregating process's offer window at its field default, whatever a dev ``.env`` or CI env says."""
    window = float(Settings.model_fields["oracle_offer_deadline_s"].default)
    monkeypatch.setattr(settings, "oracle_offer_deadline_s", window)
    return window


def _offer_section(agg: Mapping[str, Any]) -> str:
    report = evaluation_report.render_markdown(agg)
    return report[report.index("## Offer batches") :]


class TestOfferMetrics:
    """Offer metrics read rows only, never ``Skill`` objects (R38)."""

    def test_counts_over_one_batch(self) -> None:
        current = doc_fixture("skill", "valid", "01_basic.json")
        current_effects_doc = json.dumps({**current, "name": "Fresh Name"})
        rows = [
            offer_row(named([make_aura()], "Lantern Ward")),
            offer_row(named([make_aura()], "Second Ward"), balance_accepted=False),
            offer_row(current_effects_doc),
        ]

        batch = offer_metrics(rows)["per_batch"][0]

        assert batch["requested"] == 3
        assert batch["completed"] == 3
        assert batch["schema_valid"] == 3
        assert batch["engine_accepted"] == 3
        assert batch["balance_accepted"] == 2
        assert batch["deliverable_record"] == 3
        assert batch["deliverable_enforce"] == 2
        assert batch["distinct_deliverable"] == 2
        assert batch["duplicate_pairs"] == 1
        assert batch["name_collisions"] == 0
        assert batch["near_duplicate_of_current"] == 1

    def test_a_name_collision_is_counted(self) -> None:
        rows = [offer_row(named([make_aura()], "Ward")), offer_row(named([make_convert()], "ward"))]

        batch = offer_metrics(rows)["per_batch"][0]

        assert batch["name_collisions"] == 1
        assert batch["duplicate_pairs"] == 1
        assert batch["distinct_deliverable"] == 1

    def test_current_skills_not_recorded_is_never_zero(self) -> None:
        rows = [{k: v for k, v in offer_row(named(None, "A")).items() if k != "existing_stems"}]

        metrics = offer_metrics(rows)

        assert metrics["per_batch"][0]["near_duplicate_of_current"] == evaluation.NOT_RECORDED
        assert metrics["near_duplicate_of_current"] == evaluation.NOT_RECORDED

    def test_the_deadline_is_read_against_the_offer_deadline(self, default_window: float) -> None:
        """Unstamped rows: the window falls back to the aggregating process's setting."""
        late = default_window + 1
        rows = [
            offer_row(named(None, "A"), batch_wall_s=late),
            offer_row(named(None, "B"), offer_key="offer:sweep:0:001", batch=1, batch_wall_s=1.0),
        ]

        metrics = offer_metrics(rows)

        assert metrics["deadline_s"] == default_window
        assert metrics["deadline_hit"] == 1
        assert metrics["batch_wall_s"]["n"] == 2

    def test_exhaustion_is_reported_under_both_gates(self) -> None:
        refused = {"balance_accepted": False}
        rows = [
            offer_row(named(None, "A"), **refused),
            offer_row(named([make_aura()], "B"), **refused),
            offer_row("nope", offer_key="offer:sweep:0:001", batch=1, engine_accepted=False, balance_accepted=None),
        ]

        metrics = offer_metrics(rows)

        first, second = metrics["per_batch"]
        assert (first["exhausted_record"], first["exhausted_enforce"]) == (False, True)
        assert (second["exhausted_record"], second["exhausted_enforce"]) == (True, True)
        assert metrics["exhausted_record"] == 1
        assert metrics["exhausted_enforce"] == 2
        assert "exhausted" not in set(walk_keys(metrics))

    def test_the_gate_note_names_the_production_default(self) -> None:
        note = offer_metrics([])["gate_note"]

        assert Settings.model_fields["balance_gate"].default == "enforce"
        assert "enforce is the production default" in note
        assert "record is a tuning mode" in note

    def test_a_resumed_batch_is_left_out_of_timing(self, default_window: float) -> None:
        rows = [
            offer_row(named(None, "A"), batch_wall_s=default_window + 5, batch_resumed=True),
            offer_row(named(None, "B"), offer_key="offer:sweep:0:001", batch=1, batch_wall_s=3.0),
        ]

        metrics = offer_metrics(rows)

        assert metrics["batch_wall_s"]["n"] == 1
        assert metrics["deadline_hit"] == 0
        assert metrics["resumed_batches"] == 1


class TestOfferWindow:
    """The window a batch is read against is the one it was stamped with, not the reporter's (#663)."""

    def test_a_stamped_window_wins_over_the_process_setting(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 55.0)
        rows = [
            offer_row(named(None, "A"), **{BATCH_DEADLINE_S: 300.0}, batch_wall_s=100.0),
            offer_row(
                named(None, "B"),
                offer_key="offer:sweep:0:001",
                batch=1,
                **{BATCH_DEADLINE_S: 300.0},
                batch_wall_s=301.0,
            ),
        ]

        agg = aggregate(rows)
        metrics = agg["offer"]

        first, second = metrics["per_batch"]
        assert first["deadline_hit"] is False
        assert second["deadline_hit"] is True
        assert metrics["deadline_hit"] == 1
        assert metrics["deadline_s"] == 300.0
        assert metrics["deadline_unstamped"] == 0
        assert "deadline 300.0" in evaluation_report.render_markdown(agg)

    def test_an_unstamped_batch_falls_back_to_the_process_setting(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 120.0)
        rows = [offer_row(named(None, "A"), batch_wall_s=121.0)]

        agg = aggregate(rows)
        metrics = agg["offer"]

        assert metrics["per_batch"][0]["deadline_hit"] is True
        assert metrics["deadline_hit"] == 1
        assert metrics["deadline_s"] == 120.0
        assert metrics["deadline_unstamped"] == 1
        assert evaluation_report.DEADLINE_NOTE in _offer_section(agg)

    def test_mixed_windows_are_all_reported(self, default_window: float) -> None:
        rows = [
            offer_row(named(None, "A"), **{BATCH_DEADLINE_S: default_window}, batch_wall_s=100.0),
            offer_row(
                named(None, "B"),
                offer_key="offer:sweep:0:001",
                batch=1,
                **{BATCH_DEADLINE_S: 300.0},
                batch_wall_s=100.0,
            ),
        ]

        agg = aggregate(rows)
        metrics = agg["offer"]

        assert [batch["deadline_hit"] for batch in metrics["per_batch"]] == [True, False]
        assert metrics["deadline_s"] == [55.0, 300.0]
        assert "55.0, 300.0" in _offer_section(agg)

    def test_a_stamped_batch_beside_a_timed_unstamped_one_reports_both(self, default_window: float) -> None:
        """The unstamped batch was read against the fallback, so that window is reported too."""
        rows = [
            offer_row(named(None, "A"), **{BATCH_DEADLINE_S: 300.0}, batch_wall_s=100.0),
            offer_row(named(None, "B"), offer_key="offer:sweep:0:001", batch=1, batch_wall_s=100.0),
        ]

        metrics = offer_metrics(rows)

        assert [batch["deadline_hit"] for batch in metrics["per_batch"]] == [False, True]
        assert metrics["deadline_s"] == [default_window, 300.0]
        assert metrics["deadline_unstamped"] == 1

    def test_a_stamped_resumed_batch_keeps_its_window_out_of_timing(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 55.0)
        rows = [offer_row(named(None, "A"), **{BATCH_DEADLINE_S: 300.0}, batch_wall_s=400.0, batch_resumed=True)]

        metrics = offer_metrics(rows)

        assert metrics["per_batch"][0]["deadline_hit"] is None
        assert metrics["deadline_hit"] == evaluation.NOT_RECORDED
        assert metrics["batch_wall_s"]["n"] == 0
        assert metrics["deadline_s"] == 300.0

    def test_play_export_offers_are_unstamped_and_untimed(self, default_window: float) -> None:
        exported = {
            key: value
            for key, value in offer_row(named(None, "A"), offer_key="offer-001", source="play-export").items()
            if key != "batch_wall_s"
        }

        metrics = offer_metrics([exported])

        assert metrics["per_batch"][0]["deadline_hit"] is None
        assert metrics["per_batch"][0]["deadline_stamped"] is False
        assert metrics["deadline_unstamped"] == 1
        assert metrics["deadline_s"] == default_window


def test_filtered_final_attempt_has_no_aggregate_key() -> None:
    """A job whose final row a filter dropped contributes nothing offer-level (R36)."""
    dropped = offer_row(
        named(None, "A"), offer_key="offer-001", source="play-export", final_attempt=False, job_status=None
    )
    kept = offer_row(named(None, "B"), offer_key="offer-002", source="play-export", final_attempt=True)

    agg = aggregate([dropped, kept])

    first, second = agg["offer"]["per_batch"]
    assert (first["requested"], first["completed"], first["deliverable_record"]) == (0, 0, 0)
    assert second["requested"] == 1
    assert "final_attempt_filtered" not in agg["play_export"]
    assert "final_attempt_filtered" not in evaluation_report.render_markdown(agg)


class TestOfferLabel:
    """Offer mode is labelled as reproduced rather than driven, in both artifacts (R18)."""

    @pytest.mark.parametrize("rows", [[], [offer_row(named(None, "A"))]])
    def test_the_label_is_always_in_the_aggregate(self, rows: list[dict[str, Any]]) -> None:
        assert aggregate(rows)["offer"]["label"] == evaluation_report.OFFER_LABEL
        assert "reproduced rather than driven" in evaluation_report.OFFER_LABEL

    def test_the_label_opens_the_offer_section(self) -> None:
        report = evaluation_report.render_markdown(aggregate([offer_row(named(None, "A"))]))

        section = report.split("## Offer batches", 1)[1]
        assert section.index(evaluation_report.OFFER_LABEL) < section.index("requested")

    def test_no_offer_rows_says_so(self) -> None:
        report = evaluation_report.render_markdown(aggregate([judged_row()]))

        assert "no offer rows in this input" in report
        assert "no play export in this input" in report


class TestRenderMarkdown:
    def test_a_small_sample_carries_the_diagnostic_banner(self) -> None:
        small = evaluation_report.render_markdown(aggregate([judged_row()]))
        large = evaluation_report.render_markdown(aggregate([judged_row()] * evaluation_report.DIAGNOSTIC_SAMPLE_N))

        assert evaluation_report.DIAGNOSTIC_BANNER in small
        assert evaluation_report.DIAGNOSTIC_BANNER not in large

    def test_what_this_does_not_claim_is_always_present(self) -> None:
        report = evaluation_report.render_markdown(aggregate([]))

        block = report.split("## What this does not claim", 1)[1]
        for phrase in (
            "implemented",
            "reachable",
            "useful in play",
            "dialogue quality",
            "injection safety",
            "not a ranking",
            "attribute profile",
            "existing skills",
            "one attempt",
        ):
            assert phrase in block

    def test_each_rubric_layer_has_its_own_heading(self) -> None:
        report = evaluation_report.render_markdown(aggregate([judged_row()]))

        for heading in ("## Transport", "## Generation schema", "## Engine contract", "## Simulation", "## Latency"):
            assert heading in report

    def test_the_near_duplicate_heuristic_is_labelled(self) -> None:
        report = evaluation_report.render_markdown(aggregate([offer_row(named(None, "A"))]))

        assert evaluation_report.HEURISTIC_NOTE in report
        assert "perceive" in evaluation_report.HEURISTIC_NOTE


def test_report_and_aggregate_json_are_scrubbed(tmp_path: Path) -> None:
    row = judged_row(response=f"see {BASE_URL}", error=f"refused {BASE_URL}", base_url=BASE_URL)
    agg = aggregate([row], input_label=f"capture against {BASE_URL}")
    aggregate_path, report_path = tmp_path / "aggregate.json", tmp_path / "report.md"

    evaluation_report.write_report(
        agg, aggregate_path=aggregate_path, report_path=report_path, scrub=Scrubber(BASE_URL)
    )

    assert sorted(path.name for path in tmp_path.iterdir()) == ["aggregate.json", "report.md"]
    for path in (aggregate_path, report_path):
        text = path.read_text()
        assert ADDRESS not in text
        assert evaluation.HOST_PLACEHOLDER in text


def test_committed_capture_rejudges() -> None:
    rows = upgrade_legacy_rows(evaluation.read_rows(CAPTURE))

    agg = aggregate(evaluation.rejudge_rows(rows))

    assert len(rows) == 13
    assert agg["evidence"]["calls"] == 13
    assert agg["input"]["motifs"] == [MOTIF_A, MOTIF_B]
    expected: dict[str, int] = {}
    for row in rows:
        expected[row["finish_reason"]] = expected.get(row["finish_reason"], 0) + 1
    assert agg["transport"]["finish_reasons"]["counts"] == expected
    headline = evaluation_report.render_markdown(agg).splitlines()[2]
    assert headline == "re-judged from a recorded capture; 2 motifs, 13 calls, diagnostic sample."


SAMPLE_DIR = REPO_ROOT / "docs" / "evaluations" / "2026-10-14-invention-sweep"
SAMPLE_ROWS = SAMPLE_DIR / "sample-rows.jsonl"
SAMPLE_AGGREGATE = SAMPLE_DIR / "sample-aggregate.json"
SAMPLE_REPORT = REPO_ROOT / "docs" / "evaluations" / "2026-10-14-invention-sweep.md"


class TestSampleArtifacts:
    """The committed sample is well-formed and scrubbed; not a byte-for-byte regeneration check."""

    @pytest.mark.parametrize("path", [SAMPLE_ROWS, SAMPLE_AGGREGATE, SAMPLE_REPORT], ids=lambda path: path.name)
    def test_no_address_and_no_identity(self, path: Path) -> None:
        text = path.read_text(encoding="utf-8")

        assert IPV4.search(text) is None
        assert "http://" not in text
        assert IDENTITY.search(text) is None

    def test_the_aggregate_parses_and_is_labelled(self) -> None:
        agg = json.loads(SAMPLE_AGGREGATE.read_text())

        assert agg["evidence"]["calls"] == 13
        assert agg["offer"]["label"] == evaluation_report.OFFER_LABEL
        assert len(evaluation.read_rows(SAMPLE_ROWS)) == 13

    def test_the_input_block_names_the_sample_conditions(self) -> None:
        block = json.loads(SAMPLE_AGGREGATE.read_text())["input"]

        assert block["request_max_tokens"] == {"512": 12, "1024": 1}
        assert block["phases"] == {"capture": 12, "rerun-1024": 1}
        assert block["widened_rows"] == 6
        assert block["duplicate_case_names"] == {"B-2": {"count": 2, "phases": ["capture", "rerun-1024"]}}
        assert SAMPLE_REPORT.read_text().count("This sample reflects the") == 1
