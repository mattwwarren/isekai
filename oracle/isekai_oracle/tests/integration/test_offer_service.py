"""Level-up offers end to end against real Postgres (#141).

The offer path reuses the invention pipeline unchanged -- same crossing, same
prompt, same validator, same two-tier balance check -- and differs only in what
it does with the result: hold it as a candidate until the player chooses, then
grant exactly one. So what is pinned here is the selection, the deadline and
the choice, not the invention: ``check_balance`` and the model client are
replaced, and ``tests/integration/test_invention_service.py`` owns the pipeline
itself.

D-LLM: every client below is a stub. No test reaches a model.
"""

from __future__ import annotations

import asyncio
import logging
import re
import time
from collections.abc import Callable, Sequence
from types import SimpleNamespace
from uuid import UUID, uuid4

import pytest
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession
from sqlmodel import col

from isekai_oracle.balance import check
from isekai_oracle.balance.check import ACCEPTED
from isekai_oracle.contract.common import Verb
from isekai_oracle.contract.link_offer import OfferStatusState
from isekai_oracle.core.config import Settings, settings
from isekai_oracle.core.logging import PLAIN_LOG_FORMAT, PlainExtrasFormatter
from isekai_oracle.db import session as db_session
from isekai_oracle.invention import service as invention_service
from isekai_oracle.invention.model_slots import PrioritySemaphore, SlotPriority
from isekai_oracle.invention.offer_progress import QUEUED, THINKING, VALIDATING, GenerationProgress
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.verb_proficiency import VerbProficiency
from isekai_oracle.services import body_service, link_service, mining_service, offer_service, skill_service
from isekai_oracle.tests.helpers.invention import (
    GATE_TIMEOUT_S,
    MINING_WORLD,
    FakeClock,
    GatedClient,
    StubClient,
    _park_mining,
    _release_all,
    _reload,
    _run_one,
    _serve,
    _serve_mining,
    _settle,
    _skill_count,
    _wait_until,
    hold_judge,
    park_two_slots,
    valid_response,
    verdict,
)
from isekai_oracle.tests.helpers.logs import capture_logs, logged_events, logged_named, logged_text
from isekai_oracle.tests.helpers.mining import mining_events
from isekai_oracle.tests.helpers.motifs import frequency_document
from isekai_oracle.tests.integration.support.crossing_bank import seed_bank_row
from isekai_oracle.tests.integration.support.offers import (
    _delivered,
    _land_after,
    _offer_rows,
    _seed_candidate,
)
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory, MinedMotifRowFactory

DODGE_THEN_STRIKE = "dodge_then_strike"
PARRY_THEN_STRIKE = "parry_then_strike"
CROWD_INTIMIDATE = "crowd_intimidate"
SNEAK_OBSERVE = "sneak_observe"
DODGE_BURST = "dodge_burst"
"""The first shipped motif, in id order, whose pattern names ``dodge`` -- which
is what the verb fallback is specified to pick."""
DODGE_LOW_HP = "dodge_low_hp"
MINED_STRIKE_STREAK = "mined:strike_streak"


@pytest.fixture(autouse=True)
def accept_every_skill(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(check, "check_balance", lambda *_a, **_k: verdict(ACCEPTED, 0.01))


@pytest.fixture
def patient(monkeypatch: pytest.MonkeyPatch) -> None:
    """Poll quickly under a collection deadline no loaded runner outruns.

    For a test that ends the offer itself, by a decline, after parking its
    candidate inside the model call. ``impatient``'s 0.5 s cap would race that
    candidate's own row claim and slot admission, and retire it before the
    call the test waits on.
    """
    monkeypatch.setattr(settings, "oracle_offer_deadline_s", 30.0)
    monkeypatch.setattr(offer_service, "OFFER_POLL_INTERVAL_S", 0.01)


async def _credit(session: AsyncSession, actor: str, verb: Verb, use_count: float) -> None:
    session.add(VerbProficiency(actor=actor, verb=verb, use_count=use_count))
    await session.commit()


async def _offer_two(
    session: AsyncSession, actor: str, offer_id: str, monkeypatch: pytest.MonkeyPatch
) -> list[InventionJob]:
    """Two candidates with distinct skill ids, so a choice actually discriminates between them.

    A shared ``StubClient(valid_response())`` would hand both candidates the
    identical default ``skill_id``, and a choice test built on that would pass
    even if the matching logic in ``resolve_offer_choice`` picked the wrong row.
    """
    _serve(
        monkeypatch,
        StubClient(
            valid_response(id=f"skill:{offer_id}:a"),
            valid_response(id=f"skill:{offer_id}:b"),
        ),
    )
    await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
    await seed_bank_row(session, actor, PARRY_THEN_STRIKE, score=7.0)
    await offer_service.request_offer(session, actor=actor, level=4, offer_id=offer_id, prefetch=False)
    await _settle()
    jobs = await _offer_rows(session, offer_id)
    assert all(job.status == JobStatus.OFFERED for job in jobs)
    return jobs


async def _await_statuses(session: AsyncSession, offer_id: str, expected: list[JobStatus]) -> None:
    """Spin until this offer's rows read ``expected``, so a test can act mid-flight.

    The jobs commit from tasks of their own, so there is nothing to await --
    only rows to watch, the same shape ``offer_service._collect`` uses.
    """
    for _ in range(1000):
        seen = [job.status for job in await _offer_rows(session, offer_id)]
        if seen == expected:
            return
        await asyncio.sleep(0.01)
    message = f"{offer_id} never reached {expected}"
    raise AssertionError(message)


class TestCandidateSelection:
    @pytest.mark.asyncio
    async def test_it_takes_the_top_scored_banked_motifs(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
        await seed_bank_row(session, actor, PARRY_THEN_STRIKE, score=7.0)
        await seed_bank_row(session, actor, CROWD_INTIMIDATE, score=5.0)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=1.0)

        await offer_service.request_offer(session, actor=actor, level=3, offer_id="offer:top", prefetch=False)
        await _settle()

        jobs = await _offer_rows(session, "offer:top")
        assert sorted(job.motif_id for job in jobs) == sorted([CROWD_INTIMIDATE, DODGE_THEN_STRIKE, PARRY_THEN_STRIKE])
        assert all(job.actor == actor for job in jobs)

    @pytest.mark.asyncio
    async def test_the_highest_scored_bank_row_per_motif_wins(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Three rows on one motif rank it once, at its best score, so it cannot crowd out the rest."""
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=2.0)
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=3.0)
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=4.0)
        await seed_bank_row(session, actor, PARRY_THEN_STRIKE, score=3.5)
        await seed_bank_row(session, actor, CROWD_INTIMIDATE, score=1.0)
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=0.5)

        await offer_service.request_offer(session, actor=actor, level=3, offer_id="offer:best", prefetch=False)
        await _settle()

        jobs = await _offer_rows(session, "offer:best")
        assert sorted(job.motif_id for job in jobs) == sorted([CROWD_INTIMIDATE, DODGE_THEN_STRIKE, PARRY_THEN_STRIKE])
        by_motif = {job.motif_id: job for job in jobs}
        assert by_motif[DODGE_THEN_STRIKE].crossing_json is not None
        assert by_motif[DODGE_THEN_STRIKE].crossing_json["score"] == 4.0

    @pytest.mark.asyncio
    async def test_the_bank_tier_score_and_events_flow_into_the_candidate_crossing(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=8.5, difficulty_tier=3, event_ids=["e-7", "e-8"])

        await offer_service.request_offer(session, actor=actor, level=3, offer_id="offer:flow", prefetch=False)
        await _settle()

        (row,) = await _offer_rows(session, "offer:flow")
        assert row.crossing_json is not None
        assert row.crossing_json["difficulty_tier"] == 3
        assert row.crossing_json["score"] == 8.5
        assert row.crossing_json["event_ids"] == ["e-7", "e-8"]

    @pytest.mark.asyncio
    async def test_an_empty_bank_falls_back_to_the_most_credited_verb(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await _credit(session, actor, Verb.DODGE, 12.0)

        await offer_service.request_offer(session, actor=actor, level=2, offer_id="offer:emptybank", prefetch=False)
        await _settle()

        assert [job.motif_id for job in await _offer_rows(session, "offer:emptybank")] == [DODGE_BURST]

    @pytest.mark.asyncio
    async def test_it_never_exceeds_the_candidate_cap(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        for index, motif_id in enumerate([DODGE_THEN_STRIKE, PARRY_THEN_STRIKE, CROWD_INTIMIDATE, SNEAK_OBSERVE]):
            await seed_bank_row(session, actor, motif_id, score=float(index + 1))

        await offer_service.request_offer(session, actor=actor, level=3, offer_id="offer:cap", prefetch=False)
        await _settle()

        assert len(await _offer_rows(session, "offer:cap")) == offer_service.TOP_K_MOTIFS

    @pytest.mark.asyncio
    async def test_with_no_motif_hits_it_falls_back_to_the_most_credited_verb(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A fresh actor still gets a real shipped motif, so the prompt path is unchanged."""
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await _credit(session, actor, Verb.DODGE, 12.0)

        await offer_service.request_offer(session, actor=actor, level=2, offer_id="offer:verb", prefetch=False)
        await _settle()

        assert [job.motif_id for job in await _offer_rows(session, "offer:verb")] == [DODGE_BURST]

    @pytest.mark.asyncio
    async def test_a_motif_hit_beats_the_verb_fallback_outright(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The fallback runs only when nothing eligible remains, never as a per-slot top-up."""
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await seed_bank_row(session, actor, SNEAK_OBSERVE, score=0.5)
        await _credit(session, actor, Verb.DODGE, 99.0)

        await offer_service.request_offer(session, actor=actor, level=2, offer_id="offer:mix", prefetch=False)
        await _settle()

        assert [job.motif_id for job in await _offer_rows(session, "offer:mix")] == [SNEAK_OBSERVE]

    @pytest.mark.asyncio
    async def test_an_actor_with_no_history_at_all_is_offered_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await offer_service.request_offer(session, actor=actor, level=1, offer_id="offer:none", prefetch=False)
            await _settle()

        assert await _offer_rows(session, "offer:none") == []
        delivered = _delivered(actor)
        assert [(ready.offer_id, ready.candidates, ready.exhausted) for ready in delivered] == [
            ("offer:none", (), True)
        ]
        assert "offer_exhausted" in logged_events(records)
        exhausted = next(r for r in records if r.getMessage() == "offer_exhausted")
        assert logged_text(exhausted, "offer_id") == "offer:none"
        assert logged_text(exhausted, "actor") == actor

    # One motif per primary verb, and never a motif the actor already holds a skill from (#773).

    @pytest.mark.asyncio
    async def test_it_spans_verbs_when_the_top_scores_share_one(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
        await seed_bank_row(session, actor, DODGE_BURST, score=8.0)
        await seed_bank_row(session, actor, DODGE_LOW_HP, score=7.0)
        await seed_bank_row(session, actor, CROWD_INTIMIDATE, score=1.0)

        await offer_service.request_offer(session, actor=actor, level=3, offer_id="offer:span", prefetch=False)
        await _settle()

        jobs = await _offer_rows(session, "offer:span")
        assert {job.motif_id for job in jobs} == {DODGE_THEN_STRIKE, CROWD_INTIMIDATE, DODGE_BURST}

    @pytest.mark.asyncio
    async def test_it_does_not_reoffer_a_motif_the_actor_was_granted_a_skill_from(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await grant_skill(actor, motif_id=DODGE_THEN_STRIKE)
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
        await seed_bank_row(session, actor, PARRY_THEN_STRIKE, score=7.0)

        await offer_service.request_offer(session, actor=actor, level=3, offer_id="offer:held", prefetch=False)
        await _settle()

        assert [job.motif_id for job in await _offer_rows(session, "offer:held")] == [PARRY_THEN_STRIKE]

    @pytest.mark.asyncio
    async def test_it_takes_the_held_motifs_from_the_shared_skill_service_read(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        asked: list[str] = []

        async def held_motif_ids(_session: AsyncSession, asked_actor: str) -> set[str]:
            asked.append(asked_actor)
            return {DODGE_THEN_STRIKE}

        monkeypatch.setattr(skill_service, "held_motif_ids", held_motif_ids)
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
        await seed_bank_row(session, actor, PARRY_THEN_STRIKE, score=7.0)

        await offer_service.request_offer(session, actor=actor, level=3, offer_id="offer:shared", prefetch=False)
        await _settle()

        assert [job.motif_id for job in await _offer_rows(session, "offer:shared")] == [PARRY_THEN_STRIKE]
        assert asked == [actor]

    @pytest.mark.asyncio
    async def test_when_every_tracked_motif_is_granted_it_falls_back_to_the_verb_motif(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await grant_skill(actor, motif_id=DODGE_THEN_STRIKE)
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
        await _credit(session, actor, Verb.DODGE, 12.0)

        await offer_service.request_offer(session, actor=actor, level=3, offer_id="offer:allheld", prefetch=False)
        await _settle()

        assert [job.motif_id for job in await _offer_rows(session, "offer:allheld")] == [DODGE_BURST]

    @pytest.mark.asyncio
    async def test_the_fallback_skips_a_granted_verb_motif(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        grant_skill: GrantSkillFactory,
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await grant_skill(actor, motif_id=DODGE_BURST)
        await _credit(session, actor, Verb.DODGE, 12.0)

        await offer_service.request_offer(session, actor=actor, level=3, offer_id="offer:fbheld", prefetch=False)
        await _settle()

        assert await _offer_rows(session, "offer:fbheld") == []

    @pytest.mark.asyncio
    async def test_an_active_mined_motif_is_selected_by_its_own_verb(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        document = frequency_document(motif_id=MINED_STRIKE_STREAK, threshold=5, verb="strike", count=2)
        await mined_motif_row(actor, document)
        await seed_bank_row(session, actor, MINED_STRIKE_STREAK, score=9.0)
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=5.0)

        await offer_service.request_offer(session, actor=actor, level=3, offer_id="offer:mined", prefetch=False)
        await _settle()

        assert {job.motif_id for job in await _offer_rows(session, "offer:mined")} == {
            DODGE_THEN_STRIKE,
            MINED_STRIKE_STREAK,
        }


class TestDelivery:
    @pytest.mark.asyncio
    async def test_every_validated_candidate_reaches_the_offer(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
        await seed_bank_row(session, actor, PARRY_THEN_STRIKE, score=7.0)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:two", prefetch=False)
        await _settle()

        # Held for its requester only: the actor `_collect` marks the offer with is what a socket claims by.
        assert link_service.take_ready_offers([actor_factory()]) == []
        (ready,) = _delivered(actor)
        assert ready.offer_id == "offer:two"
        assert ready.actor == actor
        assert ready.exhausted is False
        assert len(ready.candidates) == 2
        assert await _skill_count(session, actor) == 0

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_the_deadline_delivers_whatever_validated_and_abandons_the_rest(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:slow", DODGE_THEN_STRIKE, JobStatus.OFFERED)
        await _seed_candidate(session, actor, "offer:slow", PARRY_THEN_STRIKE, JobStatus.RUNNING)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:slow", prefetch=False)
        await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert len(ready.candidates) == 1
        assert ready.exhausted is False
        assert (await _offer_rows(session, "offer:slow"))[1].status == JobStatus.RUNNING

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_the_deadline_is_a_hard_cap_even_with_nothing_to_show(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:stuck", DODGE_THEN_STRIKE, JobStatus.RUNNING)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:stuck", prefetch=False)
            await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert ready.candidates == ()
        assert ready.exhausted is True
        assert "offer_exhausted" in logged_events(records)
        exhausted = next(r for r in records if r.getMessage() == "offer_exhausted")
        assert logged_text(exhausted, "offer_id") == "offer:stuck"
        assert logged_text(exhausted, "actor") == actor

    @pytest.mark.asyncio
    async def test_a_second_request_for_the_same_offer_enqueues_nothing_new(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Re-requesting is safe to repeat: it re-collects the same rows, it does not re-invent."""
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:again", prefetch=True)
        await _settle()
        first = await _offer_rows(session, "offer:again")
        _delivered(actor)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:again", prefetch=False)
        await _settle()

        assert [job.id for job in await _offer_rows(session, "offer:again")] == [job.id for job in first]
        assert len(_delivered(actor)) == 1


class TestChoice:
    @pytest.mark.asyncio
    async def test_choosing_grants_exactly_that_skill_and_declines_the_rest(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        chosen, other = await _offer_two(session, actor, "offer:pick", monkeypatch)

        await offer_service.resolve_offer_choice(
            session, offer_id="offer:pick", skill_id=chosen.skill_id, declined=False
        )

        by_id = {job.id: job for job in await _offer_rows(session, "offer:pick")}
        assert by_id[chosen.id].status == JobStatus.GRANTED
        assert by_id[other.id].status == JobStatus.DECLINED
        assert await _skill_count(session, actor) == 1

    @pytest.mark.asyncio
    async def test_declining_leaves_the_ledger_untouched(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        await _offer_two(session, actor, "offer:pass", monkeypatch)

        await offer_service.resolve_offer_choice(session, offer_id="offer:pass", skill_id=None, declined=True)

        assert all(job.status == JobStatus.DECLINED for job in await _offer_rows(session, "offer:pass"))
        assert await _skill_count(session, actor) == 0

    @pytest.mark.asyncio
    async def test_an_unknown_skill_id_is_logged_and_changes_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        await _offer_two(session, actor, "offer:ghost", monkeypatch)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await offer_service.resolve_offer_choice(
                session, offer_id="offer:ghost", skill_id="skill:never-offered", declined=False
            )

        assert "offer_choice_unknown_skill" in logged_events(records)
        unknown = next(r for r in records if r.getMessage() == "offer_choice_unknown_skill")
        assert logged_text(unknown, "offer_id") == "offer:ghost"
        assert logged_text(unknown, "skill_id") == "skill:never-offered"
        assert logged_text(unknown, "actor") == actor
        assert all(job.status == JobStatus.OFFERED for job in await _offer_rows(session, "offer:ghost"))
        assert await _skill_count(session, actor) == 0

    @pytest.mark.asyncio
    async def test_choosing_twice_grants_once(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        chosen, _other = await _offer_two(session, actor, "offer:twice", monkeypatch)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            for _ in range(2):
                await offer_service.resolve_offer_choice(
                    session, offer_id="offer:twice", skill_id=chosen.skill_id, declined=False
                )

        assert await _skill_count(session, actor) == 1
        assert "offer_choice_unknown_skill" not in logged_events(records)
        assert "offer_choice_already_resolved" in logged_events(records)

    @pytest.mark.asyncio
    async def test_a_request_after_the_choice_is_resolved_is_a_true_noop(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A repeat ``offer_request`` for a closed menu delivers nothing new -- not even an empty, exhausted frame."""
        actor = actor_factory()
        chosen, other = await _offer_two(session, actor, "offer:closed", monkeypatch)
        await offer_service.resolve_offer_choice(
            session, offer_id="offer:closed", skill_id=chosen.skill_id, declined=False
        )
        _delivered(actor)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:closed", prefetch=False)
        await _settle()

        assert _delivered(actor) == []
        by_id = {job.id: job for job in await _offer_rows(session, "offer:closed")}
        assert by_id[chosen.id].status == JobStatus.GRANTED
        assert by_id[other.id].status == JobStatus.DECLINED

    @pytest.mark.asyncio
    async def test_a_new_sessions_first_offer_is_not_closed_by_an_old_resolved_one(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """#1152: session 2 mints a new nonce, so its first offer is open although session 1's resolved row exists.

        Session 1 declines, so no motif is held and session 2 is offered the same two motifs.
        """
        actor = actor_factory()
        old_id = "offer:player:1:aaaa:1"
        new_id = "offer:player:1:bbbb:1"
        await _offer_two(session, actor, old_id, monkeypatch)
        await offer_service.resolve_offer_choice(session, offer_id=old_id, skill_id=None, declined=True)
        _delivered(actor)

        await _offer_two(session, actor, new_id, monkeypatch)

        new_rows = await _offer_rows(session, new_id)
        assert len(new_rows) == 2
        assert all(job.status == JobStatus.OFFERED for job in new_rows)
        assert _delivered(actor) != []
        assert all(job.status == JobStatus.DECLINED for job in await _offer_rows(session, old_id))

    @pytest.mark.asyncio
    async def test_two_concurrent_choices_grant_exactly_one(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Two genuinely concurrent resolutions, each requesting a different candidate.

        The sequential ``test_choosing_twice_grants_once`` above proves the
        idempotency guard works on retry, not that the lock actually keeps two
        overlapping transactions from each reading "not yet resolved" and
        granting different candidates -- this is the race that guard cannot
        reach. Kill-check: comment out ``_lock_offer``'s call in
        ``resolve_offer_choice`` and this goes red (both candidates ``GRANTED``,
        or a lost update leaving neither in a terminal state).
        """
        actor = actor_factory()
        chosen, other = await _offer_two(session, actor, "offer:race", monkeypatch)

        async def choose(skill_id: str | None) -> None:
            async with db_session.async_session_maker() as other_session:
                await offer_service.resolve_offer_choice(
                    other_session, offer_id="offer:race", skill_id=skill_id, declined=False
                )

        await asyncio.gather(choose(chosen.skill_id), choose(other.skill_id))

        by_id = {job.id: job for job in await _offer_rows(session, "offer:race")}
        assert {by_id[chosen.id].status, by_id[other.id].status} == {JobStatus.GRANTED, JobStatus.DECLINED}
        assert await _skill_count(session, actor) == 1

    @pytest.mark.asyncio
    async def test_a_lost_grant_is_logged_and_the_audit_stays_truthful(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """``offer_resolved`` must log what actually landed, not what was merely chosen.

        Kill-check: revert ``granted_skill_id = chosen.skill_id`` (and its
        ``else`` branch) back to logging ``chosen.skill_id`` unconditionally --
        both assertions on the terminal record go red.
        """
        actor = actor_factory()
        chosen, other = await _offer_two(session, actor, "offer:lost", monkeypatch)

        async def lost_grant(_session: AsyncSession, _job: InventionJob) -> bool:
            return False

        monkeypatch.setattr(invention_service, "grant_offer_candidate", lost_grant)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await offer_service.resolve_offer_choice(
                session, offer_id="offer:lost", skill_id=chosen.skill_id, declined=False
            )

        assert "offer_grant_lost" in logged_events(records)
        lost = next(r for r in records if r.getMessage() == "offer_grant_lost")
        assert logged_text(lost, "offer_id") == "offer:lost"
        assert logged_text(lost, "skill_id") == chosen.skill_id
        assert logged_text(lost, "actor") == actor

        resolved = next(r for r in records if r.getMessage() == "offer_resolved")
        assert resolved.__dict__["skill_id"] is None
        assert await _skill_count(session, actor) == 0

        by_id = {job.id: job for job in await _offer_rows(session, "offer:lost")}
        assert by_id[chosen.id].status == JobStatus.DECLINED
        assert by_id[other.id].status == JobStatus.DECLINED


class TestEveryExitClosesTheTransaction:
    """No way out of ``resolve_offer_choice`` may leave its transaction open.

    ``_lock_offer`` takes ``pg_advisory_xact_lock``, whose lifetime *is* the
    transaction, so an exit that neither commits nor rolls back leaks the lock
    for the rest of the WebSocket connection -- every later resolution on that
    socket then blocks on it forever.

    Every exit is pinned, not just the one that leaked, because the structure
    is what is being fixed: the next branch somebody adds is the next leak, and
    a suite that only knew about the last one would not say so.

    Kill-check: delete the ``finally`` in ``resolve_offer_choice`` and
    ``test_a_decline_with_nothing_left_to_retire`` goes red.
    """

    @pytest.mark.asyncio
    async def test_an_already_resolved_choice(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        chosen, _other = await _offer_two(session, actor, "offer:exit-resolved", monkeypatch)
        for _ in range(2):
            await offer_service.resolve_offer_choice(
                session, offer_id="offer:exit-resolved", skill_id=chosen.skill_id, declined=False
            )

        assert not session.in_transaction()

    @pytest.mark.asyncio
    async def test_an_unknown_skill_id(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        await _offer_two(session, actor, "offer:exit-unknown", monkeypatch)

        await offer_service.resolve_offer_choice(
            session, offer_id="offer:exit-unknown", skill_id="skill:never-offered", declined=False
        )

        assert not session.in_transaction()

    @pytest.mark.asyncio
    async def test_a_decline_with_nothing_left_to_retire(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        """The exit that leaked: every candidate is already terminal, so the batch writes nothing.

        A rejected candidate is terminal but *not* resolved, so the
        already-resolved exit above does not catch this and the batch has no
        rows to commit -- which is exactly the shape that used to fall out of
        the function with the lock still held.
        """
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:exit-norows", DODGE_THEN_STRIKE, JobStatus.REJECTED)

        await offer_service.resolve_offer_choice(session, offer_id="offer:exit-norows", skill_id=None, declined=True)

        assert not session.in_transaction()

    @pytest.mark.asyncio
    async def test_a_decline_of_an_offer_with_no_candidates_at_all(self, session: AsyncSession) -> None:
        await offer_service.resolve_offer_choice(session, offer_id="offer:exit-empty", skill_id=None, declined=True)

        assert not session.in_transaction()

    @pytest.mark.asyncio
    async def test_a_lost_grant(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        chosen, _other = await _offer_two(session, actor, "offer:exit-lost", monkeypatch)

        async def lost_grant(_session: AsyncSession, _job: InventionJob) -> bool:
            return False

        monkeypatch.setattr(invention_service, "grant_offer_candidate", lost_grant)
        await offer_service.resolve_offer_choice(
            session, offer_id="offer:exit-lost", skill_id=chosen.skill_id, declined=False
        )

        assert not session.in_transaction()

    @pytest.mark.asyncio
    async def test_a_successful_grant(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        chosen, _other = await _offer_two(session, actor, "offer:exit-grant", monkeypatch)

        await offer_service.resolve_offer_choice(
            session, offer_id="offer:exit-grant", skill_id=chosen.skill_id, declined=False
        )

        assert not session.in_transaction()

    @pytest.mark.asyncio
    async def test_a_refused_evolve_pick(self, session: AsyncSession, actor_factory: Callable[[], str]) -> None:
        """The evolve branch's early returns (RFC 0015 A4) are exits too: a refusal ends in the ``finally``."""
        actor = actor_factory()

        await offer_service.resolve_offer_choice(
            session,
            offer_id="offer:exit-evolve-refused",
            skill_id=None,
            declined=False,
            entry=offer_service.EntryPick(hosted_actors=frozenset({actor}), evolve_id="skill:never-held"),
        )

        assert not session.in_transaction()

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("parked_invention_jobs")
    async def test_a_successful_evolve_pick(
        self, session: AsyncSession, actor_factory: Callable[[], str], grant_skill: GrantSkillFactory
    ) -> None:
        actor = actor_factory()
        held = await grant_skill(actor, id="skill:exit-evolve", proficiency=30.0)
        link_service.mark_offer_ready(
            "offer:exit-evolve",
            [],
            actor=actor,
            exhausted=False,
            entries=link_service.OfferEntries(evolve=(held.id,)),
        )

        await offer_service.resolve_offer_choice(
            session,
            offer_id="offer:exit-evolve",
            skill_id=None,
            declined=False,
            entry=offer_service.EntryPick(hosted_actors=frozenset({actor}), evolve_id=held.id),
        )

        assert not session.in_transaction()


class TestStragglerAfterTheDecline:
    """A candidate still inside its model call when the player declines (#141).

    The menu is closed the moment the choice resolves, so a candidate that
    validates afterwards has nothing left to be offered *to*. Promoting it to
    ``offered`` would strand it there permanently -- no later choice ever
    names that offer again -- and would defeat ``request_offer``'s own
    resolved-state guard, since ``offered`` is not a resolved status.
    """

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("patient")
    async def test_it_stays_declined_and_keeps_its_provenance(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        client = _serve(monkeypatch, GatedClient(valid_response()))
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:straggle", prefetch=False)
        # Inside its model call, not merely ``running``: a candidate declined
        # before it reaches the model skips the call (``_work``'s re-check).
        await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)

        await offer_service.resolve_offer_choice(session, offer_id="offer:straggle", skill_id=None, declined=True)
        assert [job.status for job in await _offer_rows(session, "offer:straggle")] == [JobStatus.DECLINED]

        client.release()
        await _settle()
        _delivered(actor)

        (straggler,) = await _offer_rows(session, "offer:straggle")
        assert straggler.status == JobStatus.DECLINED
        assert await _skill_count(session, actor) == 0

        # The answer it finally gave is still on the row: a straggler is the one
        # call in the pipeline whose cost nothing else would record.
        assert straggler.response_json is not None
        assert straggler.skill_id == straggler.response_json["skill"]["id"]
        assert straggler.balance_code is not None

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("patient")
    async def test_the_offer_is_still_refused_as_resolved_afterwards(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The straggler must not re-open a menu the player already dismissed."""
        actor = actor_factory()
        client = _serve(monkeypatch, GatedClient(valid_response()))
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:reopen", prefetch=False)
        await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)
        await offer_service.resolve_offer_choice(session, offer_id="offer:reopen", skill_id=None, declined=True)
        client.release()
        await _settle()
        _delivered(actor)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:reopen", prefetch=False)
        await _settle()

        assert _delivered(actor) == []
        assert [job.status for job in await _offer_rows(session, "offer:reopen")] == [JobStatus.DECLINED]


def _field(record: logging.LogRecord, name: str) -> object:
    return record.__dict__[name]


async def _gated_collection(
    session: AsyncSession, actor: str, monkeypatch: pytest.MonkeyPatch, offer_id: str, window: float
) -> FakeClock:
    """Two ``running`` candidates collected under a ``window`` s deadline on a hand-advanced clock.

    ``_seeded_collection`` does the seeding and the collecting; this pins the deadline first.
    """
    monkeypatch.setattr(settings, "oracle_offer_deadline_s", window)
    return await _seeded_collection(session, actor, monkeypatch, offer_id, JobStatus.RUNNING)


async def _seeded_collection(
    session: AsyncSession, actor: str, monkeypatch: pytest.MonkeyPatch, offer_id: str, status: JobStatus
) -> FakeClock:
    """Two candidates seeded ``status`` and collected under the current deadline on a hand-advanced clock.

    A seeded row never runs, so it stays whatever it was seeded as until the
    deadline retires it.

    ``_collect`` reads the clock only through ``offer_service.time``: once for
    its start stamp, then once per poll (the deadline compare). ``request_offer``
    only creates the collection task, so this waits for the start stamp before
    returning; advancing first would make ``started`` read the advanced time.
    The clock stands in for the wall clock the deadline is measured on
    (D-WALL); the rows are seeded and no model runs.
    """
    clock = FakeClock()
    monkeypatch.setattr(offer_service, "OFFER_POLL_INTERVAL_S", 0.01)
    monkeypatch.setattr(offer_service, "time", SimpleNamespace(monotonic=clock))
    await _seed_candidate(session, actor, offer_id, DODGE_THEN_STRIKE, status)
    await _seed_candidate(session, actor, offer_id, PARRY_THEN_STRIKE, status)
    await offer_service.request_offer(session, actor=actor, level=4, offer_id=offer_id, prefetch=False)
    await _wait_until(lambda: clock.reads >= 1)
    return clock


async def _advance_and_observe(clock: FakeClock, seconds: float) -> None:
    """Advance the clock, then wait for two more reads: the poll loop saw the new time and kept polling."""
    before = clock.reads
    clock.advance(seconds)
    await _wait_until(lambda: clock.reads >= before + 2)


class TestCollectionCap:
    @pytest.mark.asyncio
    async def test_collection_returns_as_soon_as_every_candidate_lands(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The cap is a ceiling, not a wait: two candidates landing early are delivered early."""
        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 3.0)
        monkeypatch.setattr(offer_service, "OFFER_POLL_INTERVAL_S", 0.01)
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:early", DODGE_THEN_STRIKE, JobStatus.RUNNING)
        await _seed_candidate(session, actor, "offer:early", PARRY_THEN_STRIKE, JobStatus.RUNNING)

        started = time.monotonic()
        landings = [
            asyncio.create_task(_land_after("offer:early", DODGE_THEN_STRIKE, after_s=0.2)),
            asyncio.create_task(_land_after("offer:early", PARRY_THEN_STRIKE, after_s=0.4)),
        ]
        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:early", prefetch=False)
        await offer_service.drain_offers()
        elapsed = time.monotonic() - started
        await asyncio.gather(*landings)

        (ready,) = _delivered(actor)
        assert ready.exhausted is False
        assert len(ready.candidates) == 2
        assert elapsed < 1.5
        assert [job.status for job in await _offer_rows(session, "offer:early")] == [
            JobStatus.OFFERED,
            JobStatus.OFFERED,
        ]

    @pytest.mark.asyncio
    async def test_a_300s_window_waits_past_the_old_55s_cap(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """#663: ``ORACLE_OFFER_DEADLINE_S=300`` holds an offer open for a slow candidate."""
        actor = actor_factory()
        clock = await _gated_collection(session, actor, monkeypatch, "offer:wide", 300.0)

        await _advance_and_observe(clock, 200.0)
        assert _delivered(actor) == []
        assert "offer:wide" in offer_service._COLLECTING

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            landings = [
                asyncio.create_task(_land_after("offer:wide", DODGE_THEN_STRIKE, after_s=0)),
                asyncio.create_task(_land_after("offer:wide", PARRY_THEN_STRIKE, after_s=0)),
            ]
            await asyncio.gather(*landings)
            await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert ready.exhausted is False
        assert len(ready.candidates) == 2
        (collected,) = logged_named(records, "offer_collected")
        assert _field(collected, "waited_s") == 200.0
        assert _field(collected, "deadline_hit") is False

    @pytest.mark.asyncio
    async def test_the_300s_window_still_lapses_at_300(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        clock = await _gated_collection(session, actor, monkeypatch, "offer:wide-lapse", 300.0)

        await _advance_and_observe(clock, 299.0)
        assert _delivered(actor) == []

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            clock.advance(2.0)
            await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert ready.exhausted is True
        assert [job.status for job in await _offer_rows(session, "offer:wide-lapse")] == [
            JobStatus.DECLINED,
            JobStatus.DECLINED,
        ]
        (collected,) = logged_named(records, "offer_collected")
        assert _field(collected, "deadline_hit") is True
        assert _field(collected, "waited_s") == 301.0

    @pytest.mark.asyncio
    async def test_the_default_window_is_unchanged(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Read off the field, not the live setting, so a dev ``.env`` cannot move what this pins."""
        actor = actor_factory()
        default = float(Settings.model_fields["oracle_offer_deadline_s"].default)
        clock = await _gated_collection(session, actor, monkeypatch, "offer:default-window", default)

        await _advance_and_observe(clock, 54.0)
        assert _delivered(actor) == []

        clock.advance(2.0)
        await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert ready.exhausted is True
        assert [job.status for job in await _offer_rows(session, "offer:default-window")] == [
            JobStatus.DECLINED,
            JobStatus.DECLINED,
        ]


class TestLateCandidate:
    """What becomes of a candidate the offer's answer did not wait for (#656)."""

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_an_exhausted_answer_retires_every_unfinished_candidate(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:late", DODGE_THEN_STRIKE, JobStatus.RUNNING)
        await _seed_candidate(session, actor, "offer:late", PARRY_THEN_STRIKE, JobStatus.QUEUED)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:late", prefetch=False)
        await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert ready.exhausted is True
        assert ready.candidates == ()
        assert [job.status for job in await _offer_rows(session, "offer:late")] == [
            JobStatus.DECLINED,
            JobStatus.DECLINED,
        ]

        # The game released the id on ``exhausted``; a replay has nothing to deliver.
        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:late", prefetch=False)
        await _settle()
        assert _delivered(actor) == []

    @pytest.mark.asyncio
    async def test_a_candidate_inside_its_call_at_the_cap_lands_as_a_declined_straggler(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The cap lands only once the candidate is inside its call, so the clock is advanced by hand.

        A real 0.5 s window raced the candidate's own row claim and slot
        admission: a runner loaded enough to take longer retired it while it
        still waited, and the straggler path this pins was never reached.
        """
        actor = actor_factory()
        client = _serve(monkeypatch, GatedClient(valid_response()))
        clock = FakeClock()
        monkeypatch.setattr(settings, "oracle_offer_deadline_s", 30.0)
        monkeypatch.setattr(offer_service, "OFFER_POLL_INTERVAL_S", 0.01)
        monkeypatch.setattr(offer_service, "time", SimpleNamespace(monotonic=clock))
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)

        with capture_logs(invention_service.LOGGER, logging.INFO) as records:
            try:
                await offer_service.request_offer(
                    session, actor=actor, level=4, offer_id="offer:straggler", prefetch=False
                )
                await _wait_until(lambda: clock.reads >= 1)
                await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)
                clock.advance(31.0)
                await offer_service.drain_offers()
                (ready,) = _delivered(actor)
                assert ready.exhausted is True
            finally:
                await _release_all([client])

        (straggler,) = await _offer_rows(session, "offer:straggler")
        assert straggler.status == JobStatus.DECLINED
        assert straggler.response_json is not None
        assert straggler.skill_id is not None
        assert _delivered(actor) == []
        assert await _skill_count(session, actor) == 0
        assert "invention_offer_candidate_declined" in logged_events(records)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient", "configured_engine")
    async def test_a_slot_waiting_candidate_retired_by_the_cap_skips_its_call(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R3: a candidate still waiting for a slot is ``running``; the re-check inside the slot stops its call."""
        actor = actor_factory()
        arrivals: list[str] = []
        mining = _serve_mining(monkeypatch, arrivals, count=2)
        offer_client = _serve(monkeypatch, GatedClient(valid_response(), label="offer", arrivals=arrivals))
        semaphore = invention_service.model_call_semaphore()

        with capture_logs(invention_service.LOGGER, logging.INFO) as records:
            try:
                await park_two_slots(session, mining, actor_factory)
                await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
                await offer_service.request_offer(
                    session, actor=actor, level=4, offer_id="offer:parked", prefetch=False
                )
                # Not ``_await_statuses([RUNNING])``: the 0.5 s cap can retire
                # the row before a loaded runner reads it ``running``, and the
                # queued waiter is the thing under test either way.
                await _wait_until(lambda: semaphore.waiting == 1)
                await offer_service.drain_offers()
                (ready,) = _delivered(actor)
                assert ready.exhausted is True
            finally:
                await _release_all([*mining, offer_client])

        (row,) = await _offer_rows(session, "offer:parked")
        assert offer_client.calls == 0
        assert row.status == JobStatus.DECLINED
        assert row.response_json is None
        assert "invention_offer_candidate_skipped" in logged_events(records)
        assert semaphore.waiting == 0
        assert "offer" not in arrivals

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_a_partial_answer_demotes_the_rest_and_the_pick_still_grants(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Retiring an unfinished candidate here would trip the resolved guard and block the delivered pick."""
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:partial", DODGE_THEN_STRIKE, JobStatus.OFFERED)
        await _seed_candidate(session, actor, "offer:partial", PARRY_THEN_STRIKE, JobStatus.RUNNING)
        demoted: list[list[UUID]] = []
        demote = invention_service.demote_offer_candidates

        def spy(job_ids: Sequence[UUID]) -> None:
            demoted.append(list(job_ids))
            demote(job_ids)

        monkeypatch.setattr(invention_service, "demote_offer_candidates", spy)

        await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:partial", prefetch=False)
        await offer_service.drain_offers()

        offered, running = await _offer_rows(session, "offer:partial")
        assert running.status == JobStatus.RUNNING
        # Before the choice: the choice's own loser-decline demotes through the same spy.
        assert demoted == [[running.id]]
        (ready,) = _delivered(actor)
        assert ready.exhausted is False
        assert len(ready.candidates) == 1

        with (
            capture_logs(offer_service.LOGGER, logging.INFO) as offer_records,
            capture_logs(invention_service.LOGGER, logging.WARNING) as invention_records,
        ):
            await offer_service.resolve_offer_choice(
                session, offer_id="offer:partial", skill_id="skill:test", declined=False
            )

        assert await _skill_count(session, actor) == 1
        by_id = {job.id: job.status for job in await _offer_rows(session, "offer:partial")}
        assert by_id == {offered.id: JobStatus.GRANTED, running.id: JobStatus.DECLINED}
        assert "offer_grant_lost" not in logged_events(offer_records)
        assert "offer_candidate_unusable" not in logged_events(invention_records)

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_a_failing_retire_still_delivers_the_answer(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        await _seed_candidate(session, actor, "offer:broken", DODGE_THEN_STRIKE, JobStatus.RUNNING)
        await _seed_candidate(session, actor, "offer:broken", PARRY_THEN_STRIKE, JobStatus.RUNNING)
        seeded = [str(job.id) for job in await _offer_rows(session, "offer:broken")]

        async def broken_retire(_session: AsyncSession, _job_ids: Sequence[UUID]) -> int:
            message = "retire failed"
            raise RuntimeError(message)

        monkeypatch.setattr(invention_service, "decline_offer_candidates", broken_retire)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:broken", prefetch=False)
            await offer_service.drain_offers()

        (ready,) = _delivered(actor)
        assert ready.exhausted is True
        (failed,) = logged_named(records, "offer_retire_failed")
        assert logged_text(failed, "actor") == actor
        assert logged_text(failed, "offer_id") == "offer:broken"
        assert _field(failed, "job_ids") == seeded
        (collected,) = logged_named(records, "offer_collected")
        assert _field(collected, "retired") == 0


class TestCollectionLog:
    """One ``offer_collected`` per collection run, every row-derived field from one read (#656)."""

    async def _collected(
        self,
        session: AsyncSession,
        monkeypatch: pytest.MonkeyPatch,
        actor: str,
        offer_id: str,
        seeded: Sequence[tuple[str, JobStatus]],
    ) -> logging.LogRecord:
        for motif_id, status in seeded:
            await _seed_candidate(session, actor, offer_id, motif_id, status)
        reads: list[str] = []
        read_rows = offer_service._candidate_jobs

        async def counted(session: AsyncSession, offer_id: str) -> list[InventionJob]:
            reads.append(offer_id)
            return await read_rows(session, offer_id)

        with capture_logs(offer_service.LOGGER, logging.INFO) as records:
            await offer_service.request_offer(session, actor=actor, level=4, offer_id=offer_id, prefetch=False)
            # After ``request_offer`` returns: it reads the rows itself, and its
            # collection task has not run yet.
            monkeypatch.setattr(offer_service, "_candidate_jobs", counted)
            await offer_service.drain_offers()

        assert reads == [offer_id]
        (collected,) = logged_named(records, "offer_collected")
        assert logged_text(collected, "actor") == actor
        assert logged_text(collected, "offer_id") == offer_id
        waited = _field(collected, "waited_s")
        assert isinstance(waited, float)
        assert waited >= 0
        assert _field(collected, "candidate_jobs") == len(seeded)
        ready, unfinished = _field(collected, "ready"), _field(collected, "unfinished")
        assert isinstance(ready, int)
        assert isinstance(unfinished, int)
        assert ready + unfinished <= len(seeded)
        assert _field(collected, "exhausted") == (ready == 0)
        return collected

    @staticmethod
    def _outcome(record: logging.LogRecord) -> dict[str, object]:
        names = ("ready", "unfinished", "retired", "deadline_hit", "exhausted")
        return {name: _field(record, name) for name in names}

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_every_candidate_ready(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        seeded = [(DODGE_THEN_STRIKE, JobStatus.OFFERED), (PARRY_THEN_STRIKE, JobStatus.OFFERED)]
        record = await self._collected(session, monkeypatch, actor_factory(), "offer:log-ready", seeded)

        assert self._outcome(record) == {
            "ready": 2,
            "unfinished": 0,
            "retired": 0,
            "deadline_hit": False,
            "exhausted": False,
        }

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_capped_with_a_partial_menu(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        seeded = [(DODGE_THEN_STRIKE, JobStatus.OFFERED), (PARRY_THEN_STRIKE, JobStatus.RUNNING)]
        record = await self._collected(session, monkeypatch, actor_factory(), "offer:log-partial", seeded)

        assert self._outcome(record) == {
            "ready": 1,
            "unfinished": 1,
            "retired": 0,
            "deadline_hit": True,
            "exhausted": False,
        }

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_exhausted(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        seeded = [(DODGE_THEN_STRIKE, JobStatus.RUNNING), (PARRY_THEN_STRIKE, JobStatus.QUEUED)]
        record = await self._collected(session, monkeypatch, actor_factory(), "offer:log-exhausted", seeded)

        assert self._outcome(record) == {
            "ready": 0,
            "unfinished": 2,
            "retired": 2,
            "deadline_hit": True,
            "exhausted": True,
        }

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("impatient")
    async def test_collected_line_renders_through_the_plain_formatter(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The real ``offer_collected`` record, formatted as a plain launch prints it (#666)."""
        actor = actor_factory()
        seeded = [(DODGE_THEN_STRIKE, JobStatus.OFFERED), (PARRY_THEN_STRIKE, JobStatus.RUNNING)]
        record = await self._collected(session, monkeypatch, actor, "offer:log-render", seeded)

        line = PlainExtrasFormatter(PLAIN_LOG_FORMAT).format(record)

        assert line.startswith(f"INFO {offer_service.LOGGER.name}: offer_collected ")
        for field in (
            "candidate_jobs=2",
            "ready=1",
            "unfinished=1",
            "deadline_hit=True",
            "exhausted=False",
            "retired=0",
        ):
            assert field in line
        assert re.search(r"waited_s=\d+\.\d+", line)
        assert "offer_id=offer:log-render" in line
        assert f"actor={body_service.actor_ref(actor)}" in line
        assert actor not in line


@pytest.mark.usefixtures("configured_engine")
class TestOfferPriority:
    """Offer candidates take the next free model-call slot, and cannot hold other work past the window (#656).

    Every test parks real mining jobs on both shared slots with ``GatedClient``
    and reads who reached the model in what order from one ``arrivals`` list.
    """

    @pytest.mark.asyncio
    async def test_an_offer_takes_the_next_free_slot_ahead_of_queued_mining(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        arrivals: list[str] = []
        mining = _serve_mining(monkeypatch, arrivals, count=3)
        offer_client = _serve(monkeypatch, GatedClient(valid_response(), label="offer", arrivals=arrivals))
        semaphore = invention_service.model_call_semaphore()

        try:
            await park_two_slots(session, mining, actor_factory)
            await mining_service.enqueue(session, actor_factory(), MINING_WORLD, mining_events())
            await _wait_until(lambda: semaphore.waiting == 1)
            await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
            await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:first", prefetch=False)
            await _wait_until(lambda: semaphore.waiting == 2)

            mining[0].release()
            await asyncio.wait_for(offer_client.entered.wait(), timeout=GATE_TIMEOUT_S)

            assert arrivals == ["mining-1", "mining-2", "offer"]
            assert mining[2].calls == 0
        finally:
            await _release_all([*mining, offer_client])

    @pytest.mark.asyncio
    async def test_a_stream_of_fresh_offers_cannot_hold_mining_past_the_window(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R2, on the gate's own clock: no real elapsed time decides who is admitted."""
        clock = FakeClock()
        monkeypatch.setitem(
            invention_service._MODEL_CALL_SEMAPHORES,
            asyncio.get_running_loop(),
            PrioritySemaphore(invention_service.MAX_INVENTION_JOBS_IN_FLIGHT, clock=clock),
        )
        semaphore = invention_service.model_call_semaphore()
        monkeypatch.setattr(semaphore, "offer_window_s", 10.0)
        first, second = actor_factory(), actor_factory()
        arrivals: list[str] = []
        mining = _serve_mining(monkeypatch, arrivals, count=3)
        offer_a = GatedClient(valid_response(), label="offer-a", arrivals=arrivals)
        offer_b = GatedClient(valid_response(), label="offer-b", arrivals=arrivals)

        try:
            await park_two_slots(session, mining, actor_factory)
            await mining_service.enqueue(session, actor_factory(), MINING_WORLD, mining_events())
            await _wait_until(lambda: semaphore.waiting == 1)
            _serve(monkeypatch, offer_a)
            await seed_bank_row(session, first, DODGE_THEN_STRIKE, score=9.0)
            await offer_service.request_offer(session, actor=first, level=4, offer_id="offer:a", prefetch=False)
            await _wait_until(lambda: semaphore.waiting == 2)

            # With the clock frozen at 0, offer A outranks the waiting mining job.
            mining[0].release()
            await asyncio.wait_for(offer_a.entered.wait(), timeout=GATE_TIMEOUT_S)
            clock.advance(11.0)

            # A fresh offer B, stamped at 11, against a mining job that has waited 11.
            _serve(monkeypatch, offer_b)
            await seed_bank_row(session, second, DODGE_THEN_STRIKE, score=9.0)
            await offer_service.request_offer(session, actor=second, level=4, offer_id="offer:b", prefetch=False)
            await _wait_until(lambda: semaphore.waiting == 2)

            offer_a.release()
            await asyncio.wait_for(mining[2].entered.wait(), timeout=GATE_TIMEOUT_S)

            assert arrivals[-1] == "mining-3"
            assert offer_b.calls == 0
        finally:
            await _release_all([*mining, offer_a, offer_b])

    @pytest.mark.asyncio
    async def test_a_retired_slot_waiting_candidate_is_demoted_and_skips_its_call(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R3 + R2: the decline demotes the waiter at once, and its re-check passes the slot straight on."""
        actor = actor_factory()
        arrivals: list[str] = []
        mining = _serve_mining(monkeypatch, arrivals, count=3)
        offer_client = _serve(monkeypatch, GatedClient(valid_response(), label="offer", arrivals=arrivals))
        semaphore = invention_service.model_call_semaphore()

        try:
            await park_two_slots(session, mining, actor_factory)
            await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
            await offer_service.request_offer(session, actor=actor, level=4, offer_id="offer:retired", prefetch=False)
            await _await_statuses(session, "offer:retired", [JobStatus.RUNNING])
            await _wait_until(lambda: semaphore.waiting == 1)
            # Enqueued after the offer, so the demoted offer waiter is still first in line.
            await mining_service.enqueue(session, actor_factory(), MINING_WORLD, mining_events())
            await _wait_until(lambda: semaphore.waiting == 2)

            with capture_logs(invention_service.LOGGER, logging.INFO) as records:
                await offer_service.resolve_offer_choice(
                    session, offer_id="offer:retired", skill_id=None, declined=True
                )
                assert semaphore.waiting_at(SlotPriority.OFFER) == 0

                mining[0].release()
                await asyncio.wait_for(mining[2].entered.wait(), timeout=GATE_TIMEOUT_S)
        finally:
            await _release_all([*mining, offer_client])

        (row,) = await _offer_rows(session, "offer:retired")
        assert offer_client.calls == 0
        assert row.status == JobStatus.DECLINED
        assert row.response_json is None
        assert "invention_offer_candidate_skipped" in logged_events(records)
        assert arrivals[-1] == "mining-3"


TrackedProgress = tuple[GenerationProgress, FakeClock]


async def _job_ids(session: AsyncSession, offer_id: str) -> list[UUID]:
    return [job.id for job in await _offer_rows(session, offer_id)]


def _report(offer_id: str, state: OfferStatusState, latency_ms: int | None = None) -> offer_service.OfferStatusReport:
    return offer_service.OfferStatusReport(offer_id=offer_id, state=state, latency_ms=latency_ms)


class TestOfferStatus:
    """Where an offer still in flight stands, as the link's ``offer_status`` reply reads it (#687, RFC 0012 A10).

    The real ``_work`` path drives every phase: two mining jobs parked on both
    shared slots hold a candidate ``queued``, ``GatedClient`` holds it inside
    its model call (``thinking``), and ``hold_judge`` holds it being judged
    (``validating``). ``tracked_progress`` gives a test an empty tracker on a
    clock of its own, so a latency figure is a known delta, not elapsed time.
    """

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("configured_engine", "tracked_progress")
    async def test_a_candidate_waiting_for_a_slot_reports_queued(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        mining = _serve_mining(monkeypatch, [], count=2)
        offer_client = _serve(monkeypatch, GatedClient(valid_response()))
        semaphore = invention_service.model_call_semaphore()

        try:
            await park_two_slots(session, mining, actor_factory)
            await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
            await offer_service.request_offer(
                session, actor=actor, level=4, offer_id="offer:status-queued", prefetch=False
            )
            await _await_statuses(session, "offer:status-queued", [JobStatus.RUNNING])
            await _wait_until(lambda: semaphore.waiting == 1)

            # The row already reads ``running``: only a marker set before the claim committed says ``queued``.
            reports = await offer_service.offer_statuses([actor])
        finally:
            await _release_all([*mining, offer_client])

        assert reports == [_report("offer:status-queued", QUEUED)]

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("tracked_progress")
    async def test_a_candidate_inside_its_model_call_reports_thinking(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        client = _serve(monkeypatch, GatedClient(valid_response()))

        try:
            await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
            await offer_service.request_offer(
                session, actor=actor, level=4, offer_id="offer:status-thinking", prefetch=False
            )
            await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)
            reports = await offer_service.offer_statuses([actor])
        finally:
            await _release_all([client])

        assert reports == [_report("offer:status-thinking", THINKING)]

    @pytest.mark.asyncio
    async def test_a_candidate_being_judged_reports_validating(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        tracked_progress: TrackedProgress,
    ) -> None:
        tracked, _ = tracked_progress
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        judging = hold_judge(monkeypatch)

        try:
            await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
            await offer_service.request_offer(
                session, actor=actor, level=4, offer_id="offer:status-validating", prefetch=False
            )
            (job_id,) = await _job_ids(session, "offer:status-validating")
            await _wait_until(lambda: tracked.phase(job_id) == VALIDATING)
            reports = await offer_service.offer_statuses([actor])
        finally:
            judging.set()
            await _settle()

        assert reports == [_report("offer:status-validating", VALIDATING)]

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("tracked_progress")
    async def test_an_offer_is_reported_only_for_the_actor_that_asked(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        mine, theirs = actor_factory(), actor_factory()
        client = _serve(monkeypatch, GatedClient(valid_response()))

        try:
            await seed_bank_row(session, theirs, DODGE_THEN_STRIKE, score=9.0)
            await offer_service.request_offer(
                session, actor=theirs, level=4, offer_id="offer:status-theirs", prefetch=False
            )
            await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)
            mine_only = await offer_service.offer_statuses([mine])
            both = await offer_service.offer_statuses([mine, theirs])
        finally:
            await _release_all([client])

        assert mine_only == []
        assert both == [_report("offer:status-theirs", THINKING)]

    @pytest.mark.asyncio
    async def test_an_answered_offer_reports_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        _serve(monkeypatch, StubClient(valid_response()))
        await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)

        await offer_service.request_offer(
            session, actor=actor, level=4, offer_id="offer:status-answered", prefetch=False
        )
        await _settle()

        assert "offer:status-answered" not in offer_service._FLIGHTS
        assert await offer_service.offer_statuses([actor]) == []
        assert [ready.offer_id for ready in _delivered(actor)] == ["offer:status-answered"]

    @pytest.mark.asyncio
    async def test_a_resolved_offer_reports_nothing_even_while_its_rows_are_watched(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        jobs = await _offer_two(session, actor, "offer:status-resolved", monkeypatch)
        _delivered(actor)

        await offer_service.resolve_offer_choice(
            session, offer_id="offer:status-resolved", skill_id=jobs[0].skill_id, declined=False
        )

        assert await offer_service.offer_statuses([actor]) == []
        # A collection still watching the rows (one racing the choice) reads them closed, not ``validating``.
        flight = offer_service._Flight(actor=actor, job_ids=tuple(job.id for job in jobs))
        monkeypatch.setitem(offer_service._FLIGHTS, "offer:status-resolved", flight)
        assert await offer_service.offer_statuses([actor]) == []

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("tracked_progress")
    @pytest.mark.parametrize(
        ("seeded", "state"),
        [(JobStatus.RUNNING, THINKING), (JobStatus.QUEUED, QUEUED)],
    )
    async def test_a_row_with_no_marker_reports_its_db_status(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        seeded: JobStatus,
        state: OfferStatusState,
    ) -> None:
        """Seeded rows no ``_work`` claimed, re-collected by ``request_offer``: the row's own status is the truth.

        The collection's deadline runs on a frozen clock, so the read cannot race
        it; advancing past the deadline then retires the rows and ends it.
        """
        actor = actor_factory()
        offer_id = f"offer:status-seeded-{seeded.value}"
        clock = await _seeded_collection(session, actor, monkeypatch, offer_id, seeded)

        reports = await offer_service.offer_statuses([actor])

        clock.advance(settings.oracle_offer_deadline_s + 1.0)
        await offer_service.drain_offers()
        assert reports == [_report(offer_id, state)]
        assert await offer_service.offer_statuses([actor]) == []

    @pytest.mark.asyncio
    async def test_a_flight_whose_rows_are_gone_reports_nothing_and_writes_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """R5: a flight only names which rows to read; no row read, nothing sent, and nothing created."""
        actor = actor_factory()
        ghosts = (uuid4(), uuid4())
        flight = offer_service._Flight(actor=actor, job_ids=ghosts)
        monkeypatch.setitem(offer_service._FLIGHTS, "offer:status-ghost", flight)

        assert await offer_service.offer_statuses([actor]) == []

        session.expire_all()
        found = await session.execute(select(col(InventionJob.id)).where(col(InventionJob.id).in_(ghosts)))
        assert found.all() == []
        assert await _offer_rows(session, "offer:status-ghost") == []

    @pytest.mark.asyncio
    async def test_latency_is_absent_until_a_candidate_finishes_then_reads_the_tracked_clock(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        tracked_progress: TrackedProgress,
    ) -> None:
        tracked, clock = tracked_progress
        first, second = actor_factory(), actor_factory()
        first_client = _serve(monkeypatch, GatedClient(valid_response()))
        try:
            await seed_bank_row(session, first, DODGE_THEN_STRIKE, score=9.0)
            await offer_service.request_offer(
                session, actor=first, level=4, offer_id="offer:status-first", prefetch=False
            )
            await asyncio.wait_for(first_client.entered.wait(), timeout=GATE_TIMEOUT_S)
            before = await offer_service.offer_statuses([first])
            clock.advance(2.5)
        finally:
            await _release_all([first_client])

        assert before == [_report("offer:status-first", THINKING)]
        assert tracked.latency_ms() == 2500

        second_client = _serve(monkeypatch, GatedClient(valid_response()))
        try:
            await seed_bank_row(session, second, DODGE_THEN_STRIKE, score=9.0)
            await offer_service.request_offer(
                session, actor=second, level=4, offer_id="offer:status-second", prefetch=False
            )
            await asyncio.wait_for(second_client.entered.wait(), timeout=GATE_TIMEOUT_S)
            after = await offer_service.offer_statuses([first, second])
        finally:
            await _release_all([second_client])

        # World-level, not this offer's own elapsed time: the first offer's sample rides the second's status.
        assert after == [_report("offer:status-second", THINKING, 2500)]

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("configured_engine")
    async def test_mining_and_non_offer_invention_never_enter_the_window(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        tracked_progress: TrackedProgress,
    ) -> None:
        tracked, clock = tracked_progress
        (mining,) = _serve_mining(monkeypatch, [], count=1)
        await _park_mining(session, mining, actor_factory())
        clock.advance(4.0)
        await _release_all([mining])

        _serve(monkeypatch, StubClient(valid_response()))
        job_id = await _run_one(session, actor=actor_factory())

        # Judged and granted: it passed every marker point, and none of them heard it.
        assert (await _reload(session, job_id)).status == JobStatus.GRANTED
        assert tracked.latency_ms() is None
        assert tracked._generations == {}

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("configured_engine")
    async def test_a_candidate_retired_while_waiting_records_no_latency(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
        tracked_progress: TrackedProgress,
    ) -> None:
        tracked, clock = tracked_progress
        actor = actor_factory()
        mining = _serve_mining(monkeypatch, [], count=2)
        offer_client = _serve(monkeypatch, GatedClient(valid_response()))
        semaphore = invention_service.model_call_semaphore()

        try:
            await park_two_slots(session, mining, actor_factory)
            await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
            await offer_service.request_offer(
                session, actor=actor, level=4, offer_id="offer:status-retired", prefetch=False
            )
            (job_id,) = await _job_ids(session, "offer:status-retired")
            await _wait_until(lambda: semaphore.waiting == 1)
            assert tracked.phase(job_id) == QUEUED
            clock.advance(3.0)
            await offer_service.resolve_offer_choice(
                session, offer_id="offer:status-retired", skill_id=None, declined=True
            )
        finally:
            await _release_all([*mining, offer_client])

        assert offer_client.calls == 0
        assert tracked.phase(job_id) is None
        assert tracked.latency_ms() is None

    @pytest.mark.asyncio
    async def test_an_offer_answered_during_the_read_reports_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        actor = actor_factory()
        client = _serve(monkeypatch, GatedClient(valid_response()))
        read_rows = offer_service._candidate_rows

        async def answered_meanwhile(session: AsyncSession, job_ids: Sequence[UUID]) -> list[tuple[UUID, JobStatus]]:
            rows = await read_rows(session, job_ids)
            # What ``_collect`` does just before ``mark_offer_ready``, landing while this read awaited.
            offer_service._FLIGHTS.pop("offer:status-raced", None)
            return rows

        try:
            await seed_bank_row(session, actor, DODGE_THEN_STRIKE, score=9.0)
            await offer_service.request_offer(
                session, actor=actor, level=4, offer_id="offer:status-raced", prefetch=False
            )
            await asyncio.wait_for(client.entered.wait(), timeout=GATE_TIMEOUT_S)
            monkeypatch.setattr(offer_service, "_candidate_rows", answered_meanwhile)
            reports = await offer_service.offer_statuses([actor])
        finally:
            await _release_all([client])

        assert reports == []

    @pytest.mark.asyncio
    async def test_a_finished_collections_callback_cannot_remove_a_later_registration(
        self, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """A done callback runs a loop turn after its task ends; a collection registered in between is not its own."""
        offer_id = "offer:status-reregistered"
        flight = offer_service._Flight(actor=actor_factory(), job_ids=(uuid4(),))
        hold = asyncio.Event()

        async def finished() -> None:
            return None

        async def collecting() -> None:
            await hold.wait()

        stale = asyncio.create_task(finished())
        await stale
        later = asyncio.create_task(collecting())
        try:
            monkeypatch.setitem(offer_service._COLLECTING, offer_id, later)
            monkeypatch.setitem(offer_service._FLIGHTS, offer_id, flight)

            offer_service._collection_done(offer_id, stale)

            assert offer_service._COLLECTING.get(offer_id) is later
            assert offer_service._FLIGHTS.get(offer_id) is flight

            offer_service._collection_done(offer_id, later)

            assert offer_id not in offer_service._COLLECTING
            assert offer_id not in offer_service._FLIGHTS
        finally:
            hold.set()
            await later
