"""The pre-row admission gate on non-player invention work, by itself, with no database (#860).

``JobAdmission`` decides whether a job may exist at all before its row is
inserted: a shed job has no ``invention_job`` row. What is pinned here is the
counting -- which cap a breach names, what ``depth`` and ``limit`` it reports,
that a reservation frees capacity exactly once, and that a ``player:`` actor is
never counted and never shed. The service's use of it (the audit row, the
done-callback release) is ``tests/integration/test_invention_admission.py``'s.
"""

from __future__ import annotations

import asyncio
import logging

import pytest

from isekai_oracle.core.config import settings
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.invention import admission
from isekai_oracle.invention.admission import JobAdmission, JobShedError, Reservation, ShedReason
from isekai_oracle.models.model_call import ModelCallKind
from isekai_oracle.tests.helpers.invention import DODGE_THEN_STRIKE
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_number, logged_text

KIND = ModelCallKind.INVENTION


@pytest.fixture
def caps(monkeypatch: pytest.MonkeyPatch) -> None:
    """Depth 4, per actor 2, per crossing 2: small enough that each cap is reached by hand."""
    monkeypatch.setattr(settings, "oracle_max_background_jobs", 4)
    monkeypatch.setattr(settings, "oracle_max_jobs_per_actor", 2)
    monkeypatch.setattr(settings, "oracle_max_jobs_per_crossing", 2)


def _admit(gate: JobAdmission, actor: str, group: str | None = None) -> Reservation:
    return gate.admit(actor, kind=KIND, motif_id=DODGE_THEN_STRIKE, group=group)


def _shed(gate: JobAdmission, actor: str, group: str | None = None) -> JobShedError:
    with pytest.raises(JobShedError) as raised:
        _admit(gate, actor, group)
    return raised.value


@pytest.mark.usefixtures("caps")
class TestCaps:
    def test_the_depth_cap_holds_however_many_admits_are_asked_for(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_max_jobs_per_actor", 50)
        gate = JobAdmission()
        reasons: list[ShedReason] = []

        for _ in range(50):
            try:
                _admit(gate, "npc:a")
            except JobShedError as shed:
                reasons.append(shed.reason)

        assert gate.depth == 4
        assert reasons == [ShedReason.QUEUE_DEPTH] * 46

    def test_the_per_actor_cap_sheds_one_actor_and_admits_the_next(self) -> None:
        gate = JobAdmission()
        _admit(gate, "npc:a")
        _admit(gate, "npc:a")

        shed = _shed(gate, "npc:a")
        _admit(gate, "npc:b")

        assert shed.reason is ShedReason.ACTOR_CAP
        assert (shed.depth, shed.limit) == (2, 2)
        assert gate.depth_for("npc:a") == 2
        assert gate.depth_for("npc:b") == 1
        assert gate.depth == 3

    def test_the_per_crossing_cap_counts_the_actor_within_its_group(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_max_jobs_per_actor", 6)
        monkeypatch.setattr(settings, "oracle_max_background_jobs", 6)
        gate = JobAdmission()
        _admit(gate, "npc:a", "group-1")
        _admit(gate, "npc:a", "group-1")

        shed = _shed(gate, "npc:a", "group-1")
        _admit(gate, "npc:a", "group-2")
        _admit(gate, "npc:b", "group-1")

        assert shed.reason is ShedReason.CROSSING_CAP
        assert (shed.depth, shed.limit) == (2, 2)
        # Neither the actor's count nor the global one was at its cap when the crossing cap shed.
        assert gate.depth_for("npc:a") == 3
        assert gate.depth == 4

    def test_the_crossing_cap_is_checked_before_the_actor_cap_and_the_actor_cap_before_depth(self) -> None:
        gate = JobAdmission()
        _admit(gate, "npc:a", "group-1")
        _admit(gate, "npc:a", "group-1")
        crossing = _shed(gate, "npc:a", "group-1")
        actor = _shed(gate, "npc:a", "group-2")
        _admit(gate, "npc:b")
        _admit(gate, "npc:b")
        depth = _shed(gate, "npc:c")

        assert [crossing.reason, actor.reason, depth.reason] == [
            ShedReason.CROSSING_CAP,
            ShedReason.ACTOR_CAP,
            ShedReason.QUEUE_DEPTH,
        ]
        assert (depth.depth, depth.limit) == (4, 4)

    def test_no_group_means_no_crossing_cap(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_max_jobs_per_actor", 4)
        gate = JobAdmission()

        for _ in range(4):
            _admit(gate, "npc:a")

        assert gate.depth == 4

    def test_a_breach_after_adopt_reports_depth_above_its_limit(self) -> None:
        gate = JobAdmission()
        for actor in ("npc:a", "npc:b", "npc:c", "npc:d", "npc:e"):
            gate.adopt(actor)

        shed = _shed(gate, "npc:f")

        assert shed.reason is ShedReason.QUEUE_DEPTH
        assert (shed.depth, shed.limit) == (5, 4)
        assert shed.depth > shed.limit

    def test_the_error_carries_the_actor_and_the_motif(self) -> None:
        gate = JobAdmission()
        _admit(gate, "npc:a")
        _admit(gate, "npc:a")

        shed = _shed(gate, "npc:a")

        assert (shed.actor, shed.motif_id) == ("npc:a", DODGE_THEN_STRIKE)

    def test_limits_are_read_at_call_time(self, monkeypatch: pytest.MonkeyPatch) -> None:
        gate = JobAdmission()
        _admit(gate, "npc:a")
        _admit(gate, "npc:b")
        monkeypatch.setattr(settings, "oracle_max_background_jobs", 2)

        shed = _shed(gate, "npc:c")
        monkeypatch.setattr(settings, "oracle_max_background_jobs", 3)
        _admit(gate, "npc:c")

        assert (shed.reason, shed.limit) == (ShedReason.QUEUE_DEPTH, 2)
        assert gate.depth == 3


@pytest.mark.usefixtures("caps")
class TestRelease:
    def test_release_frees_capacity_exactly_once(self) -> None:
        gate = JobAdmission()
        first = _admit(gate, "npc:a")
        _admit(gate, "npc:a")

        first.release()
        first.release()

        assert gate.depth == 1
        assert gate.depth_for("npc:a") == 1
        _admit(gate, "npc:a")
        _shed(gate, "npc:a")

    def test_release_takes_the_finished_task_a_done_callback_passes(self) -> None:
        gate = JobAdmission()
        reservation = _admit(gate, "npc:a")

        reservation.release(object())

        assert gate.depth == 0

    @pytest.mark.asyncio
    async def test_a_done_callback_frees_the_reservation_when_the_task_ends(self) -> None:
        gate = JobAdmission()
        reservation = _admit(gate, "npc:a")
        finish = asyncio.Event()

        async def job() -> None:
            await finish.wait()

        task = asyncio.create_task(job())
        task.add_done_callback(reservation.release)
        await asyncio.sleep(0)
        assert gate.depth == 1

        finish.set()
        await task
        await asyncio.sleep(0)

        assert gate.depth == 0

    def test_counters_are_outstanding_only_within_a_group(self) -> None:
        gate = JobAdmission()
        first = _admit(gate, "npc:a", "group-1")
        _admit(gate, "npc:a", "group-1")

        first.release()

        _admit(gate, "npc:a", "group-1")
        assert gate.depth == 2

    def test_entries_are_dropped_at_zero_across_many_groups(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_max_background_jobs", 100)
        monkeypatch.setattr(settings, "oracle_max_jobs_per_actor", 100)
        gate = JobAdmission()
        reservations = [_admit(gate, f"npc:{index % 3}", f"group-{index}") for index in range(30)]

        for reservation in reservations:
            reservation.release()

        assert gate.depth == 0
        assert gate._by_actor == {}
        assert gate._by_group_actor == {}


@pytest.mark.usefixtures("caps")
class TestPlayersAndAdoption:
    def test_a_player_is_never_counted_and_never_shed(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(settings, "oracle_max_background_jobs", 1)
        monkeypatch.setattr(settings, "oracle_max_jobs_per_actor", 1)
        monkeypatch.setattr(settings, "oracle_max_jobs_per_crossing", 1)
        gate = JobAdmission()
        _admit(gate, "npc:a")

        reservations = [_admit(gate, "player:1", "group-1") for _ in range(12)]

        assert gate.depth == 1
        assert gate.depth_for("player:1") == 0
        for reservation in reservations:
            reservation.release()
        assert gate.depth == 1

    def test_adopt_counts_past_every_cap_and_never_sheds(self) -> None:
        gate = JobAdmission()

        reservations = [gate.adopt("npc:a") for _ in range(6)]

        assert gate.depth == 6
        assert gate.depth_for("npc:a") == 6
        for reservation in reservations:
            reservation.release()
        assert gate.depth == 0

    def test_adopting_a_player_counts_nothing(self) -> None:
        gate = JobAdmission()

        gate.adopt("player:1")

        assert gate.depth == 0


@pytest.mark.usefixtures("caps")
class TestShedLog:
    def test_a_shed_logs_one_warning_carrying_the_breached_counter_and_the_request_context(self) -> None:
        gate = JobAdmission()
        _admit(gate, "npc:a", "group-1")
        _admit(gate, "npc:a", "group-1")

        with capture_logs(admission.LOGGER, logging.WARNING) as records:
            _shed(gate, "npc:a", "group-1")

        [record] = logged_named(records, "invention_job_shed")
        assert record.levelno == logging.WARNING
        assert admission.LOGGER.name == "isekai_oracle.invention.admission"
        assert logged_text(record, "actor") == "npc:a"
        assert logged_text(record, "motif_id") == DODGE_THEN_STRIKE
        assert logged_text(record, "kind") == ModelCallKind.INVENTION.value
        assert logged_text(record, "reason") == ShedReason.CROSSING_CAP.value
        assert logged_text(record, "group") == "group-1"
        assert logged_number(record, "depth") == 2
        assert logged_number(record, "limit") == 2
        assert set(get_logging_context()) <= set(record.__dict__)

    @pytest.mark.parametrize(
        ("reason", "depth", "limit"),
        [(ShedReason.ACTOR_CAP, 2, 2), (ShedReason.QUEUE_DEPTH, 4, 4)],
    )
    def test_the_record_pins_depth_and_limit_per_reason(self, reason: ShedReason, depth: int, limit: int) -> None:
        gate = JobAdmission()
        _admit(gate, "npc:a")
        _admit(gate, "npc:a")
        if reason is ShedReason.QUEUE_DEPTH:
            _admit(gate, "npc:b")
            _admit(gate, "npc:b")

        with capture_logs(admission.LOGGER, logging.WARNING) as records:
            shed = _shed(gate, "npc:a" if reason is ShedReason.ACTOR_CAP else "npc:c")

        [record] = logged_named(records, "invention_job_shed")
        assert shed.reason is reason
        assert (shed.depth, shed.limit) == (depth, limit)
        assert (logged_number(record, "depth"), logged_number(record, "limit")) == (depth, limit)
        assert record.__dict__["group"] is None

    def test_an_admit_logs_nothing(self) -> None:
        gate = JobAdmission()

        with capture_logs(admission.LOGGER, logging.DEBUG) as records:
            _admit(gate, "npc:a")

        assert records == []


class TestFanOutGroup:
    def test_the_group_is_none_outside_a_block_and_stable_inside_one(self) -> None:
        assert admission.current_group() is None

        with admission.fan_out_group():
            first = admission.current_group()
            assert first is not None
            assert admission.current_group() == first

        with admission.fan_out_group():
            second = admission.current_group()

        assert second is not None
        assert second != first
        assert admission.current_group() is None

    def test_the_group_is_reset_when_the_block_raises(self) -> None:
        seen: list[str | None] = []

        def fan_out_then_fail() -> None:
            with admission.fan_out_group():
                seen.append(admission.current_group())
                raise RuntimeError

        with pytest.raises(RuntimeError):
            fan_out_then_fail()

        assert seen[0] is not None
        assert admission.current_group() is None


class TestPerLoopInstance:
    @pytest.mark.asyncio
    async def test_one_instance_per_running_loop(self) -> None:
        first = admission.job_admission()

        assert admission.job_admission() is first
        assert isinstance(first, JobAdmission)

    def test_a_new_loop_gets_a_new_instance(self) -> None:
        async def current() -> JobAdmission:
            return admission.job_admission()

        instances: list[JobAdmission] = []
        for _ in range(2):
            loop = asyncio.new_event_loop()
            try:
                instances.append(loop.run_until_complete(current()))
            finally:
                loop.close()

        assert instances[0] is not instances[1]
