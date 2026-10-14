"""The sweep matrix, the seeded ranking, and the run and offer loops (#659).

Clients are ``StubClient``, ``UsageLoggingClient`` and ``RecordedModelClient``
over a tmp dir; no test reaches a model (D-LLM).
"""

from __future__ import annotations

import asyncio
import dataclasses
import hashlib
import json
import os
import subprocess
import sys
from collections.abc import Callable, Iterator
from pathlib import Path

import httpx
import pytest

from isekai_oracle.balance import check
from isekai_oracle.contract import validate
from isekai_oracle.core.config import Settings, settings
from isekai_oracle.invention import evaluation, evaluation_report, evaluation_sweep
from isekai_oracle.invention.client import SKILL_MODEL_OPTIONS, RecordedModelClient, prompt_key
from isekai_oracle.invention.evaluation import Scrubber
from isekai_oracle.invention.evaluation_report import BATCH_DEADLINE_S
from isekai_oracle.invention.evaluation_sweep import SweepSession, build_matrix, build_offer_batches, rank_labels
from isekai_oracle.invention.prompt import build_prompt
from isekai_oracle.invention.service import MAX_INVENTION_JOBS_IN_FLIGHT, MIN_BALANCE_TIER
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.services.offer_service import TOP_K_MOTIFS
from isekai_oracle.tests.helpers.invention import (
    DODGE_THEN_STRIKE,
    WORLD_FLAVOR,
    StubClient,
    UsageLoggingClient,
    attached_usage,
    make_prompt_input,
    valid_response,
    verdict,
    write_recorded_response,
)

SHIPPED = [compiled.motif.id for compiled in load_shipped_motifs()]
SNEAK = "sneak_observe"
ADDRESS = "192.0.2.10"
IDENTITY_PREFIXES = ("player:", "npc:", "persona:")
WAIT_S = 30.0
"""Generous: a bound on a hang, not a performance assertion, on a runner loaded by xdist."""


@pytest.fixture
def usage() -> Iterator[evaluation.Usage]:
    with attached_usage() as attached:
        yield attached


def _session(tmp_path: Path, usage: evaluation.Usage) -> SweepSession:
    return SweepSession(
        base_url=None,
        model="test-model",
        timeout_s=300.0,
        temperature=0.7,
        options=dict(SKILL_MODEL_OPTIONS),
        rows_path=tmp_path / "sweep.jsonl",
        progress_path=tmp_path / "progress.log",
        scrub=Scrubber(),
        usage=usage,
        max_calls=None,
    )


def _matrix(
    *, motifs: list[str] | None = None, n: int = 1, seed: int = 0, existing: int = 0
) -> list[evaluation_sweep.SweepCase]:
    return build_matrix(motifs, n=n, seed=seed, existing=existing, world_flavor=WORLD_FLAVOR)


class TestBuildMatrix:
    def test_the_default_is_every_shipped_motif(self) -> None:
        cases = _matrix()

        assert [case.motif_id for case in cases] == SHIPPED
        assert len(SHIPPED) == 10

    def test_n_repeats_each_motif_with_unique_seed_bearing_names(self) -> None:
        cases = _matrix(n=3, motifs=[DODGE_THEN_STRIKE, SNEAK], seed=4)

        names = [case.name for case in cases]
        assert len(cases) == 6
        assert len(set(names)) == 6
        assert all("-s4-" in name for name in names)
        assert {case.repeat for case in cases} == {1, 2, 3}

    def test_an_unknown_motif_is_refused(self) -> None:
        with pytest.raises(LookupError, match="no_such_motif"):
            _matrix(motifs=["no_such_motif"])

    def test_the_same_seed_builds_the_same_prompts(self) -> None:
        first = [case.prompt for case in _matrix(n=2, seed=3, existing=2)]
        second = [case.prompt for case in _matrix(n=2, seed=3, existing=2)]

        assert first == second


@pytest.mark.parametrize("motif_id", SHIPPED)
def test_seed0_prompt_equals_helper_prompt(motif_id: str) -> None:
    """Every shipped motif builds; "4 of 11" was ``capture.build_cases``, not the helper."""
    (case,) = _matrix(motifs=[motif_id])

    assert case.prompt == build_prompt(make_prompt_input(motif_id=motif_id, world_flavor=WORLD_FLAVOR))


class TestRanking:
    def test_the_key_is_a_literal_sha256(self) -> None:
        expected = "32498c040f5ddb89c4a9133fdf18f20016976da1945b34bc478c9b227c694449"

        assert evaluation_sweep.ranking_key(0, "a", 0) == hashlib.sha256(b"0:a:0").hexdigest() == expected

    @pytest.mark.parametrize(
        ("seed", "index", "expected"),
        [(0, 0, ["a", "e", "b", "c", "d"]), (0, 1, ["b", "a", "e", "c", "d"]), (7, 0, ["d", "e", "a", "b", "c"])],
    )
    def test_known_orders(self, seed: int, index: int, expected: list[str]) -> None:
        assert rank_labels(list("abcde"), 5, seed=seed, index=index) == expected

    def test_k_takes_the_head_and_never_repeats(self) -> None:
        assert rank_labels(list("abcde"), 2, seed=0, index=0) == ["a", "e"]
        assert sorted(rank_labels(["a", "a", "b"], 2, seed=0, index=0)) == ["a", "b"]
        ranked = rank_labels(list("abcdefgh"), 8, seed=1, index=1)
        assert len(set(ranked)) == 8

    def test_more_than_there_are_is_refused(self) -> None:
        with pytest.raises(ValueError, match="3"):
            rank_labels(list("ab"), 3, seed=0, index=0)

    def test_input_order_does_not_matter(self) -> None:
        assert rank_labels(list("edcba"), 4, seed=2, index=3) == rank_labels(list("abcde"), 4, seed=2, index=3)

    def test_ties_break_on_the_label(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(evaluation_sweep, "ranking_key", lambda *_args: "same")

        assert rank_labels(list("cab"), 3, seed=0, index=0) == ["a", "b", "c"]

    def test_the_ranking_ignores_the_hash_seed(self) -> None:
        """``-I`` would imply ``-E`` and drop ``PYTHONHASHSEED``, so the child runs without it (R40)."""
        code = (
            "from isekai_oracle.invention.evaluation_sweep import rank_labels;"
            "print(hash('probe'));"
            "print(rank_labels(list('abcdefgh'), 5, seed=3, index=2))"
        )
        outputs = [
            subprocess.run(
                [sys.executable, "-c", code],
                env={**os.environ, "PYTHONHASHSEED": hash_seed},
                capture_output=True,
                text=True,
                check=True,
            ).stdout.splitlines()
            for hash_seed in ("1", "2")
        ]

        assert outputs[0][0] != outputs[1][0]
        assert outputs[0][-1] == outputs[1][-1]


class TestExistingSkills:
    def test_the_same_seed_selects_the_same_fixtures(self) -> None:
        first = [case.existing_stems for case in _matrix(n=2, seed=5, existing=2)]

        assert first == [case.existing_stems for case in _matrix(n=2, seed=5, existing=2)]
        assert all(len(stems) == 2 for stems in first)

    def test_seeds_vary_the_selection(self) -> None:
        selections = {
            _matrix(motifs=[DODGE_THEN_STRIKE], seed=seed, existing=2)[0].existing_stems for seed in range(8)
        }

        assert len(selections) >= 2

    def test_the_selection_is_named_by_fixture_stem(self) -> None:
        stems = {path.stem for path in validate.iter_fixtures("skill", "valid")}
        (case,) = _matrix(motifs=[DODGE_THEN_STRIKE], existing=3)

        assert set(case.existing_stems) <= stems
        assert case.prompt != build_prompt(make_prompt_input(motif_id=DODGE_THEN_STRIKE, world_flavor=WORLD_FLAVOR))

    def test_more_than_the_fixtures_hold_is_refused(self) -> None:
        available = len(validate.iter_fixtures("skill", "valid"))

        with pytest.raises(ValueError, match=str(available + 1)):
            _matrix(existing=available + 1)


def test_dry_run_lines_print_one_line_per_case() -> None:
    cases = _matrix(n=2, motifs=[DODGE_THEN_STRIKE, SNEAK], existing=1)

    lines = evaluation_sweep.dry_run_lines(cases)

    assert len(lines) == 4
    parsed = [json.loads(line) for line in lines]
    assert parsed[0]["prompt_key"] == prompt_key(cases[0].prompt)
    assert {"case", "motif_id", "seed", "repeat", "existing", "prompt_key", "prompt_chars"} <= set(parsed[0])


class TestRunCases:
    @pytest.mark.asyncio
    async def test_rows_are_appended_and_a_rerun_resumes(self, tmp_path: Path, usage: evaluation.Usage) -> None:
        session = _session(tmp_path, usage)
        cases = _matrix(n=2, motifs=[DODGE_THEN_STRIKE])
        client = StubClient(valid_response())

        assert await evaluation_sweep.run_cases(client, cases, session) == 0
        assert await evaluation_sweep.run_cases(client, cases, session) == 0

        rows = evaluation.read_rows(session.rows_path)
        assert [row["case"] for row in rows] == [case.name for case in cases]
        assert client.calls == 2
        assert rows[0]["temperature"] == 0.7
        assert rows[0]["model"] == "test-model"
        assert rows[0]["phase"] == "capture"
        assert rows[0]["max_tokens"] == SKILL_MODEL_OPTIONS["max_tokens"]

    @pytest.mark.asyncio
    async def test_max_calls_stops_the_loop(self, tmp_path: Path, usage: evaluation.Usage) -> None:
        session = dataclasses.replace(_session(tmp_path, usage), max_calls=1)

        await evaluation_sweep.run_cases(StubClient(valid_response()), _matrix(n=3, motifs=[SNEAK]), session)

        assert len(evaluation.read_rows(session.rows_path)) == 1

    @pytest.mark.asyncio
    async def test_consecutive_timeouts_stop_the_loop(self, tmp_path: Path, usage: evaluation.Usage) -> None:
        session = _session(tmp_path, usage)

        status = await evaluation_sweep.run_cases(
            StubClient(httpx.ReadTimeout("slow")), _matrix(n=4, motifs=[SNEAK]), session
        )

        assert status == 3
        assert len(evaluation.read_rows(session.rows_path)) == evaluation.CONSECUTIVE_TIMEOUT_LIMIT


def _offer_batches(
    *, motifs: list[str] | None = None, batches: int = 1, seed: int = 0, existing: int = 0
) -> list[evaluation_sweep.OfferBatch]:
    return build_offer_batches(motifs, batches=batches, seed=seed, existing=existing, world_flavor=WORLD_FLAVOR)


async def _wait_for(predicate: Callable[[], bool]) -> None:
    async with asyncio.timeout(WAIT_S):
        while not predicate():
            await asyncio.sleep(0.01)


class TestOfferBatches:
    def test_a_batch_is_the_offer_paths_candidate_count(self) -> None:
        (batch,) = _offer_batches()

        assert len(batch.candidates) == TOP_K_MOTIFS

    def test_a_batch_is_the_seeded_ranking_of_the_motifs(self) -> None:
        batches = _offer_batches(batches=8, seed=2)

        for index, batch in enumerate(batches):
            ranked = rank_labels(SHIPPED, TOP_K_MOTIFS, seed=2, index=index)
            assert [case.motif_id for case in batch.candidates] == ranked
            assert len(set(ranked)) == TOP_K_MOTIFS
        assert batches == _offer_batches(batches=8, seed=2)
        assert len({tuple(case.motif_id for case in batch.candidates) for batch in batches}) > 1

    def test_every_crossing_is_at_the_minimum_balance_tier(self) -> None:
        (batch,) = _offer_batches()

        assert {crossing.difficulty_tier for crossing in batch.crossings} == {MIN_BALANCE_TIER}
        assert {case.difficulty_tier for case in batch.candidates} == {MIN_BALANCE_TIER}

    def test_the_minted_ids_carry_no_identity_shape(self) -> None:
        for batch in _offer_batches(batches=3, seed=9):
            for crossing in batch.crossings:
                for value in (crossing.offer_id or "", crossing.actor, *crossing.event_ids):
                    assert not any(prefix in value for prefix in IDENTITY_PREFIXES)
                assert Scrubber().text(batch.offer_key) == batch.offer_key

    def test_every_candidate_shares_one_existing_selection(self) -> None:
        (batch,) = _offer_batches(existing=3)

        assert len({case.existing_stems for case in batch.candidates}) == 1
        assert len(batch.candidates[0].existing_stems) == 3

    def test_too_few_motifs_is_refused(self) -> None:
        with pytest.raises(ValueError, match=str(TOP_K_MOTIFS)):
            _offer_batches(motifs=[DODGE_THEN_STRIKE, SNEAK])

    @pytest.mark.asyncio
    async def test_two_slots_at_offer_priority_and_per_row_usage(
        self, tmp_path: Path, usage: evaluation.Usage, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        # Concurrency, not balance, is under test: a real simulation per tier would make the
        # released batch CPU-bound for seconds on a loaded runner.
        monkeypatch.setattr(check, "check_balance", lambda *_args, **_kwargs: verdict(check.ACCEPTED, 0.05))
        hold = asyncio.Event()
        client = UsageLoggingClient(hold=hold)
        session = _session(tmp_path, usage)

        task = asyncio.create_task(evaluation_sweep.run_offer_batches(client, _offer_batches(), session))
        await _wait_for(lambda: client.in_flight == MAX_INVENTION_JOBS_IN_FLIGHT)
        await asyncio.sleep(0.05)
        parked = client.in_flight
        hold.set()
        status = await asyncio.wait_for(task, WAIT_S)

        assert status == 0
        assert parked == MAX_INVENTION_JOBS_IN_FLIGHT
        assert client.max_in_flight == MAX_INVENTION_JOBS_IN_FLIGHT
        rows = evaluation.read_rows(session.rows_path)
        assert len(rows) == TOP_K_MOTIFS
        for row in rows:
            assert json.loads(row["response"])["name"] == f"Offer {row['completion_tokens']}"
            assert row["offer_key"] == "offer:sweep:0:000"
            assert row["batch"] == 0
            assert row["slot_priority"] == "offer"
            assert isinstance(row["batch_wall_s"], float)
            assert row["existing_stems"] == []
            assert row["temperature"] == 0.7
            assert row["mode"] == "offer"
            assert row["batch_resumed"] is False
        assert len({row["batch_wall_s"] for row in rows}) == 1

    @pytest.mark.asyncio
    async def test_a_partial_batch_is_completed_and_flagged(self, tmp_path: Path, usage: evaluation.Usage) -> None:
        session = _session(tmp_path, usage)
        batches = _offer_batches()
        first = dataclasses.replace(batches[0], candidates=batches[0].candidates[:1])
        await evaluation_sweep.run_offer_batches(StubClient(valid_response()), [first], session)

        await evaluation_sweep.run_offer_batches(StubClient(valid_response()), batches, session)

        rows = evaluation.read_rows(session.rows_path)
        assert len(rows) == TOP_K_MOTIFS
        assert [row["batch_resumed"] for row in rows] == [False, True, True]

    @pytest.mark.asyncio
    async def test_a_resumed_batch_still_carries_its_window(
        self, tmp_path: Path, usage: evaluation.Usage, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The wall time of a resumed batch is not the batch's, but the window it ran under is."""
        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 300.0)
        session = _session(tmp_path, usage)
        batches = _offer_batches()
        first = dataclasses.replace(batches[0], candidates=batches[0].candidates[:1])
        await evaluation_sweep.run_offer_batches(StubClient(valid_response()), [first], session)

        await evaluation_sweep.run_offer_batches(StubClient(valid_response()), batches, session)

        rows = evaluation.read_rows(session.rows_path)
        assert [(row["batch_resumed"], row[BATCH_DEADLINE_S]) for row in rows] == [
            (False, 300.0),
            (True, 300.0),
            (True, 300.0),
        ]

    @pytest.mark.asyncio
    async def test_every_row_carries_the_window_its_batch_ran_under(
        self, tmp_path: Path, usage: evaluation.Usage, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """#663: a reporter in another shell reads the window off the rows, not its own setting."""
        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 300.0)
        session = _session(tmp_path, usage)

        await evaluation_sweep.run_offer_batches(StubClient(valid_response()), _offer_batches(batches=2), session)

        rows = evaluation.read_rows(session.rows_path)
        assert len(rows) == 2 * TOP_K_MOTIFS
        for row in rows:
            assert isinstance(row[BATCH_DEADLINE_S], float)
            assert row[BATCH_DEADLINE_S] == 300.0
        for batch in (0, 1):
            assert len({row[BATCH_DEADLINE_S] for row in rows if row["batch"] == batch}) == 1

    @pytest.mark.asyncio
    async def test_the_stamp_survives_a_reporter_without_the_setting(
        self, tmp_path: Path, usage: evaluation.Usage, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 300.0)
        session = _session(tmp_path, usage)
        await evaluation_sweep.run_offer_batches(StubClient(valid_response()), _offer_batches(), session)

        monkeypatch.setattr(
            settings, "oracle_offer_deadline_s", Settings.model_fields["oracle_offer_deadline_s"].default
        )
        agg = evaluation_report.aggregate(evaluation.read_rows(session.rows_path))

        assert agg["offer"]["deadline_s"] == 300.0
        assert "deadline 300.0" in evaluation_report.render_markdown(agg)

    @pytest.mark.asyncio
    async def test_a_finished_batch_is_skipped(self, tmp_path: Path, usage: evaluation.Usage) -> None:
        session = _session(tmp_path, usage)
        client = StubClient(valid_response())

        await evaluation_sweep.run_offer_batches(client, _offer_batches(), session)
        await evaluation_sweep.run_offer_batches(client, _offer_batches(), session)

        assert client.calls == TOP_K_MOTIFS


@pytest.mark.asyncio
async def test_recorded_sweep_end_to_end(tmp_path: Path, usage: evaluation.Usage) -> None:
    cases = _matrix(motifs=[DODGE_THEN_STRIKE, SNEAK])
    fixtures = tmp_path / "fixtures"
    fixtures.mkdir()
    write_recorded_response(fixtures, cases[0].prompt, valid_response())
    session = _session(tmp_path, usage)

    await evaluation_sweep.run_cases(RecordedModelClient(fixtures), cases, session)
    agg = evaluation_report.aggregate(evaluation.read_rows(session.rows_path))
    evaluation_report.write_report(
        agg, aggregate_path=tmp_path / "aggregate.json", report_path=tmp_path / "report.md", scrub=Scrubber()
    )

    assert agg["transport"]["no_reply"] == {"count": 1, "no_usable_reply": 0, "transport_failure": 1}
    assert agg["generation_schema"]["overall"]["evaluated"] == 1
    assert agg["latency"]["overall"]["n"] == 0
    assert agg["transport"]["finish_reasons"]["n"] == 0
    assert agg["evidence"]["client_kinds"] == {"recorded": 2}
    assert (tmp_path / "report.md").read_text().startswith("# Invention sweep report")


@pytest.mark.asyncio
async def test_no_address_in_any_written_file(tmp_path: Path, usage: evaluation.Usage) -> None:
    base_url = f"http://{ADDRESS}:1234/v1"
    session = dataclasses.replace(_session(tmp_path, usage), base_url=base_url, scrub=Scrubber(base_url))
    client = StubClient(httpx.ConnectError(f"connection refused {base_url}/chat/completions"))

    await evaluation_sweep.run_cases(client, _matrix(motifs=[SNEAK]), session)
    evaluation_report.write_report(
        evaluation_report.aggregate(evaluation.read_rows(session.rows_path)),
        aggregate_path=tmp_path / "aggregate.json",
        report_path=tmp_path / "report.md",
        scrub=session.scrub,
    )

    written = sorted(path.name for path in tmp_path.iterdir())
    assert written == ["aggregate.json", "progress.log", "report.md", "sweep.jsonl"]
    for path in tmp_path.iterdir():
        assert ADDRESS not in path.read_text()
