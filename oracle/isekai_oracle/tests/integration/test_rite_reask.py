"""The bravest's rite is asked for once more when its first reply is refused, and released if it still fails (#1255).

A validator or balance refusal of a rite's first reply earns exactly one further ask, which says why
the first was refused and is judged by the same gate. A rite job that ends with no rite banked or
granted deletes the once-per-body claim in the transaction of its final status, so besting the
bravest again earns another attempt; the body's slot-purchase unlock stays.

D-LLM: no test calls a model. The recorded cases go through ``RecordedModelClient`` and the real
validator and balance gate, over hand-authored replies in ``fixtures/rite_reask/``. The second ask's
reply is filed under the exact hash of the prompt that must be built for it, and the refused one under
the motif, so a second prompt built wrongly is served the refused reply and fails the test. The bound,
redrive and race cases use scripted clients.
"""

from __future__ import annotations

import asyncio
import dataclasses
import json
import logging
from collections.abc import Awaitable, Callable
from pathlib import Path
from unittest.mock import AsyncMock
from uuid import UUID

import jsonschema
import pytest
from sqlalchemy import select, update
from sqlalchemy.exc import DBAPIError
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import SocialBreakState
from isekai_oracle.core.config import settings
from isekai_oracle.db import session as db_session
from isekai_oracle.floors import curves
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import BY_MOTIF_DIRNAME, ModelOutputError, RecordedModelClient
from isekai_oracle.invention.prompt import build_prompt
from isekai_oracle.invention.schema import skill_output_schema
from isekai_oracle.models.activity_log import ActivityAction
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import body_service, ingested_event_service, teaching_service
from isekai_oracle.tests.helpers.invention import (
    DODGE_THEN_STRIKE,
    DRAIN_TIMEOUT_S,
    GATE_TIMEOUT_S,
    HELD_BOUND_S,
    GatedClient,
    StubClient,
    _reload,
    _serve,
    _skill_count,
    make_crossing,
    make_prompt_input,
    model_calls_for,
    release_and_drain,
    write_recorded_response,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_number, logged_text
from isekai_oracle.tests.integration.link_service.conftest import _bravest_break
from isekai_oracle.tests.integration.support.bodies import LOCK_NOT_AVAILABLE, body_rows
from isekai_oracle.tests.integration.support.captures import pin_world_flavor
from isekai_oracle.tests.integration.support.credit import committed_claim
from isekai_oracle.tests.integration.support.floors import (
    BRAVEST_ACTOR,
    BRAVEST_EVENT_ID,
    BRAVEST_FLOOR,
    BravestStats,
    floor_with_bravest,
)
from isekai_oracle.tests.integration.support.invention import _taught_jobs, audit_rows
from isekai_oracle.tests.integration.support.offers import _request
from isekai_oracle.tests.integration.support.runs import death

pytestmark = pytest.mark.asyncio

FIXTURES = Path(__file__).resolve().parents[1] / "fixtures" / "rite_reask"
BOSS = "enemy:boss"
BRAVEST_LINE = "Hesk stands where the stair narrows."
"""The staged bravest's own ``text`` (``floor_with_bravest``): what a talked-down rite's prompt carries."""
PROSE = "I would rather not say."
"""A reply that lands and cannot be parsed into a skill document."""
SERVICE_LOGGER = logging.getLogger(invention_service.__name__)

Maker = async_sessionmaker[AsyncSession]
Besting = Callable[[AsyncSession, str], Awaitable[UUID | None]]


def _reply(name: str) -> str:
    return str(json.loads((FIXTURES / f"{name}.json").read_text(encoding="utf-8"))["response"])


REFUSED_VALIDATION = _reply("refused_validation")
REFUSED_BALANCE = _reply("refused_balance")
ACCEPTED = _reply("accepted")

KILL_TIER = curves.telegraph_tier(BRAVEST_FLOOR)
TALK_TIER = 1
"""``make_ctx``'s own telegraph tier, which a talked-down rite's crossing takes."""


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    pin_world_flavor(monkeypatch)


@pytest.fixture(autouse=True)
async def bravest_floor(session: AsyncSession) -> None:
    await floor_with_bravest(session, settings.world_id)


async def _enqueue_kill(session: AsyncSession, actor: str, *, t_ms: int = 5) -> UUID | None:
    killed = death(BRAVEST_ACTOR, BRAVEST_FLOOR).model_copy(update={"killer": actor, "t_ms": t_ms})
    return await teaching_service.maybe_enqueue_chorus_reward(session, settings.world_id, killed)


async def _kill(session: AsyncSession, actor: str) -> UUID | None:
    """Kill the bravest and let whatever that enqueued finish. Not ``ingest``: credit would move the prompt."""
    job_id = await _enqueue_kill(session, actor)
    await invention_service.drain_jobs()
    return job_id


async def _talk_down(session: AsyncSession, actor: str) -> UUID | None:
    """Talk the bravest down and let whatever that enqueued finish."""
    job_id = await teaching_service.maybe_enqueue_teaching(session, _bravest_break(actor, SocialBreakState.YIELD))
    await invention_service.drain_jobs()
    return job_id


def _judged(raw: str, tier: int) -> invention_service._Outcome:
    """What the real gate says of ``raw`` at ``tier``."""
    return invention_service._judge(raw, make_crossing(difficulty_tier=tier), "hash", invention_service._Ancestry())


@dataclasses.dataclass(frozen=True)
class Recorded:
    """The recorded replies under ``directory`` for a rite of ``tier``, taught by ``teacher_text``."""

    directory: Path
    tier: int
    teacher_text: str | None = None

    def first(self, raw: str) -> None:
        """File ``raw`` under the motif: what any prompt with no capture of its own is served."""
        (self.directory / BY_MOTIF_DIRNAME).mkdir(exist_ok=True)
        path = self.directory / BY_MOTIF_DIRNAME / f"{DODGE_THEN_STRIKE}.json"
        path.write_text(json.dumps({"response": raw}), encoding="utf-8")

    def second(self, raw: str, *, refused: str) -> None:
        """File ``raw`` under the exact prompt the second ask must build after ``refused``."""
        reason = _judged(refused, self.tier).retry_reason
        assert reason is not None
        prompt_input = dataclasses.replace(make_prompt_input(), teacher_text=self.teacher_text, refusal=reason)
        write_recorded_response(self.directory, build_prompt(prompt_input), raw)


def _serve_recorded(monkeypatch: pytest.MonkeyPatch, recorded: Recorded, *replies: str) -> None:
    """Answer the first ask with ``replies[0]`` and the second, by its exact prompt, with ``replies[1]``."""
    first, second = replies
    recorded.first(first)
    recorded.second(second, refused=first)
    _serve(monkeypatch, RecordedModelClient(recorded.directory, allow_by_motif_fallback=True))


def _key(actor: str, ordinal: int = 0) -> str:
    return teaching_service._bravest_bested_key(settings.world_id, actor, BRAVEST_EVENT_ID, ordinal)


async def _released(session: AsyncSession, job_id: UUID) -> list[dict[str, object]]:
    """The ``details`` of every release audit naming ``job_id``."""
    rows = await audit_rows(session, invention_service.BRAVEST_CLAIM_RELEASE_RESOURCE_TYPE)
    assert all(row.action == ActivityAction.DELETE for row in rows)
    return [row.details for row in rows if row.resource_id == job_id]


async def _assert_released(session: AsyncSession, maker: Maker, actor: str, job_id: UUID, status: JobStatus) -> None:
    job = await _reload(session, job_id)
    assert job.status is status, job.error
    assert not await committed_claim(maker, _key(actor))
    (details,) = await _released(session, job_id)
    assert details["next_status"] == status.value


async def _assert_held(session: AsyncSession, maker: Maker, actor: str, job_id: UUID) -> None:
    assert await committed_claim(maker, _key(actor))
    assert await _released(session, job_id) == []


class TestTheFixtures:
    """The recorded cases rest on these: each reply is one a live client would pass on, and is judged as named."""

    @pytest.mark.parametrize("raw", [REFUSED_VALIDATION, REFUSED_BALANCE, ACCEPTED])
    async def test_every_reply_satisfies_the_response_schema(self, raw: str) -> None:
        jsonschema.Draft202012Validator(skill_output_schema()).validate(json.loads(raw))

    @pytest.mark.parametrize("tier", [KILL_TIER, TALK_TIER])
    async def test_the_real_gate_judges_each_reply_as_its_name_says(self, tier: int) -> None:
        invalid, harmful, fair = (_judged(raw, tier) for raw in (REFUSED_VALIDATION, REFUSED_BALANCE, ACCEPTED))

        assert (invalid.skill, invalid.balance_code) == (None, None)
        assert "budget_unreachable" in str(invalid.message)
        assert (harmful.skill, harmful.balance_code) == (None, "balance_harmful")
        assert fair.skill is not None


class TestAcceptedOnTheSecondAsk:
    async def test_a_killed_bravest_banks_the_rite(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        _serve_recorded(monkeypatch, Recorded(tmp_path, KILL_TIER), REFUSED_VALIDATION, ACCEPTED)

        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            job_id = await _kill(session, actor)

        assert job_id is not None
        job = await _reload(session, job_id)
        assert (job.status, job.attempts) == (JobStatus.OFFERED, 2)
        calls = await model_calls_for(session, job_id)
        assert len({call.prompt_hash for call in calls}) == len(calls) == 2
        reason = _judged(REFUSED_VALIDATION, KILL_TIER).retry_reason
        assert job.response_json is not None
        assert set(job.response_json) == {"raw", "document", "skill", invention_service.FIRST_REFUSAL_KEY}
        assert job.response_json[invention_service.FIRST_REFUSAL_KEY] == reason
        # The row and the skill's provenance name the second prompt, the one that was answered.
        (second,) = [call for call in calls if call.response == ACCEPTED]
        assert job.prompt_hash == second.prompt_hash
        assert job.response_json["skill"]["provenance"]["prompt_hash"] == second.prompt_hash
        await _assert_held(session, session_maker, actor, job_id)
        (reasked,) = logged_named(records, "invention_rite_reasked")
        assert logged_text(reasked, "reason") == reason
        assert logged_text(reasked, "job_id") == str(job_id)
        assert logged_named(records, "invention_bravest_claim_released") == []

    async def test_a_balance_refusal_earns_the_second_ask_too(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        assert _judged(REFUSED_BALANCE, KILL_TIER).balance_code == "balance_harmful"
        _serve_recorded(monkeypatch, Recorded(tmp_path, KILL_TIER), REFUSED_BALANCE, ACCEPTED)

        job_id = await _kill(session, actor)

        assert job_id is not None
        job = await _reload(session, job_id)
        assert (job.status, job.balance_code) == (JobStatus.OFFERED, "balance_accepted")
        await _assert_held(session, session_maker, actor, job_id)

    async def test_a_talked_down_bravest_banks_the_rite(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        _serve_recorded(monkeypatch, Recorded(tmp_path, TALK_TIER, BRAVEST_LINE), REFUSED_BALANCE, ACCEPTED)

        job_id = await _talk_down(session, actor)

        assert job_id is not None
        assert (await _reload(session, job_id)).status is JobStatus.OFFERED
        await _assert_held(session, session_maker, actor, job_id)

    async def test_the_boss_is_granted_it_on_the_spot(
        self, session: AsyncSession, session_maker: Maker, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        _serve_recorded(monkeypatch, Recorded(tmp_path, TALK_TIER, BRAVEST_LINE), REFUSED_BALANCE, ACCEPTED)

        job_id = await _talk_down(session, BOSS)

        assert job_id is not None
        assert (await _reload(session, job_id)).status is JobStatus.GRANTED
        assert await _skill_count(session, BOSS) == 1
        await _assert_held(session, session_maker, BOSS, job_id)

    async def test_the_next_offer_shows_the_rite(
        self, session: AsyncSession, actor: str, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        _serve_recorded(monkeypatch, Recorded(tmp_path, KILL_TIER), REFUSED_BALANCE, ACCEPTED)
        await _kill(session, actor)

        ready = await _request(session, actor, "offer:after-the-rite", reads_upgrades=True)

        assert [card.name for card in ready.candidates] == ["Hesk's Answer"]


class TestRefusedTwice:
    async def test_the_claim_is_released_and_the_unlock_is_kept(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        _serve_recorded(monkeypatch, Recorded(tmp_path, KILL_TIER), REFUSED_VALIDATION, REFUSED_BALANCE)

        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            job_id = await _kill(session, actor)

        assert job_id is not None
        await _assert_released(session, session_maker, actor, job_id, JobStatus.REJECTED)
        # The second reply's verdict, not the first's: the exact capture was found.
        assert str((await _reload(session, job_id)).error).startswith("balance_harmful")
        assert len(await model_calls_for(session, job_id)) == 2
        (body,) = await body_rows(session_maker, actor)
        assert body.bested_bravest_at is not None
        (details,) = await _released(session, job_id)
        assert set(details) == {"actor_ref", "job_id", "next_status", "timestamp"}
        assert details["actor_ref"] == body_service.actor_ref(actor)
        assert details["job_id"] == str(job_id)
        (line,) = logged_named(records, "invention_bravest_claim_released")
        assert logged_text(line, "actor") == actor
        assert logged_text(line, "motif_id") == DODGE_THEN_STRIKE
        assert logged_text(line, "job_id") == str(job_id)
        assert logged_text(line, "next_status") == "rejected"
        assert logged_number(line, "attempts") == 2

    async def test_killing_the_bravest_again_can_bank_a_rite(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        recorded = Recorded(tmp_path, KILL_TIER)
        _serve_recorded(monkeypatch, recorded, REFUSED_VALIDATION, REFUSED_BALANCE)
        first = await _kill(session, actor)

        recorded.first(ACCEPTED)
        second = await _kill(session, actor)

        assert second is not None
        assert second != first
        assert (await _reload(session, second)).status is JobStatus.OFFERED
        await _assert_held(session, session_maker, actor, second)
        # Paid now: a third besting earns nothing.
        assert await _kill(session, actor) is None
        assert len(await _taught_jobs(session, actor)) == 2

    async def test_the_boss_can_talk_the_bravest_down_again(
        self, session: AsyncSession, session_maker: Maker, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        recorded = Recorded(tmp_path, TALK_TIER, BRAVEST_LINE)
        _serve_recorded(monkeypatch, recorded, REFUSED_VALIDATION, REFUSED_BALANCE)
        first = await _talk_down(session, BOSS)
        assert first is not None
        await _assert_released(session, session_maker, BOSS, first, JobStatus.REJECTED)

        recorded.first(ACCEPTED)
        second = await _talk_down(session, BOSS)

        assert second is not None
        assert (await _reload(session, second)).status is JobStatus.GRANTED


class TestReleaseAndBounds:
    @pytest.mark.parametrize(
        "case",
        [
            pytest.param(((TimeoutError("gone"),), 3), id="transport"),
            pytest.param(((ModelOutputError("off schema", "{}"),), 1), id="client-refused"),
            pytest.param(((REFUSED_BALANCE, TimeoutError("gone")), 4), id="transport-on-the-second-ask"),
        ],
    )
    async def test_a_job_with_no_usable_reply_releases(
        self,
        session: AsyncSession,
        session_maker: Maker,
        actor: str,
        monkeypatch: pytest.MonkeyPatch,
        case: tuple[tuple[str | Exception, ...], int],
    ) -> None:
        script, calls = case
        client = _serve(monkeypatch, StubClient(*script))

        job_id = await _kill(session, actor)

        assert job_id is not None
        assert client.calls == calls
        assert (await _reload(session, job_id)).attempts == calls
        await _assert_released(session, session_maker, actor, job_id, JobStatus.FAILED)

    async def test_a_job_bound_timeout_releases(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "invention_job_bound_s", HELD_BOUND_S)
        client = _serve(monkeypatch, GatedClient(ACCEPTED))

        try:
            job_id = await _enqueue_kill(session, actor)
            await asyncio.wait_for(client.entered.wait(), GATE_TIMEOUT_S)
            await asyncio.wait_for(invention_service.drain_jobs(), DRAIN_TIMEOUT_S)
        finally:
            await release_and_drain([client], invention_service.drain_jobs)

        assert job_id is not None
        await _assert_released(session, session_maker, actor, job_id, JobStatus.FAILED)

    async def test_a_crash_releases(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        def broken(*_args: object) -> invention_service._Outcome:
            msg = "judge broke"
            raise RuntimeError(msg)

        _serve(monkeypatch, StubClient(ACCEPTED))
        monkeypatch.setattr(invention_service, "_judge", broken)

        job_id = await _kill(session, actor)

        assert job_id is not None
        await _assert_released(session, session_maker, actor, job_id, JobStatus.FAILED)

    async def test_an_unknown_motif_releases_with_no_call(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        await floor_with_bravest(session, settings.world_id, stats=BravestStats(motif_id="mined:nobody_mined_this"))
        client = _serve(monkeypatch, StubClient(ACCEPTED))

        job_id = await _kill(session, actor)

        assert job_id is not None
        assert client.calls == 0
        await _assert_released(session, session_maker, actor, job_id, JobStatus.FAILED)

    async def test_an_unparseable_first_reply_earns_no_second_ask(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        client = _serve(monkeypatch, StubClient(PROSE, PROSE, ACCEPTED))

        job_id = await _kill(session, actor)

        assert job_id is not None
        assert client.calls == 2
        await _assert_released(session, session_maker, actor, job_id, JobStatus.REJECTED)

    async def test_a_malformed_second_reply_earns_no_third_ask(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        client = _serve(monkeypatch, StubClient(REFUSED_BALANCE, PROSE, ACCEPTED))

        job_id = await _kill(session, actor)

        assert job_id is not None
        assert client.calls == 2
        await _assert_released(session, session_maker, actor, job_id, JobStatus.REJECTED)
        assert str((await _reload(session, job_id)).error).startswith("unparseable")

    async def test_the_worst_case_is_nine_call_attempts(
        self, session: AsyncSession, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        lost = TimeoutError("gone")
        client = _serve(
            monkeypatch, StubClient(lost, lost, PROSE, lost, lost, REFUSED_BALANCE, lost, lost, REFUSED_VALIDATION)
        )

        job_id = await _kill(session, actor)

        assert job_id is not None
        job = await _reload(session, job_id)
        assert (client.calls, job.attempts, job.status) == (9, 9, JobStatus.REJECTED)

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_body_that_ended_mid_job_loses_only_its_own_claim(
        self, session: AsyncSession, session_maker: Maker, actor: str
    ) -> None:
        old = await _enqueue_kill(session, actor)
        await body_service.end_current_body(session, actor)
        await session.commit()
        assert await _enqueue_kill(session, actor, t_ms=6) is not None
        assert old is not None

        await invention_service.run_job(old, StubClient(REFUSED_BALANCE))

        assert (await _reload(session, old)).status is JobStatus.REJECTED
        assert not await committed_claim(session_maker, _key(actor, 0))
        assert await committed_claim(session_maker, _key(actor, 1))

    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_claim_already_gone_is_not_reported_released(self, session: AsyncSession, actor: str) -> None:
        job_id = await _enqueue_kill(session, actor)
        assert job_id is not None
        assert await ingested_event_service.release_claim(session, _key(actor))
        await session.commit()

        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            await invention_service.run_job(job_id, StubClient(REFUSED_BALANCE))

        assert (await _reload(session, job_id)).status is JobStatus.REJECTED
        assert await _released(session, job_id) == []
        assert logged_named(records, "invention_bravest_claim_released") == []


class _MeddlingClient(StubClient):
    """A stub that runs ``meddle`` while its first call is in flight, as another worker would."""

    def __init__(self, reply: str, meddle: Callable[[], Awaitable[None]]) -> None:
        super().__init__(reply)
        self._meddle = meddle

    async def complete(self, prompt: str) -> str:
        reply = await super().complete(prompt)
        if self.calls == 1:
            await self._meddle()
        return reply


async def _steal(actor: str) -> None:
    """Another worker's claim: the row still reads ``running``, under a token that is not this task's."""
    async with db_session.async_session_maker() as session:
        await session.execute(
            update(InventionJob)
            .where(col(InventionJob.actor) == actor)
            .values(response_json={invention_service.CLAIM_MARKER_KEY: "thief", "rite_claim": _key(actor)})
        )
        await session.commit()


async def _retire(actor: str) -> None:
    async with db_session.async_session_maker() as session:
        await session.execute(
            update(InventionJob).where(col(InventionJob.actor) == actor).values(status=JobStatus.DECLINED)
        )
        await session.commit()


class TestRedriveAndRaces:
    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_redriven_job_carrying_the_refusal_makes_only_the_second_ask(
        self, session: AsyncSession, session_maker: Maker, actor: str
    ) -> None:
        job_id = await _enqueue_kill(session, actor)
        assert job_id is not None
        job = await _reload(session, job_id)
        job.response_json = {
            **(job.response_json or {}),
            invention_service.CLAIM_MARKER_KEY: "a dead task's",
            invention_service.FIRST_REFUSAL_KEY: "validation: the stored reason",
        }
        await session.commit()
        client = StubClient(REFUSED_BALANCE)

        await invention_service.run_job(job_id, client)

        assert client.calls == 1
        (call,) = await model_calls_for(session, job_id)
        assert "validation: the stored reason" in call.prompt
        await _assert_released(session, session_maker, actor, job_id, JobStatus.REJECTED)

    async def test_a_retryable_error_in_the_second_ask_keeps_the_claim_and_redrives_only_that_ask(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        judge = invention_service._judge

        def losing_the_second(
            raw: str,
            crossing: MotifCrossing,
            prompt_hash: str,
            ancestry: invention_service._Ancestry,
            taught_by: str | None = None,
        ) -> invention_service._Outcome:
            if raw == ACCEPTED:
                msg = "the database went away"
                raise OSError(msg)
            return judge(raw, crossing, prompt_hash, ancestry, taught_by)

        with monkeypatch.context() as patched:
            _serve(patched, StubClient(REFUSED_BALANCE, ACCEPTED))
            patched.setattr(invention_service, "_judge", losing_the_second)
            job_id = await _kill(session, actor)
        assert job_id is not None
        assert (await _reload(session, job_id)).status is JobStatus.RUNNING
        await _assert_held(session, session_maker, actor, job_id)

        redriven = StubClient(ACCEPTED)
        await invention_service.redrive_unfinished(session, redriven)
        await invention_service.drain_jobs()

        assert redriven.calls == 1
        assert (await _reload(session, job_id)).status is JobStatus.OFFERED
        await _assert_held(session, session_maker, actor, job_id)

    @pytest.mark.usefixtures("stolen_claim")
    async def test_a_lost_claim_releases_nothing(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _serve(monkeypatch, StubClient(REFUSED_BALANCE))

        job_id = await _kill(session, actor)

        assert job_id is not None
        await _assert_held(session, session_maker, actor, job_id)

    @pytest.mark.parametrize("reply", [REFUSED_BALANCE, PROSE, ACCEPTED], ids=["refused", "prose", "accepted"])
    async def test_a_claim_stolen_during_the_first_ask_writes_nothing_and_asks_nothing_more(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch, reply: str
    ) -> None:
        client = _serve(monkeypatch, _MeddlingClient(reply, lambda: _steal(actor)))

        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            job_id = await _kill(session, actor)

        assert job_id is not None
        assert client.calls == (2 if reply == PROSE else 1)
        job = await _reload(session, job_id)
        assert job.status is JobStatus.RUNNING
        assert (job.response_json or {})[invention_service.CLAIM_MARKER_KEY] == "thief"
        assert len(logged_named(records, "invention_job_claim_lost")) == 1
        assert logged_named(records, "invention_rite_reasked") == []
        await _assert_held(session, session_maker, actor, job_id)

    async def test_the_boss_is_not_granted_a_rite_whose_claim_was_stolen(
        self, session: AsyncSession, session_maker: Maker, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _serve(monkeypatch, _MeddlingClient(ACCEPTED, lambda: _steal(BOSS)))

        job_id = await _talk_down(session, BOSS)

        assert job_id is not None
        assert await _skill_count(session, BOSS) == 0
        await _assert_held(session, session_maker, BOSS, job_id)


class TestRetiredWhileWaiting:
    async def _seed(self, session: AsyncSession, actor: str, response_json: dict[str, object]) -> UUID:
        crossing = make_crossing(actor=actor)
        job = InventionJob(
            actor=actor,
            motif_id=crossing.motif_id,
            crossing_json=invention_service.crossing_to_json(crossing),
            status=JobStatus.DECLINED,
            response_json=response_json,
        )
        session.add(job)
        await session.commit()
        await session.refresh(job)
        return job.id

    async def test_the_carried_keys_are_cleared_with_the_token(self, session: AsyncSession, actor: str) -> None:
        job_id = await self._seed(
            session, actor, {"_claim_token": "t", "rite_claim": _key(actor), "first_refusal": "validation: x"}
        )

        await invention_service._clear_claim_marker(session, job_id)

        assert (await _reload(session, job_id)).response_json is None

    @pytest.mark.parametrize(
        "answered",
        [{"raw": "{}", "first_refusal": "validation: x"}, {"_claim_token": "t", "raw": "{}"}, {"first_refusal": "x"}],
    )
    async def test_an_answer_or_an_unclaimed_row_is_left_alone(
        self, session: AsyncSession, actor: str, answered: dict[str, object]
    ) -> None:
        job_id = await self._seed(session, actor, answered)

        await invention_service._clear_claim_marker(session, job_id)

        assert (await _reload(session, job_id)).response_json == answered

    async def test_a_rite_retired_before_its_second_ask_makes_no_second_call(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        hold = invention_service._hold_first_refusal

        async def hold_then_retire(
            work_session: AsyncSession, job: invention_service._ClaimedJob, reason: str
        ) -> bool:
            held = await hold(work_session, job, reason)
            await _retire(actor)
            return held

        client = _serve(monkeypatch, StubClient(REFUSED_BALANCE, ACCEPTED))
        monkeypatch.setattr(invention_service, "_hold_first_refusal", hold_then_retire)

        with capture_logs(SERVICE_LOGGER) as records:
            job_id = await _kill(session, actor)

        assert job_id is not None
        assert logged_named(records, "invention_job_crashed") == []
        assert client.calls == 1
        job = await _reload(session, job_id)
        assert (job.status, job.response_json) == (JobStatus.DECLINED, None)
        await _assert_held(session, session_maker, actor, job_id)

    async def test_a_rite_retired_before_its_first_ask_makes_no_call(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        stamp = invention_service._stamp_prompt

        async def stamp_then_retire(
            work_session: AsyncSession,
            job: invention_service._ClaimedJob,
            ancestry: invention_service._Ancestry,
            refusal: str | None,
        ) -> tuple[str, str]:
            stamped = await stamp(work_session, job, ancestry, refusal)
            await _retire(actor)
            return stamped

        client = _serve(monkeypatch, StubClient(ACCEPTED))
        monkeypatch.setattr(invention_service, "_stamp_prompt", stamp_then_retire)

        with capture_logs(SERVICE_LOGGER) as records:
            job_id = await _kill(session, actor)

        assert job_id is not None
        assert client.calls == 0
        assert logged_named(records, "invention_job_crashed") == []
        job = await _reload(session, job_id)
        assert (job.status, job.response_json) == (JobStatus.DECLINED, None)
        await _assert_held(session, session_maker, actor, job_id)

    async def test_a_rite_retired_during_its_first_ask_stores_no_refusal(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        client = _serve(monkeypatch, _MeddlingClient(REFUSED_BALANCE, lambda: _retire(actor)))

        with capture_logs(SERVICE_LOGGER, logging.INFO) as records:
            job_id = await _kill(session, actor)

        assert job_id is not None
        assert client.calls == 1
        assert (await _reload(session, job_id)).status is JobStatus.DECLINED
        assert logged_named(records, "invention_rite_reasked") == []
        await _assert_held(session, session_maker, actor, job_id)


@pytest.mark.usefixtures("parked_invention_jobs")
class TestClaimPredicates:
    """The compare-and-swaps behind a release, driven directly: each guard alone must refuse a row it does not own."""

    async def _claimed(self, session: AsyncSession, actor: str, status: JobStatus = JobStatus.RUNNING) -> UUID:
        """A rite's job another part of the test owns under the token ``mine``."""
        job_id = await _enqueue_kill(session, actor)
        assert job_id is not None
        job = await _reload(session, job_id)
        job.status = status
        job.response_json = {invention_service.CLAIM_MARKER_KEY: "mine", invention_service.RITE_CLAIM_KEY: _key(actor)}
        await session.commit()
        return job_id

    @pytest.mark.parametrize(
        ("status", "token", "found"),
        [
            pytest.param(JobStatus.RUNNING, "mine", True, id="owned"),
            pytest.param(JobStatus.RUNNING, "theirs", False, id="another-token"),
            pytest.param(JobStatus.DECLINED, "mine", False, id="not-running"),
        ],
    )
    async def test_only_an_owned_running_row_yields_its_claim(
        self, session: AsyncSession, actor: str, status: JobStatus, token: str, *, found: bool
    ) -> None:
        job_id = await self._claimed(session, actor, status)

        earned = await invention_service._lock_earned_rite(
            session, invention_service._JudgedJob(job_id=job_id, attempts=1, claim_token=token)
        )

        assert (earned is not None and earned.claim_key == _key(actor)) is found

    async def test_the_row_is_locked_until_the_caller_commits(
        self, session: AsyncSession, session_maker: Maker, actor: str
    ) -> None:
        job_id = await self._claimed(session, actor)
        judged = invention_service._JudgedJob(job_id=job_id, attempts=1, claim_token="mine")
        assert await invention_service._lock_earned_rite(session, judged) is not None

        async with session_maker() as probe:
            with pytest.raises(DBAPIError) as refused:
                await probe.execute(
                    select(col(InventionJob.id)).where(col(InventionJob.id) == job_id).with_for_update(nowait=True)
                )

        assert getattr(refused.value.orig, "sqlstate", None) == LOCK_NOT_AVAILABLE

    async def test_a_write_that_lost_the_row_releases_nothing_even_with_a_claim_in_hand(
        self, session: AsyncSession, session_maker: Maker, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        job_id = await self._claimed(session, actor)
        in_hand = invention_service._EarnedRite(actor=actor, motif_id=DODGE_THEN_STRIKE, claim_key=_key(actor))
        monkeypatch.setattr(invention_service, "_lock_earned_rite", AsyncMock(return_value=in_hand))
        judged = invention_service._JudgedJob(job_id=job_id, attempts=1, claim_token="theirs")

        landed = await invention_service._terminate(session, judged, JobStatus.REJECTED, error="refused")

        assert not landed
        await _assert_held(session, session_maker, actor, job_id)

    async def test_a_write_with_no_token_does_not_match_a_row_nobody_claimed(
        self, session: AsyncSession, actor: str
    ) -> None:
        job_id = await self._claimed(session, actor)
        job = await _reload(session, job_id)
        job.response_json = {invention_service.RITE_CLAIM_KEY: _key(actor)}
        await session.commit()

        landed = await invention_service._terminate(
            session, invention_service._JudgedJob(job_id=job_id, attempts=1), JobStatus.REJECTED, error="refused"
        )

        assert not landed

    @pytest.mark.parametrize(("token", "kept"), [("mine", True), ("theirs", False)])
    async def test_a_late_answer_lands_only_under_its_own_token(
        self, session: AsyncSession, actor: str, token: str, *, kept: bool
    ) -> None:
        job_id = await self._claimed(session, actor, JobStatus.DECLINED)
        judged = invention_service._JudgedJob(
            job_id=job_id, attempts=1, claim_token=token, response_json={"raw": ACCEPTED}
        )

        assert await invention_service._record_declined_straggler(session, judged) is kept


class TestUnchanged:
    async def test_a_refused_persona_teaching_is_asked_once(
        self, session: AsyncSession, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        client = _serve(monkeypatch, StubClient(REFUSED_BALANCE, ACCEPTED))

        job_id = await invention_service.enqueue_taught(
            session,
            invention_service.Teaching(
                actor=actor,
                event_ids=("event:1",),
                telegraph_tier=1,
                break_state="yield",
                teacher_persona_id="persona:3:0",
                teacher_text="Go on, then.",
                motif_id=DODGE_THEN_STRIKE,
            ),
        )
        await invention_service.drain_jobs()

        assert job_id is not None
        assert client.calls == 1
        assert (await _reload(session, job_id)).status is JobStatus.REJECTED
        assert await _released(session, job_id) == []

    async def test_record_mode_grants_a_balance_refused_rite_after_one_call(
        self, session: AsyncSession, session_maker: Maker, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "balance_gate", "record")
        client = _serve(monkeypatch, StubClient(REFUSED_BALANCE, ACCEPTED))

        job_id = await _talk_down(session, BOSS)

        assert job_id is not None
        assert client.calls == 1
        job = await _reload(session, job_id)
        assert (job.status, job.balance_code) == (JobStatus.GRANTED, "balance_harmful")
        await _assert_held(session, session_maker, BOSS, job_id)
