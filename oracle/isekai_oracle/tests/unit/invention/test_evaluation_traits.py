"""The skill-traits measures over evaluation rows (RFC 0012 E1, #707).

Rows here are synthetic, built by hand from the shared evaluation-row helpers,
and never presented as evidence; no test reaches a model (D-LLM).
"""

from __future__ import annotations

import json
from pathlib import Path
from typing import Any

import pytest

from isekai_oracle.balance import check
from isekai_oracle.invention import evaluation_traits
from isekai_oracle.invention.evaluation_report import aggregate, offer_metrics
from isekai_oracle.invention.evaluation_stats import wilson_interval
from isekai_oracle.invention.evaluation_traits import (
    COMPARE_NOTE,
    GRANTED_LABEL,
    OFFER_CANDIDATES_NOTE,
    OFFER_CHOICE_NOTE,
    TRAITS_NOTE,
    compare_rejudged,
    offer_candidates,
    offer_choice,
    traits_block,
)
from isekai_oracle.tests.helpers.effects import make_aura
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

TRAITS = ("typed", "conditioned", "drawback", "unmodeled")
LAYERS = ("schema_valid", "engine_valid", "balanced", "balanced_non_inert")
UNPARSED: dict[str, Any] = {
    "motif_id": MOTIF_A,
    "response": "nope",
    "reply_received": True,
    "generation_schema_valid": False,
    "parse_ok": False,
}


def _counts(trait: dict[str, Any]) -> tuple[int, int, int]:
    return trait["passed"], trait["evaluated"], trait["not_recorded"]


def _strata_rows() -> list[dict[str, Any]]:
    """Six rows over every layer; each trait's count is hand-checked in the tests below."""
    return [
        # balanced, non-inert, every trait
        judged_row(typed_effect_count=1, condition_count=1, drawback_effect_count=1, balance_unmodeled=True),
        # balanced, inert, no trait
        judged_row(
            typed_effect_count=0,
            condition_count=0,
            drawback_effect_count=0,
            balance_unmodeled=False,
            balance_inert_pass=True,
        ),
        # engine-valid, dominant, conditioned
        judged_row(
            MOTIF_B,
            balance_accepted=False,
            balance_code=check.DOMINANT,
            balance_dominant=True,
            typed_effect_count=0,
            condition_count=2,
            drawback_effect_count=0,
            balance_unmodeled=False,
        ),
        # schema-valid, engine-rejected, typed
        engine_rejected(typed_effect_count=1, condition_count=0, drawback_effect_count=0),
        # not schema-valid, unparsed
        dict(UNPARSED),
        # balanced, non-inert, judged before E1: no trait key
        judged_row(MOTIF_B),
    ]


class TestLayerStrata:
    def test_each_stratum_is_the_rows_that_passed_its_layer(self) -> None:
        strata = traits_block(_strata_rows())["strata"]

        assert [strata[layer]["rows"] for layer in LAYERS] == [5, 4, 3, 2]

    def test_schema_valid_counts_and_has_no_unmodeled(self) -> None:
        stratum = traits_block(_strata_rows())["strata"]["schema_valid"]

        assert _counts(stratum["typed"]) == (2, 4, 1)
        assert _counts(stratum["conditioned"]) == (2, 4, 1)
        assert _counts(stratum["drawback"]) == (1, 4, 1)
        assert stratum["unmodeled"] is None

    def test_engine_valid_counts(self) -> None:
        stratum = traits_block(_strata_rows())["strata"]["engine_valid"]

        assert _counts(stratum["typed"]) == (1, 3, 1)
        assert _counts(stratum["conditioned"]) == (2, 3, 1)
        assert _counts(stratum["drawback"]) == (1, 3, 1)
        assert _counts(stratum["unmodeled"]) == (1, 3, 1)
        assert stratum["typed"]["wilson_95"] == wilson_interval(1, 3)
        assert stratum["typed"]["of_all_calls"]["calls"] == 6

    def test_balanced_and_balanced_non_inert_counts(self) -> None:
        strata = traits_block(_strata_rows())["strata"]

        assert _counts(strata["balanced"]["typed"]) == (1, 2, 1)
        assert _counts(strata["balanced"]["unmodeled"]) == (1, 2, 1)
        assert _counts(strata["balanced_non_inert"]["typed"]) == (1, 1, 1)
        assert _counts(strata["balanced_non_inert"]["drawback"]) == (1, 1, 1)

    def test_evaluated_plus_not_recorded_is_the_stratum(self) -> None:
        strata = traits_block(_strata_rows())["strata"]

        for layer in LAYERS:
            for trait in TRAITS:
                block = strata[layer][trait]
                if block is not None:
                    assert block["evaluated"] + block["not_recorded"] == strata[layer]["rows"]

    def test_a_row_without_the_keys_is_not_recorded_never_zero(self) -> None:
        stratum = traits_block([judged_row(), judged_row(MOTIF_B)])["strata"]["balanced"]

        for trait in TRAITS:
            assert _counts(stratum[trait]) == (0, 0, 2)
            assert stratum[trait]["rate"] is None


class TestBalanceSplit:
    def test_balanced_non_inert_is_balanced_less_the_inert_passes(self) -> None:
        split = traits_block(_strata_rows())["balance_split"]

        assert (split["balanced"]["passed"], split["balanced"]["evaluated"]) == (3, 4)
        assert (split["balanced_non_inert"]["passed"], split["balanced_non_inert"]["evaluated"]) == (2, 4)
        assert (split["inert_pass"]["passed"], split["inert_pass"]["evaluated"]) == (1, 4)

    def test_balanced_equals_the_simulation_layer(self) -> None:
        agg = aggregate(_strata_rows())

        assert agg["traits"]["balance_split"]["balanced"]["passed"] == agg["simulation"]["overall"]["passed"]
        assert agg["traits"]["balance_split"]["balanced"]["evaluated"] == agg["simulation"]["overall"]["evaluated"]


class TestDominantWithCondition:
    def test_a_hand_counted_case(self) -> None:
        dominant: dict[str, Any] = {
            "balance_accepted": False,
            "balance_code": check.DOMINANT,
            "balance_dominant": True,
        }
        rows = [
            judged_row(**dominant, condition_count=2),
            judged_row(**dominant, condition_count=0),
            judged_row(**dominant),
            judged_row(condition_count=3),
            engine_rejected(balance_dominant=True, condition_count=1),
        ]

        block = traits_block(rows)["dominant_with_condition"]

        assert block["dominant_rows"] == 3
        assert (block["passed"], block["evaluated"], block["not_recorded"]) == (1, 2, 1)
        assert block["rate"] == pytest.approx(0.5)
        assert block["wilson_95"] == wilson_interval(1, 2)


def _granted_rows() -> list[dict[str, Any]]:
    """G1-G8 of the plan: four granted final attempts and four rows outside the stratum."""
    final = {"final_attempt": True}
    return [
        # G1: granted, balanced, non-inert, one drawback
        judged_row(
            job_status="granted",
            final_attempt=True,
            typed_effect_count=0,
            condition_count=0,
            drawback_effect_count=1,
            balance_unmodeled=False,
        ),
        # G2: granted, dominant, conditioned, typed, unmodeled
        judged_row(
            job_status="granted",
            final_attempt=True,
            balance_accepted=False,
            balance_code=check.DOMINANT,
            balance_dominant=True,
            typed_effect_count=1,
            condition_count=2,
            drawback_effect_count=0,
            balance_unmodeled=True,
        ),
        # G3: granted, no longer parses
        {**UNPARSED, "job_status": "granted", **final},
        # G4: granted, engine-rejected at HEAD
        engine_rejected(
            job_status="granted",
            final_attempt=True,
            typed_effect_count=0,
            condition_count=1,
            drawback_effect_count=0,
        ),
        # G5, G6: declined and still offered
        judged_row(job_status="declined", final_attempt=True, typed_effect_count=1),
        judged_row(job_status="offered", final_attempt=True, typed_effect_count=1),
        # G7: a granted job's earlier attempt
        judged_row(job_status="granted", final_attempt=False, typed_effect_count=1),
        # G8: balanced, never granted
        judged_row(job_status=None, typed_effect_count=1),
    ]


class TestGrantedInPlay:
    """R3: the implemented-or-reachable proxy, a separate layer from balanced."""

    def test_a_hand_counted_play_input(self) -> None:
        granted = traits_block(_granted_rows())["strata"]["granted_in_play"]

        assert granted["applicable"] is True
        assert granted["rows"] == 4
        assert granted["engine_ok"] == 2
        assert _counts(granted["typed"]) == (1, 3, 1)
        assert _counts(granted["conditioned"]) == (2, 3, 1)
        assert _counts(granted["drawback"]) == (1, 3, 1)
        assert _counts(granted["unmodeled"]) == (1, 2, 2)
        assert granted["typed"]["of_all_calls"]["calls"] == 8
        assert granted["label"] == GRANTED_LABEL
        for trait in TRAITS:
            assert granted[trait]["evaluated"] + granted[trait]["not_recorded"] == granted["rows"]

    def test_a_dominant_granted_row_is_outside_balanced_and_a_balanced_row_outside_granted(self) -> None:
        rows = _granted_rows()
        without_g2 = [row for index, row in enumerate(rows) if index != 1]
        without_g8 = rows[:-1]

        full = traits_block(rows)["strata"]
        assert (full["granted_in_play"]["rows"], full["balanced"]["rows"]) == (4, 5)
        assert traits_block(without_g2)["strata"]["granted_in_play"]["rows"] == 3
        assert traits_block(without_g2)["strata"]["balanced"]["rows"] == 5
        assert traits_block(without_g8)["strata"]["granted_in_play"]["rows"] == 4
        assert traits_block(without_g8)["strata"]["balanced"]["rows"] == 4

    def test_the_other_blocks_never_read_job_status(self) -> None:
        rows = _granted_rows()
        stripped = [{key: value for key, value in row.items() if key != "job_status"} for row in rows]

        with_status, without = traits_block(rows), traits_block(stripped)

        for layer in LAYERS:
            assert with_status["strata"][layer] == without["strata"][layer]
        assert with_status["balance_split"] == without["balance_split"]
        assert with_status["dominant_with_condition"] == without["dominant_with_condition"]

    @pytest.mark.parametrize(
        "rows",
        [[judged_row(), engine_rejected()], [judged_row(job_status=None), engine_rejected(job_status=None)]],
        ids=["no-key", "exporter-none"],
    )
    def test_a_sweep_input_is_not_applicable(self, rows: list[dict[str, Any]]) -> None:
        strata = traits_block(rows)["strata"]

        assert strata["granted_in_play"] == {
            "applicable": False,
            "rows": 0,
            "engine_ok": 0,
            "typed": None,
            "conditioned": None,
            "drawback": None,
            "unmodeled": None,
            "label": GRANTED_LABEL,
        }
        assert strata["balanced"] is not None
        assert strata["balanced"]["rows"] == 1

    def test_a_play_input_with_no_granted_row_is_applicable_and_empty(self) -> None:
        granted = traits_block([judged_row(job_status="declined", final_attempt=True)])["strata"]["granted_in_play"]

        assert granted["applicable"] is True
        assert granted["rows"] == 0
        for trait in TRAITS:
            assert _counts(granted[trait]) == (0, 0, 0)
            assert granted[trait]["rate"] is None
            assert granted[trait]["wilson_95"] is None

    def test_the_label_states_the_proxy_and_the_rubric(self) -> None:
        assert "proxy for implemented-or-reachable (granted to a player in play)" in GRANTED_LABEL
        assert "never gameplay usefulness" in GRANTED_LABEL
        assert "skills.use_count" in GRANTED_LABEL
        assert "not the balanced stratum" in GRANTED_LABEL
        assert "A lower-layer pass is not promoted into this layer" in GRANTED_LABEL


class TestNotes:
    @pytest.mark.parametrize("note", [TRAITS_NOTE, OFFER_CANDIDATES_NOTE, COMPARE_NOTE])
    def test_a_simulator_result_not_usefulness(self, note: str) -> None:
        assert "simulator-measurable result, not gameplay usefulness" in note

    def test_the_traits_note_separates_the_typed_rates(self) -> None:
        assert "differs from the typed_effects block" in TRAITS_NOTE
        assert "not recorded, never zero" in TRAITS_NOTE

    @pytest.mark.parametrize("note", [OFFER_CANDIDATES_NOTE, OFFER_CHOICE_NOTE])
    def test_the_offer_notes_say_chosen_is_play_only(self, note: str) -> None:
        assert "chosen exists only in play" in note.casefold()
        assert "not gameplay usefulness" in note

    def test_the_compare_note_names_the_after_row(self) -> None:
        assert "unmodeled is read from the after row" in COMPARE_NOTE


def _offer_rows() -> list[dict[str, Any]]:
    second = {"offer_key": "offer:sweep:0:001", "batch": 1}
    return [
        offer_row(named([make_aura()], "A"), drawback_effect_count=1),
        offer_row(named(None, "B"), drawback_effect_count=0, balance_accepted=False),
        offer_row(named(None, "C")),
        offer_row("nope", engine_accepted=False, balance_accepted=None, drawback_effect_count=1),
        offer_row(named(None, "D"), **second, final_attempt=False, drawback_effect_count=1),
        offer_row(named(None, "E"), **second, drawback_effect_count=1),
    ]


class TestOfferCandidates:
    def test_the_candidates_are_offer_metrics_deliverables(self) -> None:
        rows = _offer_rows()
        totals = offer_metrics(rows)["totals"]

        block = offer_candidates(rows)

        assert block["applicable"] is True
        assert block["offers"] == 2
        assert block["headline"] == "enforce"
        assert block["record"]["candidates"] == totals["deliverable_record"] == 4
        assert block["enforce"]["candidates"] == totals["deliverable_enforce"] == 3
        assert block["note"] == OFFER_CANDIDATES_NOTE

    def test_the_drawback_share_per_gate(self) -> None:
        block = offer_candidates(_offer_rows())

        record, enforce = block["record"], block["enforce"]
        assert (record["passed"], record["evaluated"], record["not_recorded"]) == (2, 3, 1)
        assert (enforce["passed"], enforce["evaluated"], enforce["not_recorded"]) == (2, 2, 1)
        assert record["wilson_95"] == wilson_interval(2, 3)
        assert "of_all_calls" not in record

    def test_a_non_offer_input_is_the_empty_shape(self) -> None:
        empty = {"candidates": 0, "not_recorded": 0, "passed": 0, "evaluated": 0, "rate": None, "wilson_95": None}

        assert offer_candidates([judged_row(), engine_rejected()]) == {
            "applicable": False,
            "offers": 0,
            "headline": "enforce",
            "record": empty,
            "enforce": empty,
            "note": OFFER_CANDIDATES_NOTE,
        }

    def test_offers_with_no_deliverable_candidate(self) -> None:
        block = offer_candidates([offer_row("nope", engine_accepted=False, balance_accepted=None)])

        assert block["applicable"] is True
        assert block["offers"] == 1
        assert block["record"]["candidates"] == 0
        assert block["record"]["rate"] is None
        assert block["enforce"]["wilson_95"] is None


def _play_row(offer: str, status: str | None, drawback: int | None = 0, **keys: object) -> dict[str, Any]:
    row = judged_row(offer_key=offer, job_status=status, final_attempt=True) | keys
    if drawback is not None:
        row["drawback_effect_count"] = drawback
    return row


def _choice_rows() -> list[dict[str, Any]]:
    return [
        # o1: resolved, the drawback candidate granted, one sibling still offered
        _play_row("o1", "granted", 1),
        _play_row("o1", "declined", 0),
        _play_row("o1", "declined", 0),
        _play_row("o1", "offered", 1),
        # o2: resolved, a non-drawback granted, one candidate without the key
        _play_row("o2", "granted", 0),
        _play_row("o2", "declined", 1),
        _play_row("o2", "declined", None),
        # o3 unresolved, o4 all declined, o5 two granted, o6 no candidate
        _play_row("o3", "offered", 1),
        _play_row("o3", "declined", 0),
        _play_row("o4", "declined", 1),
        _play_row("o4", "declined", 0),
        _play_row("o5", "granted", 1),
        _play_row("o5", "granted", 0),
        _play_row("o6", "failed", 0),
        # an earlier attempt and an un-joined row never classify an offer
        _play_row("o7", "granted", 1, final_attempt=False),
        _play_row("o8", None, 1),
    ]


class TestOfferChoice:
    def test_offers_are_classified_and_sum(self) -> None:
        block = offer_choice(_choice_rows())

        assert block["applicable"] is True
        assert (
            block["offers"],
            block["resolved"],
            block["unresolved"],
            block["all_declined"],
            block["multiple_granted"],
            block["no_candidate"],
        ) == (6, 2, 1, 1, 1, 1)
        assert block["offers"] == sum(
            block[key] for key in ("resolved", "unresolved", "all_declined", "multiple_granted", "no_candidate")
        )

    def test_candidates_exclude_pending_siblings_and_unrecorded(self) -> None:
        block = offer_choice(_choice_rows())

        assert block["candidates"] == 6
        assert block["pending_siblings"] == 1
        assert block["not_recorded"] == 1

    def test_pick_rates_and_the_pool_base_rate(self) -> None:
        block = offer_choice(_choice_rows())

        drawback, plain, pool = (
            block["pick_rate"]["drawback"],
            block["pick_rate"]["non_drawback"],
            block["pool_is_drawback"],
        )
        assert (drawback["passed"], drawback["evaluated"]) == (1, 2)
        assert (plain["passed"], plain["evaluated"]) == (1, 3)
        assert (pool["passed"], pool["evaluated"]) == (2, 5)
        assert drawback["wilson_95"] == wilson_interval(1, 2)
        assert plain["rate"] == pytest.approx(1 / 3)
        assert block["note"] == OFFER_CHOICE_NOTE

    @pytest.mark.parametrize(
        "rows",
        [_offer_rows(), [_play_row("o1", None), _play_row("o1", None)]],
        ids=["sweep", "exporter-none"],
    )
    def test_not_applicable_without_job_status(self, rows: list[dict[str, Any]]) -> None:
        block = offer_choice(rows)

        assert block == {"applicable": False, "offers": block["offers"], "note": OFFER_CHOICE_NOTE}
        assert block["offers"] >= 1


def _pair(index: int, before: dict[str, Any], after: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    shared = {"motif_id": MOTIF_A if index % 2 == 0 else MOTIF_B, "response": f"reply-{index}"}
    return judged_row(**shared) | before, judged_row(**shared) | after


def _accepted(**keys: object) -> dict[str, Any]:
    return {"balance_code": check.ACCEPTED, "balance_dominant": False, **keys}


def _dominant(**keys: object) -> dict[str, Any]:
    return {"balance_code": check.DOMINANT, "balance_dominant": True, "balance_accepted": False, **keys}


def _compare_rows() -> tuple[list[dict[str, Any]], list[dict[str, Any]]]:
    pairs = [
        _pair(0, _accepted(condition_count=0), _accepted(condition_count=0)),
        _pair(
            1,
            _dominant(condition_count=1, balance_unmodeled=False),
            _accepted(condition_count=1, balance_unmodeled=True),
        ),
        _pair(2, _accepted(), _accepted(rejudge_skipped="lineage not recorded")),
        _pair(3, {"parse_ok": False, "engine_accepted": None}, _accepted()),
        _pair(4, _accepted(), {"engine_accepted": False, "balance_code": None}),
        _pair(5, _accepted(condition_count=2), _dominant(condition_count=0, balance_unmodeled=False)),
    ]
    return [before for before, _ in pairs], [after for _, after in pairs]


class TestCompareRejudged:
    def test_moved_unmoved_and_not_comparable(self) -> None:
        result = compare_rejudged(*_compare_rows())

        assert result["schema_version"] == 1
        assert (result["rows"], result["comparable"], result["unmoved"], result["moved_count"]) == (6, 3, 1, 2)
        assert result["not_comparable"] == {
            "total": 3,
            "by_reason": {"not_judged": 1, "parse_failed": 1, "engine_rejected": 1},
        }
        assert sum(result["not_comparable"]["by_reason"].values()) == result["not_comparable"]["total"]
        assert result["comparable"] + result["not_comparable"]["total"] == result["rows"]
        assert result["code_matrix"] == {
            check.ACCEPTED: {check.ACCEPTED: 1, check.DOMINANT: 1},
            check.DOMINANT: {check.ACCEPTED: 1},
        }
        assert result["note"] == COMPARE_NOTE

    def test_a_moved_row_reads_unmodeled_and_conditions_from_the_after_row(self) -> None:
        moved = compare_rejudged(*_compare_rows())["moved"]

        assert moved == [
            {
                "index": 1,
                "motif_id": MOTIF_B,
                "before_code": check.DOMINANT,
                "after_code": check.ACCEPTED,
                "condition_count": 1,
                "unmodeled": True,
            },
            {
                "index": 5,
                "motif_id": MOTIF_B,
                "before_code": check.ACCEPTED,
                "after_code": check.DOMINANT,
                "condition_count": 0,
                "unmodeled": False,
            },
        ]

    def test_dominant_with_condition_is_per_side_beside_its_population(self) -> None:
        block = compare_rejudged(*_compare_rows())["dominant_with_condition"]

        assert block["population"] == "comparable rows"
        assert (block["comparable"], block["not_comparable"]) == (3, 3)
        before, after = block["before"], block["after"]
        assert (before["dominant_rows"], before["passed"], before["evaluated"]) == (1, 1, 1)
        assert (after["dominant_rows"], after["passed"], after["evaluated"]) == (1, 0, 1)
        assert after["wilson_95"] == wilson_interval(0, 1)

    def test_every_share_carries_its_comparable_counts(self) -> None:
        result = compare_rejudged(*_compare_rows())

        def shares(value: object) -> list[dict[str, Any]]:
            found: list[dict[str, Any]] = []
            if isinstance(value, dict):
                if any(isinstance(item, dict) and "wilson_95" in item for item in value.values()):
                    found.append(value)
                for item in value.values():
                    found.extend(shares(item))
            return found

        holders = shares(result)
        assert holders
        for holder in holders:
            assert "comparable" in holder
            assert "not_comparable" in holder

    def test_no_reply_text_reaches_the_output(self) -> None:
        result = compare_rejudged(*_compare_rows())

        assert "response" not in set(walk_keys(result))
        assert "reply-1" not in json.dumps(result)

    def test_a_length_mismatch_is_refused(self) -> None:
        before, after = _compare_rows()

        with pytest.raises(ValueError, match=r"^compare_rejudged: before has 6 rows") as raised:
            compare_rejudged(before, after[:5])

        assert str(raised.value) == (
            "compare_rejudged: before has 6 rows, after has 5; they join by position and must be one row file "
            "re-judged at each commit"
        )

    @pytest.mark.parametrize("key", ["response", "motif_id"])
    def test_a_differing_row_is_refused(self, key: str) -> None:
        before, after = _compare_rows()
        after[2] = after[2] | {key: "something else"}

        with pytest.raises(ValueError, match=r"^compare_rejudged: row 2 differs") as raised:
            compare_rejudged(before, after)

        assert str(raised.value) == (
            "compare_rejudged: row 2 differs in motif_id or response between before and after; they are not the "
            "same input"
        )
        assert "something else" not in str(raised.value)


def _write_jsonl(path: Path, rows: list[dict[str, Any]]) -> Path:
    path.write_text("".join(json.dumps(row) + "\n" for row in rows), encoding="utf-8")
    return path


class TestCompareCli:
    def test_writes_only_the_named_file_and_its_parent(self, tmp_path: Path) -> None:
        before, after = _compare_rows()
        after[1] = after[1] | {"motif_id": "player:abc near 192.0.2.10"}
        before[1] = before[1] | {"motif_id": "player:abc near 192.0.2.10"}
        inputs = tmp_path / "in"
        inputs.mkdir()
        first = _write_jsonl(inputs / "before.jsonl", before)
        second = _write_jsonl(inputs / "after.jsonl", after)
        out = tmp_path / "nested" / "dir" / "moved.json"

        code = evaluation_traits.main(["compare", str(first), str(second), "--out", str(out)])

        assert code == 0
        assert sorted(path.name for path in (tmp_path / "nested" / "dir").iterdir()) == ["moved.json"]
        assert sorted(path.name for path in tmp_path.iterdir()) == ["in", "nested"]
        text = out.read_text(encoding="utf-8")
        assert IPV4.search(text) is None
        assert IDENTITY.search(text) is None
        assert json.loads(text)["moved_count"] == 2

    def test_a_mismatch_exits_2_with_no_file(self, tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        before, after = _compare_rows()
        first = _write_jsonl(tmp_path / "before.jsonl", before)
        second = _write_jsonl(tmp_path / "after.jsonl", after[:5])
        out = tmp_path / "out" / "moved.json"

        code = evaluation_traits.main(["compare", str(first), str(second), "--out", str(out)])

        assert code == 2
        assert not out.exists()
        assert "before has 6 rows, after has 5" in capsys.readouterr().err

    def test_a_missing_input_exits_2_with_no_file(self, tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        first = _write_jsonl(tmp_path / "before.jsonl", _compare_rows()[0])
        out = tmp_path / "moved.json"

        code = evaluation_traits.main(["compare", str(first), str(tmp_path / "absent.jsonl"), "--out", str(out)])

        assert code == 2
        assert not out.exists()
        assert "absent.jsonl" in capsys.readouterr().err

    def test_an_empty_input_exits_2_with_no_file(self, tmp_path: Path, capsys: pytest.CaptureFixture[str]) -> None:
        first = _write_jsonl(tmp_path / "before.jsonl", [])
        second = _write_jsonl(tmp_path / "after.jsonl", [])
        out = tmp_path / "moved.json"

        code = evaluation_traits.main(["compare", str(first), str(second), "--out", str(out)])

        assert code == 2
        assert not out.exists()
        assert "empty" in capsys.readouterr().err
