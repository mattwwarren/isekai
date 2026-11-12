"""The ``evolve`` entry on the level-up offer and the pick that takes it (RFC 0015 A4).

The oracle lists up to three held skills at or above ``EVOLVE_USAGE_GATE`` beside the
invented candidates, and acts on an ``evolve_id`` pick by queueing the picked skill's
successor through the passive route's own claim. A pick is held to what the oracle listed
on that offer (``link_service.claim_issued_entry``) and its eligibility is recomputed at
pick time.

D-LLM: no test here reaches a model. The candidate-bearing cases serve a ``StubClient``;
the pick's evolution is answered from a capture the test writes, keyed by the real prompt,
through ``RecordedModelClient``.
"""

from __future__ import annotations

import json
import logging
from collections.abc import Callable
from datetime import UTC, datetime
from pathlib import Path

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.api.link_capabilities import GameCapabilities
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.config import settings
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.client import RecordedModelClient
from isekai_oracle.invention.prompt import build_prompt
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.model_call import ModelCallKind
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.services import link_service, offer_service, skill_service
from isekai_oracle.tests.helpers.effects import make_skill_doc
from isekai_oracle.tests.helpers.invention import (
    DODGE_THEN_STRIKE,
    WORLD_FLAVOR,
    StubClient,
    _serve,
    make_prompt_input,
    model_calls_for,
    valid_response,
    write_recorded_response,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.integration.support.credit import _fire
from isekai_oracle.tests.integration.support.invention import patch_accepting_balance, track_motif
from isekai_oracle.tests.integration.support.offers import _delivered, _seed_candidate
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory

PARRY_THEN_STRIKE = "parry_then_strike"
SNEAK_OBSERVE = "sneak_observe"


@pytest.fixture(autouse=True)
def pinned_world_flavor(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "world_flavor", WORLD_FLAVOR)


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    patch_accepting_balance(monkeypatch)


@pytest.fixture
def no_model(monkeypatch: pytest.MonkeyPatch) -> StubClient:
    """The client every ``request_offer`` here resolves; its ``calls`` pin that an evolve-only offer asks no model."""
    return _serve(monkeypatch, StubClient(valid_response()))


async def _request(session: AsyncSession, actor: str, offer_id: str) -> link_service.OfferReady:
    """Ask for an offer, wait for its collection, and take the one answer the link would carry."""
    await offer_service.request_offer(session, actor=actor, level=2, offer_id=offer_id, prefetch=False)
    await offer_service.drain_offers()
    (ready,) = _delivered(actor)
    return ready


def _pick(actor: str, evolve_id: str, *, hosted: frozenset[str] | None = None) -> offer_service.EntryPick:
    return offer_service.EntryPick(hosted_actors=frozenset({actor}) if hosted is None else hosted, evolve_id=evolve_id)


async def _resolve(session: AsyncSession, offer_id: str, entry: offer_service.EntryPick) -> None:
    await offer_service.resolve_offer_choice(session, offer_id=offer_id, skill_id=None, declined=False, entry=entry)


async def _jobs(session: AsyncSession, actor: str) -> list[InventionJob]:
    session.expire_all()
    result = await session.execute(select(InventionJob).where(col(InventionJob.actor) == actor))
    return list(result.scalars().all())


async def _offer_rows(session: AsyncSession, offer_id: str) -> list[InventionJob]:
    session.expire_all()
    result = await session.execute(
        select(InventionJob).where(col(InventionJob.offer_id) == offer_id).order_by(col(InventionJob.motif_id))
    )
    return list(result.scalars().all())


async def _evolved_at(session: AsyncSession, skill_id: str) -> datetime | None:
    result = await session.execute(select(col(GrantedSkill.evolved_at)).where(col(GrantedSkill.id) == skill_id))
    stamped: datetime | None = result.scalar_one()
    return stamped


def _refusals(records: list[logging.LogRecord]) -> list[logging.LogRecord]:
    return logged_named(records, "offer_choice_unknown_skill")


class TestListing:
    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_model")
    async def test_a_skill_at_or_above_the_gate_is_listed_and_one_below_is_not(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:strong", proficiency=30.0)
        await grant_skill(actor, id="skill:weak", proficiency=20.0)

        ready = await _request(session, actor, "offer:list:1")

        assert ready.evolve == ("skill:strong",)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_model")
    async def test_the_gate_is_inclusive_and_an_evolved_skill_is_out(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:at", proficiency=25.0)
        await grant_skill(actor, id="skill:below", proficiency=24.9)
        await grant_skill(actor, id="skill:done", proficiency=80.0, evolved_at=datetime.now(UTC))

        ready = await _request(session, actor, "offer:list:2")

        assert ready.evolve == ("skill:at",)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_model")
    async def test_at_most_three_are_listed_strongest_first(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        for name, proficiency in (("a", 30.0), ("b", 50.0), ("c", 40.0), ("d", 50.0)):
            await grant_skill(actor, id=f"skill:{name}", proficiency=proficiency)

        ready = await _request(session, actor, "offer:list:3")

        assert ready.evolve == ("skill:b", "skill:d", "skill:c")

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_model")
    async def test_another_actors_skill_is_never_listed(
        self, session: AsyncSession, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
    ) -> None:
        mine, theirs = actor_factory(), actor_factory()
        await grant_skill(mine, id="skill:mine", proficiency=30.0)
        await grant_skill(theirs, id="skill:theirs", proficiency=90.0)

        ready = await _request(session, mine, "offer:list:4")

        assert ready.evolve == ("skill:mine",)

    @pytest.mark.asyncio
    async def test_candidates_and_an_evolve_entry_ride_one_offer(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _serve(monkeypatch, StubClient(valid_response(id="skill:cand:a"), valid_response(id="skill:cand:b")))
        await grant_skill(actor, id="skill:held", proficiency=30.0, motif_id=SNEAK_OBSERVE)
        await track_motif(session, actor, DODGE_THEN_STRIKE, 9.0)
        await track_motif(session, actor, PARRY_THEN_STRIKE, 7.0)

        ready = await _request(session, actor, "offer:list:5")

        assert len(ready.candidates) == 2
        assert ready.evolve == ("skill:held",)
        assert ready.exhausted is False


class TestAnOfferWithOnlyAnEvolveEntryIsNotExhausted:
    @pytest.mark.asyncio
    async def test_no_candidates_and_one_qualifying_skill(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, no_model: StubClient
    ) -> None:
        await grant_skill(actor, id="skill:only", proficiency=30.0)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            ready = await _request(session, actor, "offer:alive:1")

        assert ready.candidates == ()
        assert ready.exhausted is False
        assert ready.evolve == ("skill:only",)
        assert await _offer_rows(session, "offer:alive:1") == []
        assert no_model.calls == 0
        (collected,) = logged_named(records, "offer_collected")
        assert vars(collected)["evolve"] == 1
        assert logged_named(records, "offer_exhausted") == []

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_model")
    async def test_no_candidates_and_no_qualifying_skill_is_still_exhausted(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:weak", proficiency=10.0)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            ready = await _request(session, actor, "offer:alive:2")

        assert (ready.candidates, ready.evolve, ready.exhausted) == ((), (), True)
        assert len(logged_named(records, "offer_exhausted")) == 1
        assert vars(logged_named(records, "offer_collected")[0])["evolve"] == 0

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_model", "impatient")
    async def test_a_deadline_with_an_evolve_entry_demotes_the_running_candidate_rather_than_retiring_it(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        """An evolve entry counts as delivered, so the late candidate is demoted, not declined.

        Otherwise the retired row would be ``declined``, a resolved marker, and the player's
        evolve pick would be refused as already resolved.
        """
        await grant_skill(actor, id="skill:slow-menu", proficiency=30.0)
        await _seed_candidate(session, actor, "offer:alive:3", DODGE_THEN_STRIKE, JobStatus.RUNNING)

        ready = await _request(session, actor, "offer:alive:3")

        assert (ready.candidates, ready.exhausted, ready.evolve) == ((), False, ("skill:slow-menu",))
        assert [row.status for row in await _offer_rows(session, "offer:alive:3")] == [JobStatus.RUNNING]


class TestAFailedListingStillAnswers:
    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_model")
    async def test_a_raise_reading_the_entries_lists_none_and_logs_it(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A raise in ``_collect`` would leave the game with no answer, so it is the offer as it was."""

        async def boom(*_a: object, **_kw: object) -> list[str]:
            msg = "read failed"
            raise RuntimeError(msg)

        await grant_skill(actor, id="skill:unreadable", proficiency=30.0)
        monkeypatch.setattr(skill_service, "evolvable_skill_ids", boom)

        with capture_logs(offer_service.LOGGER, logging.ERROR) as records:
            ready = await _request(session, actor, "offer:failed:1")

        assert (ready.candidates, ready.evolve, ready.exhausted) == ((), (), True)
        (failed,) = logged_named(records, "offer_evolve_failed")
        assert logged_text(failed, "actor") == actor
        assert logged_text(failed, "offer_id") == "offer:failed:1"


class TestTheCapabilityFilterKeepsItDark:
    """Emission has no setting: a game that did not declare ``offer_entries`` is sent no entry."""

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_model")
    async def test_an_undeclared_game_is_sent_no_evolve_and_a_declared_one_is(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:dark", proficiency=30.0)
        ready = await _request(session, actor, "offer:dark:1")
        capabilities = GameCapabilities(settings.world_id)

        undeclared = capabilities.filter_candidates(actor, ready.candidates, evolve=ready.evolve, fuse=ready.fuse)
        capabilities.declare(["offer_entries"])
        declared = capabilities.filter_candidates(actor, ready.candidates, evolve=ready.evolve, fuse=ready.fuse)

        assert (list(undeclared.evolve), undeclared.exhausted) == ([], True)
        assert (list(declared.evolve), declared.exhausted) == (["skill:dark"], False)


@pytest.fixture
def capture_dir(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> Path:
    """The model client every evolution job resolves reads captures the test writes into ``tmp_path``."""
    monkeypatch.setattr(
        invention_service, "default_model_client", lambda *_a, **_kw: RecordedModelClient(directory=tmp_path)
    )
    return tmp_path


def record_evolution_of(parent: GrantedSkill, directory: Path) -> None:
    """Write the capture that answers ``parent``'s evolution, keyed by the prompt the service will build.

    The same input ``_prompt_input_for`` rebuilds for an actor with no credit: the only skill held is
    the parent. A mismatch means no capture is found and the job is rejected, which is the sensor.
    """
    parent_skill = Skill.model_validate(parent.skill_json)
    prompt = build_prompt(
        make_prompt_input(motif_id=parent.motif_id, existing_skills=[parent_skill], parent=parent_skill)
    )
    write_recorded_response(directory, prompt, json.dumps(make_skill_doc(id=f"skill:child:{parent.id}")))


class TestThePick:
    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_model")
    async def test_an_evolve_pick_queues_the_successor_and_stamps_the_parent(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, capture_dir: Path
    ) -> None:
        parent = await grant_skill(actor, id="skill:parent", proficiency=30.0)
        record_evolution_of(parent, capture_dir)
        ready = await _request(session, actor, "offer:pick:1")

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _pick(actor, "skill:parent"))
        await invention_service.drain_jobs()

        (job,) = await _jobs(session, actor)
        assert job.parent_skill_id == "skill:parent"
        assert job.offer_id is None
        assert invention_service.crossing_from_json(job.crossing_json).event_ids == ("offer:offer:pick:1",)
        (call,) = await model_calls_for(session, job.id)
        assert call.kind is ModelCallKind.EVOLUTION
        assert await _evolved_at(session, "skill:parent") is not None
        reloaded = await session.get(GrantedSkill, "skill:parent", populate_existing=True)
        assert reloaded is not None
        assert reloaded.dormant is False
        children = (
            (await session.execute(select(GrantedSkill).where(col(GrantedSkill.actor) == actor))).scalars().all()
        )
        (child,) = [row for row in children if row.id != "skill:parent"]
        assert child.skill_json["lineage"] == ["skill:parent"]
        (resolved,) = logged_named(records, "offer_resolved")
        assert vars(resolved)["skill_id"] is None
        assert vars(resolved)["declined"] is False
        assert logged_text(resolved, "evolve_id") == "skill:parent"
        assert logged_text(resolved, "parent_skill_id") == "skill:parent"
        (enqueued,) = logged_named(records, "offer_evolve_enqueued")
        assert logged_text(enqueued, "job_id") == str(job.id)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_model", "parked_invention_jobs")
    async def test_an_evolve_pick_retires_every_candidate_beside_it(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:parent", proficiency=30.0)
        for motif in (DODGE_THEN_STRIKE, PARRY_THEN_STRIKE):
            await _seed_candidate(session, actor, "offer:pick:2", motif, JobStatus.OFFERED)
        ready = await _request(session, actor, "offer:pick:2")
        assert (len(ready.candidates), ready.evolve) == (2, ("skill:parent",))

        await _resolve(session, "offer:pick:2", _pick(actor, "skill:parent"))

        assert [row.status for row in await _offer_rows(session, "offer:pick:2")] == [JobStatus.DECLINED] * 2

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_model", "parked_invention_jobs", "impatient")
    async def test_a_pick_after_a_deadline_demotion_retires_the_running_row(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:parent", proficiency=30.0)
        await _seed_candidate(session, actor, "offer:pick:3", DODGE_THEN_STRIKE, JobStatus.RUNNING)
        await _request(session, actor, "offer:pick:3")

        await _resolve(session, "offer:pick:3", _pick(actor, "skill:parent"))

        assert [row.status for row in await _offer_rows(session, "offer:pick:3")] == [JobStatus.DECLINED]
        assert len([job for job in await _jobs(session, actor) if job.parent_skill_id == "skill:parent"]) == 1


class TestALostSuccessor:
    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_model", "parked_invention_jobs")
    async def test_an_enqueue_that_loses_its_claim_is_logged_and_still_resolves_the_offer(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        async def lost(*_a: object, **_kw: object) -> None:
            return None

        await grant_skill(actor, id="skill:lost", proficiency=30.0)
        await _seed_candidate(session, actor, "offer:lost:1", DODGE_THEN_STRIKE, JobStatus.OFFERED)
        ready = await _request(session, actor, "offer:lost:1")
        monkeypatch.setattr(invention_service, "enqueue_picked_evolution", lost)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _pick(actor, "skill:lost"))

        (warning,) = logged_named(records, "offer_evolve_lost")
        assert warning.levelno == logging.WARNING
        assert logged_named(records, "offer_evolve_enqueued") == []
        assert [row.status for row in await _offer_rows(session, ready.offer_id)] == [JobStatus.DECLINED]


@pytest.mark.usefixtures("no_model", "parked_invention_jobs")
class TestRefusals:
    """Every refusal is the logged no-op the game answers with its canned fallback, and writes nothing."""

    async def _assert_refused(
        self,
        session: AsyncSession,
        records: list[logging.LogRecord],
        *,
        evolve_id: str,
        reason: str,
        owner: str | None,
    ) -> None:
        (refusal,) = _refusals(records)
        assert vars(refusal)["skill_id"] is None
        assert logged_text(refusal, "evolve_id") == evolve_id
        assert logged_text(refusal, "reason") == reason
        assert vars(refusal)["actor"] == owner
        assert logged_named(records, "offer_resolved") == []
        session.expire_all()
        queued = await session.execute(select(InventionJob).where(col(InventionJob.parent_skill_id) == evolve_id))
        assert queued.scalars().all() == []

    @pytest.mark.asyncio
    async def test_an_unknown_skill_id(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:real", proficiency=30.0)
        ready = await _request(session, actor, "offer:refuse:1")

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _pick(actor, "skill:nonexistent"))

        await self._assert_refused(
            session,
            records,
            evolve_id="skill:nonexistent",
            reason="no_such_skill",
            owner=None,
        )

    @pytest.mark.asyncio
    async def test_a_skill_below_the_gate(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:real", proficiency=30.0)
        await grant_skill(actor, id="skill:weak", proficiency=24.9)
        ready = await _request(session, actor, "offer:refuse:2")

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _pick(actor, "skill:weak"))

        await self._assert_refused(
            session,
            records,
            evolve_id="skill:weak",
            reason="not_qualifying",
            owner=actor,
        )
        assert await _evolved_at(session, "skill:weak") is None

    @pytest.mark.asyncio
    async def test_a_refusal_leaves_the_offered_candidates_alone(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:real", proficiency=30.0, motif_id=SNEAK_OBSERVE)
        await grant_skill(actor, id="skill:weak", proficiency=10.0)
        await _seed_candidate(session, actor, "offer:refuse:0", DODGE_THEN_STRIKE, JobStatus.OFFERED)
        ready = await _request(session, actor, "offer:refuse:0")

        await _resolve(session, ready.offer_id, _pick(actor, "skill:weak"))

        assert [row.status for row in await _offer_rows(session, ready.offer_id)] == [JobStatus.OFFERED]

    @pytest.mark.asyncio
    async def test_a_skill_that_already_evolved(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:real", proficiency=30.0)
        await grant_skill(actor, id="skill:done", proficiency=90.0, evolved_at=datetime.now(UTC))
        ready = await _request(session, actor, "offer:refuse:3")

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _pick(actor, "skill:done"))

        await self._assert_refused(
            session,
            records,
            evolve_id="skill:done",
            reason="not_qualifying",
            owner=actor,
        )

    @pytest.mark.asyncio
    async def test_a_skill_owned_by_an_actor_the_socket_does_not_host(
        self, session: AsyncSession, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
    ) -> None:
        mine, theirs = actor_factory(), actor_factory()
        await grant_skill(mine, id="skill:mine", proficiency=30.0)
        await grant_skill(theirs, id="skill:theirs", proficiency=30.0)
        ready = await _request(session, mine, "offer:refuse:4")

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _pick(mine, "skill:theirs"))

        await self._assert_refused(
            session,
            records,
            evolve_id="skill:theirs",
            reason="not_hosted",
            owner=theirs,
        )
        assert await _evolved_at(session, "skill:theirs") is None

    @pytest.mark.asyncio
    async def test_a_skill_owned_by_an_actor_the_invention_gate_refuses(
        self, session: AsyncSession, grant_skill: GrantSkillFactory
    ) -> None:
        npc = "npc:persona:r1:0:0"
        await grant_skill(npc, id="skill:npc", proficiency=30.0)
        link_service.mark_offer_ready(
            "offer:refuse:5", [], actor=npc, exhausted=False, entries=link_service.OfferEntries(evolve=("skill:npc",))
        )

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, "offer:refuse:5", _pick(npc, "skill:npc"))

        await self._assert_refused(
            session,
            records,
            evolve_id="skill:npc",
            reason="withheld_actor",
            owner=npc,
        )
        assert await _evolved_at(session, "skill:npc") is None

    @pytest.mark.asyncio
    async def test_an_offer_issued_to_another_actor(
        self, session: AsyncSession, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
    ) -> None:
        issued_to, owner = actor_factory(), actor_factory()
        await grant_skill(owner, id="skill:owned", proficiency=30.0)
        link_service.mark_offer_ready(
            "offer:refuse:6",
            [],
            actor=issued_to,
            exhausted=False,
            entries=link_service.OfferEntries(evolve=("skill:owned",)),
        )

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, "offer:refuse:6", _pick(owner, "skill:owned"))

        await self._assert_refused(
            session,
            records,
            evolve_id="skill:owned",
            reason="not_issued",
            owner=owner,
        )

    @pytest.mark.asyncio
    async def test_an_offer_the_oracle_never_issued(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:any", proficiency=30.0)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, "offer:never-issued", _pick(actor, "skill:any"))

        await self._assert_refused(
            session,
            records,
            evolve_id="skill:any",
            reason="not_issued",
            owner=actor,
        )
        assert await _evolved_at(session, "skill:any") is None

    @pytest.mark.asyncio
    async def test_a_restart_between_the_offer_and_the_pick_loses_the_record(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:restart", proficiency=30.0)
        ready = await _request(session, actor, "offer:refuse:7")

        link_service.reset()
        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _pick(actor, "skill:restart"))

        await self._assert_refused(session, records, evolve_id="skill:restart", reason="not_issued", owner=actor)

    @pytest.mark.asyncio
    async def test_a_fuse_pick_is_still_a_refused_no_op_that_keeps_the_evolve_record(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:fuse-bystander", proficiency=30.0)
        ready = await _request(session, actor, "offer:refuse:8")

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await offer_service.resolve_offer_choice(
                session,
                offer_id=ready.offer_id,
                skill_id=None,
                declined=False,
                entry=offer_service.EntryPick(hosted_actors=frozenset({actor}), fuse_ids=("skill:a", "skill:b")),
            )

        (refusal,) = _refusals(records)
        assert vars(refusal)["fuse_ids"] == ("skill:a", "skill:b")
        assert vars(refusal)["skill_id"] is None
        assert await _jobs(session, actor) == []
        await _resolve(session, ready.offer_id, _pick(actor, "skill:fuse-bystander"))
        assert len(await _jobs(session, actor)) == 1


@pytest.mark.usefixtures("no_model", "parked_invention_jobs")
class TestIssuanceBinding:
    @pytest.mark.asyncio
    async def test_a_skill_that_was_never_listed_is_refused_and_leaves_the_offer_usable(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        for name, proficiency in (("a", 60.0), ("b", 50.0), ("c", 40.0), ("d", 30.0)):
            await grant_skill(actor, id=f"skill:{name}", proficiency=proficiency)
        ready = await _request(session, actor, "offer:bind:1")
        assert ready.evolve == ("skill:a", "skill:b", "skill:c")

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _pick(actor, "skill:d"))
        (refusal,) = _refusals(records)
        assert logged_text(refusal, "reason") == "not_issued"
        assert await _jobs(session, actor) == []

        await _resolve(session, ready.offer_id, _pick(actor, "skill:a"))

        assert [job.parent_skill_id for job in await _jobs(session, actor)] == ["skill:a"]

    @pytest.mark.asyncio
    async def test_a_replayed_pick_on_an_evolve_only_offer_queues_nothing_more(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:once", proficiency=30.0)
        ready = await _request(session, actor, "offer:bind:2")
        await _resolve(session, ready.offer_id, _pick(actor, "skill:once"))

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _pick(actor, "skill:once"))

        # The vet runs before the claim, and the first pick already stamped ``evolved_at``.
        assert logged_text(_refusals(records)[0], "reason") == "not_qualifying"
        assert len(await _jobs(session, actor)) == 1

    @pytest.mark.asyncio
    @pytest.mark.parametrize(("first", "second"), [("skill:a", "skill:b"), ("skill:b", "skill:a")])
    async def test_the_first_accepted_pick_closes_the_whole_offer(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory, first: str, second: str
    ) -> None:
        await grant_skill(actor, id="skill:a", proficiency=40.0)
        await grant_skill(actor, id="skill:b", proficiency=30.0)
        ready = await _request(session, actor, f"offer:bind:3:{first}")

        await _resolve(session, ready.offer_id, _pick(actor, first))
        await _resolve(session, ready.offer_id, _pick(actor, second))

        assert [job.parent_skill_id for job in await _jobs(session, actor)] == [first]
        assert await _evolved_at(session, second) is None

    @pytest.mark.asyncio
    async def test_a_decline_discards_the_record_so_a_later_evolve_pick_is_refused(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:declined", proficiency=30.0)
        ready = await _request(session, actor, "offer:bind:4")
        await offer_service.resolve_offer_choice(session, offer_id=ready.offer_id, skill_id=None, declined=True)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _pick(actor, "skill:declined"))

        assert logged_text(_refusals(records)[0], "reason") == "not_issued"
        assert await _jobs(session, actor) == []

    @pytest.mark.asyncio
    async def test_a_candidate_pick_then_an_evolve_pick_is_already_resolved(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:bystander", proficiency=30.0, motif_id=SNEAK_OBSERVE)
        await _seed_candidate(session, actor, "offer:bind:5", DODGE_THEN_STRIKE, JobStatus.OFFERED)
        ready = await _request(session, actor, "offer:bind:5")
        (candidate,) = ready.candidates
        await offer_service.resolve_offer_choice(
            session, offer_id=ready.offer_id, skill_id=candidate.id, declined=False
        )

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _pick(actor, "skill:bystander"))

        assert len(logged_named(records, "offer_choice_already_resolved")) == 1
        assert _refusals(records) == []
        assert [row.status for row in await _offer_rows(session, ready.offer_id)] == [JobStatus.GRANTED]
        assert [job for job in await _jobs(session, actor) if job.parent_skill_id is not None] == []

    @pytest.mark.asyncio
    async def test_a_replayed_pick_after_a_candidate_bearing_offer_resolved_is_already_resolved(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:bystander", proficiency=30.0, motif_id=SNEAK_OBSERVE)
        await _seed_candidate(session, actor, "offer:bind:6", DODGE_THEN_STRIKE, JobStatus.OFFERED)
        ready = await _request(session, actor, "offer:bind:6")
        await _resolve(session, ready.offer_id, _pick(actor, "skill:bystander"))

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _pick(actor, "skill:bystander"))

        assert len(logged_named(records, "offer_choice_already_resolved")) == 1
        assert [row.status for row in await _offer_rows(session, ready.offer_id)] == [JobStatus.DECLINED]
        assert len([job for job in await _jobs(session, actor) if job.parent_skill_id is not None]) == 1

    @pytest.mark.asyncio
    async def test_an_evicted_record_refuses_the_pick(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        monkeypatch.setattr(link_service, "MAX_ISSUED_OFFERS", 1)
        first, second = actor_factory(), actor_factory()
        await grant_skill(first, id="skill:first", proficiency=30.0)
        await grant_skill(second, id="skill:second", proficiency=30.0)
        first_ready = await _request(session, first, "offer:bind:7a")
        await _request(session, second, "offer:bind:7b")

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, first_ready.offer_id, _pick(first, "skill:first"))

        assert logged_text(_refusals(records)[0], "reason") == "not_issued"
        assert await _jobs(session, first) == []


class TestRaceWithThePassiveRoute:
    @pytest.mark.asyncio
    @pytest.mark.usefixtures("no_model", "parked_invention_jobs")
    async def test_a_skill_the_passive_route_evolved_between_listing_and_pick_is_refused_and_the_record_survives(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        raced = await grant_skill(actor, id="skill:raced", proficiency=30.0)
        await grant_skill(actor, id="skill:other", proficiency=29.0)
        ready = await _request(session, actor, "offer:race:1")
        assert await invention_service.enqueue_evolution(session, raced, _fire(actor)) is not None

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await _resolve(session, ready.offer_id, _pick(actor, "skill:raced"))

        assert logged_text(_refusals(records)[0], "reason") == "not_qualifying"
        assert len([job for job in await _jobs(session, actor) if job.parent_skill_id == "skill:raced"]) == 1
        await _resolve(session, ready.offer_id, _pick(actor, "skill:other"))
        assert len([job for job in await _jobs(session, actor) if job.parent_skill_id == "skill:other"]) == 1
