"""Candidate-policy replay over evaluation rows: calls saved and grants lost (#862).

Rows here are synthetic, built by hand from the shared evaluation-row helpers,
and never presented as evidence; no test reaches a model (D-LLM). Every count
asserted below is hand-computed from the stream it names.
"""

from __future__ import annotations

import ast
import json
from collections.abc import Sequence
from pathlib import Path
from typing import Any

import pytest

from isekai_oracle.invention import evaluation, evaluation_report, evaluation_spend
from isekai_oracle.invention.evaluation_spend import (
    BAR,
    BAR_LABEL,
    BAR_NOTE,
    CEILING_LABEL,
    NOT_MEASURABLE_NOTE,
    OUTCOMES,
    POOLED_LABEL,
    SUBSET_BASIS,
    apply_bar,
    dominance_profile,
    fewer_candidates,
    measure,
    outcome,
    ratio_block,
    render_block,
    retry_cost,
    skip_motif,
)
from isekai_oracle.invention.evaluation_stats import wilson_interval
from isekai_oracle.tests.helpers.evaluation_rows import (
    IDENTITY,
    IPV4,
    candidate_batch,
    dominant_verdict,
    judged_row,
    stamp,
    verdict_row,
    verdict_stream,
    walk_keys,
    write_jsonl,
)

ARMS = ("baseline", "typed", "shape", "offer")
BLOCK_KEYS = {"numerator", "denominator", "rate", "wilson_95", "exact_basis", "diagnostic"}
CANDIDATES = {
    "skip_motif": ["n2", "n3", "n5", "n3_probe5"],
    "fewer_candidates": ["static_k1", "static_k2", "first_k1", "first_k2", "adaptive_l3_k1"],
    "retry": ["blind_retry"],
    "steer": ["ceilings"],
}
SPEND_PATH = Path(evaluation_spend.__file__)


def _restamp(rows: Sequence[dict[str, Any]], start: int = 0) -> list[dict[str, Any]]:
    return [row | {"recorded_at": stamp(start + index)} for index, row in enumerate(rows)]


def _interleave(*streams: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Round-robin over ``streams``, restamped in that call order."""
    merged: list[dict[str, Any]] = []
    for index in range(max(len(stream) for stream in streams)):
        merged.extend(stream[index] for stream in streams if index < len(stream))
    return _restamp(merged)


def _motifs(codes: Sequence[tuple[str, str]], start: int) -> list[dict[str, Any]]:
    rows: list[dict[str, Any]] = []
    for motif_id, letters in codes:
        rows.extend(verdict_stream(motif_id, letters, start=start + len(rows)))
    return rows


def _arms() -> dict[str, list[dict[str, Any]]]:
    """Four synthetic arms of 100, 50, 50 and 30 calls, recorded one after another."""
    dominant, granted, mixed = "D" * 10, "A" * 10, "AH" * 5
    baseline = _motifs(
        [*((f"m{index}", dominant) for index in range(4)), *((f"m{index}", granted) for index in range(4, 7))]
        + [(f"m{index}", mixed) for index in range(7, 10)],
        start=0,
    )
    small = [("m0", dominant), ("m1", dominant), ("m4", granted), ("m5", granted), ("m7", mixed)]
    offer_codes = ["DDA", "DHA", "AAD", "DDD", "HAD"] * 2
    offer = [row for batch, codes in enumerate(offer_codes) for row in candidate_batch(batch, codes)]
    return {
        "baseline": baseline,
        "typed": _motifs(small, start=1000),
        "shape": _motifs(small, start=2000),
        "offer": _restamp(offer, start=3000),
    }


def _cell(saved: float, calls: int, lost: float, grants: int) -> dict[str, Any]:
    return {"calls_saved": ratio_block(saved, calls), "grants_lost": ratio_block(lost, grants), "detail": {}}


def _passing_grid() -> dict[str, dict[str, Any]]:
    return {
        "baseline": _cell(32, 100, 0, 38),
        "typed": _cell(12, 50, 0, 17),
        "shape": _cell(12, 50, 0, 17),
        "offer": _cell(4, 30, 0, 11),
    }


class TestBuilders:
    def test_a_stream_classifies_letter_by_letter(self) -> None:
        assert [outcome(row) for row in verdict_stream("m", "ADHENU")] == [
            "grant",
            "dominant",
            "harmful",
            "engine_rejected",
            "no_reply",
            "unparsed",
        ]

    def test_stamps_sort_lexically_in_index_order(self) -> None:
        stamps = [stamp(index) for index in (0, 1, 9, 10, 59, 60, 3599, 3600, 86399)]

        assert sorted(stamps) == stamps
        assert len(set(stamps)) == len(stamps)

    def test_a_batch_needs_three_codes(self) -> None:
        with pytest.raises(ValueError, match="3 candidates"):
            candidate_batch(0, "DA")

    def test_a_batch_shares_its_menu_keys(self) -> None:
        rows = candidate_batch(4, "DHA")

        assert {row["batch"] for row in rows} == {4}
        assert {row["offer_key"] for row in rows} == {"offer:sweep:0:004"}
        assert [outcome(row) for row in rows] == ["dominant", "harmful", "grant"]

    def test_an_unknown_verdict_is_refused(self) -> None:
        with pytest.raises(ValueError, match="unknown verdict"):
            verdict_row("m", "maybe")

    def test_write_jsonl_round_trips_through_read_rows(self, tmp_path: Path) -> None:
        rows = verdict_stream("m", "DAH")

        assert evaluation.read_rows(write_jsonl(tmp_path / "rows.jsonl", rows)) == rows


class TestOutcome:
    def test_the_outcomes_are_named(self) -> None:
        assert OUTCOMES == (
            "grant",
            "dominant",
            "harmful",
            "engine_rejected",
            "no_reply",
            "unparsed",
            "not_recorded",
        )

    def test_a_grant_needs_engine_and_balance_acceptance(self) -> None:
        assert outcome(judged_row()) == "grant"
        assert outcome(judged_row(balance_accepted=None)) != "grant"
        assert outcome(judged_row(engine_accepted=False)) == "engine_rejected"

    def test_a_row_lacking_the_verdict_key_is_not_a_grant(self) -> None:
        row = judged_row()
        del row["balance_accepted"]
        row["balance_dominant"] = None
        row["balance_harmful"] = None

        assert outcome(row) == "not_recorded"

    def test_a_legacy_row_without_a_reply_is_no_reply(self) -> None:
        row = {"motif_id": "m", "engine_accepted": True, "balance_accepted": True}

        assert outcome(row) == "no_reply"

    def test_a_skipped_rejudge_is_not_recorded(self) -> None:
        assert outcome(judged_row(rejudge_skipped="rejudge disabled by --no-rejudge")) == "not_recorded"


class TestSkipRule:
    def test_n3_skips_only_the_fourth(self) -> None:
        cell = skip_motif(verdict_stream("m", "DDDA"), 3)

        assert (cell["calls_saved"]["numerator"], cell["calls_saved"]["denominator"]) == (1, 4)
        assert (cell["grants_lost"]["numerator"], cell["grants_lost"]["denominator"]) == (1, 1)
        assert cell["detail"]["saved_other"] == 1
        assert cell["detail"]["saved_dominant"] == 0

    def test_n2_skips_the_third_and_fourth(self) -> None:
        cell = skip_motif(verdict_stream("m", "DDDA"), 2)

        assert (cell["calls_saved"]["numerator"], cell["grants_lost"]["numerator"]) == (2, 1)
        assert cell["detail"]["saved_dominant"] == 1

    def test_a_skipped_dominant_does_not_extend_and_a_skipped_grant_does_not_reset(self) -> None:
        cell = skip_motif(verdict_stream("m", "DDDDA"), 2)

        assert cell["calls_saved"]["numerator"] == 3
        assert cell["grants_lost"]["numerator"] == 1

    def test_a_made_grant_resets_the_run(self) -> None:
        cell = skip_motif(verdict_stream("m", "DADDD"), 2)

        assert cell["calls_saved"]["numerator"] == 1
        assert cell["grants_lost"]["numerator"] == 0

    @pytest.mark.parametrize("codes", ["DHDD", "DEDD", "DNDD", "DUDD"])
    def test_a_made_non_grant_non_dominant_holds_the_run(self, codes: str) -> None:
        cell = skip_motif(verdict_stream("m", codes), 2)

        assert cell["calls_saved"]["numerator"] == 1

    def test_a_dominant_probe_keeps_the_run_and_the_counter(self) -> None:
        cell = skip_motif(verdict_stream("m", "D" * 12), 3, probe_every=5)

        assert (cell["calls_saved"]["numerator"], cell["calls_saved"]["denominator"]) == (8, 12)
        assert cell["detail"]["probes"] == 1

    def test_a_probe_that_grants_resets_the_run_and_the_counter(self) -> None:
        cell = skip_motif(verdict_stream("m", "DDD" + "DDDD" + "A" + "DDDD"), 3, probe_every=5)

        assert (cell["calls_saved"]["numerator"], cell["calls_saved"]["denominator"]) == (5, 12)
        assert cell["grants_lost"]["numerator"] == 0
        assert cell["detail"]["probes"] == 1

    def test_one_motifs_run_never_affects_another(self) -> None:
        rows = _interleave(verdict_stream("m", "DDD"), verdict_stream("n", "AAA"))

        cell = skip_motif(rows, 2)

        assert cell["calls_saved"]["numerator"] == 1
        assert cell["grants_lost"]["numerator"] == 0

    def test_every_count_on_a_twelve_call_stream(self) -> None:
        rows = _interleave(verdict_stream("m", "DDDDA"), verdict_stream("n", "ADADADA"))

        cell = skip_motif(rows, 2)

        assert len(rows) == 12
        assert (cell["calls_saved"]["numerator"], cell["calls_saved"]["denominator"]) == (3, 12)
        assert (cell["grants_lost"]["numerator"], cell["grants_lost"]["denominator"]) == (1, 5)
        detail = cell["detail"]
        assert (detail["saved_dominant"], detail["saved_other"], detail["grants_total"]) == (2, 1, 5)
        assert detail["calls_per_grant_before"] == pytest.approx(12 / 5)
        assert detail["calls_per_grant_after"] == pytest.approx(9 / 4)

    def test_n_longer_than_the_stream_saves_nothing(self) -> None:
        cell = skip_motif(verdict_stream("m", "DDD"), 5)

        assert cell["calls_saved"]["numerator"] == 0
        assert cell["calls_saved"]["rate"] == 0.0

    def test_an_empty_stream_has_no_rate(self) -> None:
        cell = skip_motif([], 2)

        for name in ("calls_saved", "grants_lost"):
            assert cell[name]["rate"] is None
            assert cell[name]["wilson_95"] is None
        assert cell["detail"]["calls_per_grant_before"] is None

    def test_n_and_probe_must_be_positive(self) -> None:
        with pytest.raises(ValueError, match="n must be"):
            skip_motif([], 0)
        with pytest.raises(ValueError, match="probe_every must be"):
            skip_motif([], 2, probe_every=0)


class TestRatioBlock:
    def test_a_count_carries_its_wilson_interval(self) -> None:
        block = ratio_block(3, 40)

        assert set(block) == BLOCK_KEYS
        assert block["numerator"] == 3
        assert block["denominator"] == 40
        assert block["rate"] == 3 / 40
        assert block["wilson_95"] == wilson_interval(3, 40)
        assert block["exact_basis"] is None

    def test_a_negative_numerator_has_a_rate_and_no_interval(self) -> None:
        block = ratio_block(-38, 100)

        assert block["rate"] == pytest.approx(-0.38)
        assert block["wilson_95"] is None

    def test_a_fractional_numerator_has_no_interval(self) -> None:
        block = ratio_block(7 / 3, 10, exact_basis=SUBSET_BASIS)

        assert block["wilson_95"] is None
        assert block["exact_basis"] == SUBSET_BASIS
        assert isinstance(block["numerator"], float)

    def test_a_numerator_above_its_denominator_has_no_interval(self) -> None:
        assert ratio_block(5, 4)["wilson_95"] is None

    def test_a_zero_denominator_has_no_rate(self) -> None:
        block = ratio_block(0, 0)

        assert block["rate"] is None
        assert block["wilson_95"] is None
        assert block["diagnostic"] is True

    def test_a_whole_float_is_emitted_as_an_int(self) -> None:
        block = ratio_block(3.0, 10)

        assert block["numerator"] == 3
        assert isinstance(block["numerator"], int)

    def test_the_diagnostic_line_is_the_e1_sample_size(self) -> None:
        tree = ast.parse(SPEND_PATH.read_text(encoding="utf-8"))
        imported = {
            (node.module, alias.name)
            for node in ast.walk(tree)
            if isinstance(node, ast.ImportFrom)
            for alias in node.names
        }

        assert evaluation_report.DIAGNOSTIC_SAMPLE_N == 30
        assert ("isekai_oracle.invention.evaluation_report", "DIAGNOSTIC_SAMPLE_N") in imported
        assert ratio_block(1, 29)["diagnostic"] is True
        assert ratio_block(1, 30)["diagnostic"] is False

    def test_share_block_is_not_used(self) -> None:
        assert "share_block" not in SPEND_PATH.read_text(encoding="utf-8")


class TestRenderBlock:
    def test_a_count_prints_with_its_interval(self) -> None:
        assert render_block(ratio_block(0, 38)) == "0/38 [0.000, 0.092]"

    def test_a_negative_saving_prints_bare(self) -> None:
        assert render_block(ratio_block(-62, 100)) == "-62/100"

    def test_a_fractional_mean_prints_two_decimals_and_its_diagnostic_flag(self) -> None:
        assert render_block(ratio_block(11 / 3, 11)) == "3.67/11 (diagnostic)"

    def test_a_status_prints_not_applicable(self) -> None:
        assert render_block({"status": "not_evaluable", "reason": "x"}) == "n/a (not evaluable)"
        assert render_block({"status": "not_measurable", "reason": "x"}) == "n/a (not measurable)"


class TestRetry:
    def _rows(self) -> list[dict[str, Any]]:
        return _restamp([*verdict_stream("m", "DAD"), *verdict_stream("n", "HH"), *verdict_stream("k", "A")])

    def test_each_rejected_call_adds_one_call(self) -> None:
        cell = retry_cost(self._rows())

        assert cell["detail"]["calls_added"] == 4
        assert (cell["calls_saved"]["numerator"], cell["calls_saved"]["denominator"]) == (-4, 6)
        assert cell["calls_saved"]["wilson_95"] is None
        assert (cell["grants_lost"]["numerator"], cell["grants_lost"]["denominator"]) == (0, 2)

    def test_the_ceilings_are_upper_bounds(self) -> None:
        detail = retry_cost(self._rows())["detail"]

        assert detail["ceiling_a"]["grants_gained"] == 4
        assert detail["ceiling_b"]["grants_gained"] == 2
        assert detail["ceiling_a"]["label"] == CEILING_LABEL == "upper bound, not an estimate"
        assert detail["ceiling_b"]["label"] == CEILING_LABEL

    def test_blind_pairing_conserves_rows(self) -> None:
        blind = retry_cost(self._rows())["detail"]["blind_pairs"]

        assert (blind["jobs"], blind["retries"], blind["unpaired_rejections"]) == (4, 2, 1)
        assert blind["jobs"] + blind["retries"] == 6
        assert blind["grants"] == 2

    def test_a_blind_retry_raises_grants_per_job_not_calls_per_grant(self) -> None:
        blind = retry_cost(self._rows())["detail"]["blind_pairs"]

        assert blind["grants_per_job"]["rate"] == pytest.approx(2 / 4)
        assert blind["grants_per_call"]["rate"] == pytest.approx(2 / 6)
        assert blind["calls_per_grant"] == pytest.approx(3.0)

    def test_the_feedback_effect_has_no_number(self) -> None:
        detail = retry_cost(self._rows())["detail"]

        assert detail["feedback_effect"] == {"status": "not_measurable", "reason": NOT_MEASURABLE_NOTE}


class TestFewerCandidates:
    def test_static_k2_is_the_mean_over_subsets(self) -> None:
        cell = fewer_candidates(candidate_batch(0, "DDA"), 2)["static_k2"]

        lost = cell["grants_lost"]
        assert lost["numerator"] == pytest.approx(1 / 3)
        assert lost["denominator"] == 1
        assert lost["wilson_95"] is None
        assert lost["exact_basis"] == SUBSET_BASIS == "mean over C(3,k) subsets"
        assert (cell["calls_saved"]["numerator"], cell["calls_saved"]["denominator"]) == (1, 3)
        assert isinstance(cell["calls_saved"]["numerator"], int)
        after = cell["detail"]["menus_with_deliverable_after"]
        assert (after["numerator"], after["denominator"]) == (pytest.approx(2 / 3), 1)
        before = cell["detail"]["menus_with_deliverable_before"]
        assert (before["numerator"], before["denominator"]) == (1, 1)

    def test_static_k1_on_the_same_menu(self) -> None:
        cell = fewer_candidates(candidate_batch(0, "DDA"), 1)["static_k1"]

        assert cell["grants_lost"]["numerator"] == pytest.approx(2 / 3)
        assert cell["detail"]["menus_with_deliverable_after"]["numerator"] == pytest.approx(1 / 3)
        assert (cell["calls_saved"]["numerator"], cell["calls_saved"]["denominator"]) == (2, 3)

    def test_two_deliverable_candidates_keep_four_thirds(self) -> None:
        cell = fewer_candidates(candidate_batch(0, "AAD"), 2)["static_k2"]

        assert cell["grants_lost"]["numerator"] == pytest.approx(2 / 3)
        assert cell["grants_lost"]["denominator"] == 2

    def test_an_all_deliverable_menu_gives_an_integral_mean(self) -> None:
        cell = fewer_candidates(candidate_batch(0, "AAA"), 2)["static_k2"]

        assert cell["grants_lost"]["numerator"] == 1
        assert isinstance(cell["grants_lost"]["numerator"], int)
        assert cell["detail"]["menus_with_deliverable_after"]["numerator"] == 1

    def test_first_k_truncates_in_recorded_order(self) -> None:
        cells = fewer_candidates(candidate_batch(0, "DDA"), 2)

        first = cells["first_k2"]
        assert (first["grants_lost"]["numerator"], first["grants_lost"]["denominator"]) == (1, 1)
        assert first["grants_lost"]["exact_basis"] is None
        assert first["detail"]["menus_with_deliverable_after"]["numerator"] == 0
        assert (first["calls_saved"]["numerator"], first["calls_saved"]["denominator"]) == (1, 3)

    def test_menus_group_by_batch_in_any_order(self) -> None:
        rows = [*candidate_batch(1, "DDA"), *candidate_batch(0, "AAA")]

        cell = fewer_candidates(_restamp(rows), 2)["first_k2"]

        assert (cell["calls_saved"]["numerator"], cell["calls_saved"]["denominator"]) == (2, 6)
        assert (cell["grants_lost"]["numerator"], cell["grants_lost"]["denominator"]) == (2, 4)

    def test_adaptive_drops_after_l_undeliverable_drawn_candidates(self) -> None:
        rows = _restamp([*candidate_batch(0, "DDD"), *candidate_batch(1, "DDA"), *candidate_batch(2, "AAA")])

        cell = fewer_candidates(rows, 1, adaptive_last=3)["adaptive_l3_k1"]

        assert (cell["calls_saved"]["numerator"], cell["calls_saved"]["denominator"]) == (4, 9)
        assert (cell["grants_lost"]["numerator"], cell["grants_lost"]["denominator"]) == (3, 4)
        before = cell["detail"]["menus_with_deliverable_before"]
        after = cell["detail"]["menus_with_deliverable_after"]
        assert (before["numerator"], after["numerator"]) == (2, 1)

    def test_adaptive_state_updates_from_drawn_candidates_only(self) -> None:
        # b1 draws one candidate (D) after b0's three D; b2 would draw three if b1's dropped A counted.
        rows = _restamp([*candidate_batch(0, "DDD"), *candidate_batch(1, "DAA"), *candidate_batch(2, "DDD")])

        cell = fewer_candidates(rows, 1, adaptive_last=3)["adaptive_l3_k1"]

        assert cell["calls_saved"]["numerator"] == 4

    def test_a_short_menu_is_refused(self) -> None:
        with pytest.raises(ValueError, match="exactly 3 candidates"):
            fewer_candidates(candidate_batch(0, "DDA")[:2], 2)

    def test_k_must_drop_a_candidate(self) -> None:
        with pytest.raises(ValueError, match="k must be"):
            fewer_candidates(candidate_batch(0, "DDA"), 3)
        with pytest.raises(ValueError, match="adaptive_last must be"):
            fewer_candidates(candidate_batch(0, "DDA"), 1, adaptive_last=0)

    def test_rows_without_a_menu_are_refused(self) -> None:
        with pytest.raises(ValueError, match="no offer menu"):
            fewer_candidates(verdict_stream("m", "DDA"), 2)


class TestProfile:
    def test_dominance_profile_counts_what_is_recorded(self) -> None:
        harsh_saturated = [
            {"baseline_win_rate": 0.2, "skill_win_rate": 0.8},
            {"baseline_win_rate": 0.1, "skill_win_rate": 0.95},
        ]
        harsh_unsaturated = [
            {"baseline_win_rate": 0.05, "skill_win_rate": 0.85},
            {"baseline_win_rate": 0.3, "skill_win_rate": 0.99},
        ]
        bare = judged_row(**dominant_verdict(balance_delta=0.8, engine_power_total=1.0, engine_budget=2.0))
        del bare["engine_scaled_by"]
        rows = [
            judged_row(
                **dominant_verdict(balance_delta=0.6, balance_tiers=harsh_saturated),
                engine_power_total=0.3,
                engine_budget=1.5,
            ),
            judged_row(
                **dominant_verdict(balance_delta=0.4, balance_tiers=harsh_unsaturated),
                engine_scaled_by=0.5,
                engine_power_total=1.5,
                engine_budget=1.5,
            ),
            bare,
            judged_row(),
        ]

        profile = dominance_profile(rows)

        assert profile["rows"] == 4
        assert profile["dominant"] == 3
        assert profile["outcomes"]["grant"] == 1
        assert profile["outcomes"]["dominant"] == 3
        unscaled = profile["unscaled"]
        assert (unscaled["numerator"], unscaled["denominator"], unscaled["not_recorded"]) == (1, 2, 1)
        power = profile["power_share_of_budget"]
        assert power["median"] == pytest.approx(0.5)
        assert (power["rows"], power["not_recorded"]) == (3, 0)
        delta = profile["balance_delta"]
        assert (delta["q1"], delta["median"], delta["q3"]) == pytest.approx((0.5, 0.6, 0.7))
        saturated = profile["saturated"]
        assert (saturated["numerator"], saturated["denominator"], saturated["not_recorded"]) == (1, 2, 1)
        assert profile["by_motif"]["dodge_then_strike"] == {"calls": 4, "dominant": 3, "grant": 1}

    def test_no_dominant_row_gives_no_figure(self) -> None:
        profile = dominance_profile([judged_row()])

        assert profile["dominant"] == 0
        assert profile["power_share_of_budget"]["median"] is None
        assert profile["balance_delta"]["median"] is None
        assert profile["unscaled"]["rate"] is None

    def test_one_dominant_row_without_a_budget(self) -> None:
        row = judged_row(**dominant_verdict(balance_delta=0.7), engine_budget=0)

        profile = dominance_profile([row])

        assert profile["power_share_of_budget"] == {"median": None, "rows": 0, "not_recorded": 1}
        assert (profile["balance_delta"]["q1"], profile["balance_delta"]["q3"]) == (0.7, 0.7)


class TestMeasure:
    def test_the_top_level_keys_are_exact(self) -> None:
        result = measure(_arms())

        assert list(result) == ["schema_version", "bar", "arms", "measured", "profile", "notes", "recommendation"]

    def test_each_arm_records_its_size(self) -> None:
        arms = measure(_arms())["arms"]

        assert [arms[arm]["rows"] for arm in ARMS] == [100, 50, 50, 30]
        assert sum(arms[arm]["rows"] for arm in ARMS) == 230
        assert {arms[arm]["ordering"] for arm in ARMS} == {"as_recorded"}

    def test_every_variant_has_a_cell_per_arm(self) -> None:
        measured = measure(_arms())["measured"]

        assert {name: list(grid) for name, grid in measured.items()} == CANDIDATES
        for name, grid in measured.items():
            for variant, cells in grid.items():
                expected = [*ARMS, "pooled"] if name in {"skip_motif", "retry"} else list(ARMS)
                assert list(cells) == expected, (name, variant)
                for cell in cells.values():
                    for key in ("calls_saved", "grants_lost"):
                        value = cell[key]
                        if "status" in value:
                            assert value["status"] in {"not_evaluable", "not_measurable"}
                            assert value["reason"]
                        else:
                            assert set(value) == BLOCK_KEYS

    def test_fewer_candidates_is_not_evaluable_off_the_offer_arm(self) -> None:
        grid = measure(_arms())["measured"]["fewer_candidates"]

        for cells in grid.values():
            for arm in ("baseline", "typed", "shape"):
                assert cells[arm]["calls_saved"]["status"] == "not_evaluable"
                assert cells[arm]["grants_lost"]["status"] == "not_evaluable"
            assert "rate" in cells["offer"]["calls_saved"]

    def test_steer_is_not_measurable_and_carries_ceilings_only(self) -> None:
        cells = measure(_arms())["measured"]["steer"]["ceilings"]

        for cell in cells.values():
            assert cell["calls_saved"] == {"status": "not_measurable", "reason": NOT_MEASURABLE_NOTE}
            assert cell["grants_lost"] == {"status": "not_measurable", "reason": NOT_MEASURABLE_NOTE}
            assert set(cell["detail"]) == {"ceiling_a", "ceiling_b"}

    def test_the_pooled_stream_is_labelled(self) -> None:
        measured = measure(_arms())["measured"]

        assert measured["skip_motif"]["n2"]["pooled"]["detail"]["stream"] == POOLED_LABEL
        assert measured["retry"]["blind_retry"]["pooled"]["detail"]["stream"] == POOLED_LABEL
        assert measured["skip_motif"]["n2"]["pooled"]["calls_saved"]["denominator"] == 230

    def test_the_retry_cost_is_a_number(self) -> None:
        cell = measure(_arms())["measured"]["retry"]["blind_retry"]["baseline"]

        # 40 dominant (m0-m3) and 15 harmful (m7-m9) calls in the synthetic baseline.
        assert (cell["calls_saved"]["numerator"], cell["calls_saved"]["denominator"]) == (-55, 100)

    def test_no_key_is_named_effect_and_no_block_carries_passed(self) -> None:
        result = measure(_arms())
        keys = set(walk_keys(result))

        assert "effect" not in keys
        assert "passed" not in keys
        assert "evaluated" not in keys

    def test_the_notes_are_present(self) -> None:
        notes = measure(_arms())["notes"]

        assert list(notes) == ["not_measurable", "ceiling", "skip", "offer", "scope"]
        assert notes["not_measurable"] == NOT_MEASURABLE_NOTE
        assert all(notes.values())

    def test_a_file_out_of_order_is_sorted(self) -> None:
        arms = {"baseline": list(reversed(verdict_stream("m", "DDA")))}

        result = measure(arms)

        assert result["arms"]["baseline"]["ordering"] == "sorted"
        cell = result["measured"]["skip_motif"]["n2"]["baseline"]
        assert (cell["calls_saved"]["numerator"], cell["grants_lost"]["numerator"]) == (1, 1)

    def test_an_empty_arm_is_refused(self) -> None:
        with pytest.raises(ValueError, match="no rows"):
            measure({"baseline": []})

    def test_no_arm_and_a_reserved_label_are_refused(self) -> None:
        with pytest.raises(ValueError, match="no arm given"):
            measure({})
        with pytest.raises(ValueError, match="reserved"):
            measure({"pooled": verdict_stream("m", "DA")})

    def test_a_malformed_menu_is_not_evaluable_with_its_reason(self) -> None:
        rows = _restamp(candidate_batch(0, "DDA")[:2])

        cell = measure({"offer": rows})["measured"]["fewer_candidates"]["static_k2"]["offer"]

        assert cell["calls_saved"]["status"] == "not_evaluable"
        assert "exactly 3 candidates" in cell["calls_saved"]["reason"]

    def test_an_unexpected_value_error_in_replay_is_not_swallowed(self, monkeypatch: pytest.MonkeyPatch) -> None:
        def broken(*_args: object, **_kwargs: object) -> dict[str, Any]:
            msg = "an implementation fault, not a malformed menu"
            raise ValueError(msg)

        monkeypatch.setattr(evaluation_spend, "fewer_candidates", broken)

        with pytest.raises(ValueError, match="implementation fault"):
            measure({"offer": _restamp(candidate_batch(0, "DDA"))})

    def test_candidate_batch_refuses_motif_ids_that_do_not_match_its_codes(self) -> None:
        with pytest.raises(ValueError, match="2 motif ids"):
            candidate_batch(0, "DDA", motif_ids=("a", "b"))

    def test_a_play_export_is_read_by_created_at_and_final_attempt(self) -> None:
        stream = verdict_stream("mined:x", "DDA")
        rows: list[dict[str, Any]] = []
        for index, row in enumerate(stream):
            created = {key: value for key, value in row.items() if key != "recorded_at"}
            rows.append(created | {"created_at": stamp(10 - index), "final_attempt": True})
        rows.append(rows[0] | {"final_attempt": False, "created_at": stamp(0)})
        rows.append(judged_row("mined:x", balance_accepted=None, balance_dominant=None, created_at=stamp(5)))

        result = measure({"play": rows})

        assert result["arms"]["play"] == {"rows": 4, "ordering": "sorted", "non_final_dropped": 1}
        assert result["profile"]["play"]["outcomes"]["not_recorded"] == 1
        # created_at order is the unjudged row, then A, D, D: the run reaches 2 only on the last call.
        assert result["measured"]["skip_motif"]["n2"]["play"]["calls_saved"]["numerator"] == 0
        assert result["recommendation"]["candidate"] == "none"


class TestBar:
    def test_the_bar_is_the_reports_own(self) -> None:
        assert BAR == {
            "calls_saved_min": 0.10,
            "grants_lost_upper_95_max": 0.10,
            "threshold_arm": "baseline",
            "not_worse_arms": ["typed", "shape"],
        }
        assert BAR_LABEL == "the bar this report used"
        bar = measure(_arms())["bar"]
        assert bar == {"label": BAR_LABEL, **BAR, "note": BAR_NOTE}
        assert "may apply another" in BAR_NOTE

    def test_a_clearing_variant_is_recommended(self) -> None:
        result = apply_bar({"skip_motif": {"n2": _passing_grid()}})

        assert result["variants"]["skip_motif"]["n2"]["clears"] is True
        assert result["qualifying"] == ["skip_motif"]
        assert result["candidate"] == "skip_motif"
        assert result["reason"]

    def test_the_boundary_is_inclusive(self) -> None:
        upper = wilson_interval(0, 38)
        assert upper is not None
        bar = BAR | {"calls_saved_min": 0.32, "grants_lost_upper_95_max": upper[1]}

        result = apply_bar({"skip_motif": {"n2": _passing_grid()}}, bar=bar)

        assert result["variants"]["skip_motif"]["n2"]["clears"] is True

    def test_too_few_calls_saved_fails(self) -> None:
        grid = _passing_grid() | {"baseline": _cell(9, 100, 0, 38)}

        assert apply_bar({"skip_motif": {"n2": grid}})["variants"]["skip_motif"]["n2"]["clears"] is False

    def test_a_wide_grants_lost_bound_fails(self) -> None:
        grid = _passing_grid() | {"baseline": _cell(32, 100, 1, 38)}

        assert apply_bar({"skip_motif": {"n2": grid}})["candidate"] == "none"

    def test_worse_on_typed_fails(self) -> None:
        grid = _passing_grid() | {"typed": _cell(12, 50, 1, 17)}

        result = apply_bar({"skip_motif": {"n2": grid}})

        assert result["variants"]["skip_motif"]["n2"]["clears"] is False
        assert result["variants"]["skip_motif"]["n2"]["clauses"]["not_worse"]["holds"] is False

    def test_a_status_cell_is_not_evaluable(self) -> None:
        status = {"status": "not_evaluable", "reason": "no menu"}
        grid = _passing_grid() | {"baseline": {"calls_saved": status, "grants_lost": status, "detail": {}}}

        result = apply_bar({"fewer_candidates": {"static_k2": grid}})

        assert result["variants"]["fewer_candidates"]["static_k2"]["clears"] == "not_evaluable"
        assert result["candidate"] == "none"

    def test_a_fractional_grants_lost_is_not_evaluable(self) -> None:
        grid = _passing_grid() | {"baseline": _cell(32, 100, 1 / 3, 38)}

        assert apply_bar({"x": {"v": grid}})["variants"]["x"]["v"]["clears"] == "not_evaluable"

    def test_a_negative_saving_fails_clause_one(self) -> None:
        grid = _passing_grid() | {"baseline": _cell(-62, 100, 0, 38)}

        result = apply_bar({"retry": {"blind_retry": grid}})

        assert result["variants"]["retry"]["blind_retry"]["clears"] is False
        assert result["variants"]["retry"]["blind_retry"]["clauses"]["calls_saved"]["holds"] is False

    def test_any_clearing_variant_qualifies_the_candidate(self) -> None:
        failing = _passing_grid() | {"baseline": _cell(9, 100, 0, 38)}

        result = apply_bar({"skip_motif": {"n5": failing, "n2": _passing_grid()}})

        assert result["candidate"] == "skip_motif"

    def test_two_qualifying_candidates_name_none(self) -> None:
        result = apply_bar({"skip_motif": {"n2": _passing_grid()}, "other": {"v": _passing_grid()}})

        assert result["qualifying"] == ["skip_motif", "other"]
        assert result["candidate"] == "none"
        assert "ranks nothing" in result["reason"]

    def test_another_bar_changes_the_outcome(self) -> None:
        measured = {"skip_motif": {"n2": _passing_grid()}}

        assert apply_bar(measured)["candidate"] == "skip_motif"
        assert apply_bar(measured, bar=BAR | {"calls_saved_min": 0.5})["candidate"] == "none"

    def test_the_bar_is_never_read_from_repo_config(self) -> None:
        tree = ast.parse(SPEND_PATH.read_text(encoding="utf-8"))
        modules = {node.module for node in ast.walk(tree) if isinstance(node, ast.ImportFrom)}
        names = {node.id for node in ast.walk(tree) if isinstance(node, ast.Name)}
        attributes = {node.attr for node in ast.walk(tree) if isinstance(node, ast.Attribute)}

        assert "isekai_oracle.core.config" not in modules
        assert "environ" not in names | attributes

    def test_steer_and_retry_never_qualify_on_measured_arms(self) -> None:
        recommendation = measure(_arms())["recommendation"]

        assert recommendation["variants"]["steer"]["ceilings"]["clears"] == "not_evaluable"
        assert recommendation["variants"]["retry"]["blind_retry"]["clears"] is False
        for variant in CANDIDATES["fewer_candidates"]:
            assert recommendation["variants"]["fewer_candidates"][variant]["clears"] == "not_evaluable"


class TestCli:
    def _write_arms(self, directory: Path) -> list[str]:
        arms = _arms()
        arms["baseline"][0] = arms["baseline"][0] | {"motif_id": "player:abc near 192.0.2.10"}
        argv: list[str] = []
        for label, rows in arms.items():
            argv += ["--rows", f"{label}={write_jsonl(directory / f'{label}-rows.jsonl', rows)}"]
        return argv

    def test_writes_a_scrubbed_deterministic_file(self, tmp_path: Path) -> None:
        argv = self._write_arms(tmp_path)
        first, second = tmp_path / "out" / "a.json", tmp_path / "out" / "b.json"

        assert evaluation_spend.main([*argv, "--out", str(first)]) == 0
        assert evaluation_spend.main([*argv, "--out", str(second)]) == 0

        text = first.read_text(encoding="utf-8")
        assert text == second.read_text(encoding="utf-8")
        assert IPV4.search(text) is None
        assert IDENTITY.search(text) is None
        assert "http://" not in text
        assert "/home/" not in text
        assert str(tmp_path) not in text
        assert json.loads(text)["arms"]["baseline"]["rows"] == 100

    def test_a_missing_input_exits_2_with_no_file(self, tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        out = tmp_path / "results.json"

        code = evaluation_spend.main(["--rows", f"baseline={tmp_path / 'absent.jsonl'}", "--out", str(out)])

        assert code == 2
        assert not out.exists()
        assert "absent.jsonl" in capsys.readouterr().err

    def test_an_empty_input_exits_2_with_no_file(self, tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        empty = write_jsonl(tmp_path / "empty.jsonl", [])
        out = tmp_path / "results.json"

        code = evaluation_spend.main(["--rows", f"baseline={empty}", "--out", str(out)])

        assert code == 2
        assert not out.exists()
        assert "no rows" in capsys.readouterr().err

    @pytest.mark.parametrize("spec", ["baseline", "=rows.jsonl", "baseline="])
    def test_a_malformed_rows_spec_exits_2(
        self, spec: str, tmp_path: Path, capsys: pytest.CaptureFixture[str]
    ) -> None:
        out = tmp_path / "results.json"

        assert evaluation_spend.main(["--rows", spec, "--out", str(out)]) == 2
        assert not out.exists()
        assert "LABEL=PATH" in capsys.readouterr().err

    def test_a_repeated_label_exits_2(self, tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        rows = write_jsonl(tmp_path / "rows.jsonl", verdict_stream("m", "DA"))
        out = tmp_path / "results.json"

        code = evaluation_spend.main(["--rows", f"a={rows}", "--rows", f"a={rows}", "--out", str(out)])

        assert code == 2
        assert not out.exists()
        assert "more than once" in capsys.readouterr().err
