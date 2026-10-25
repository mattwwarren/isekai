"""What a social break enqueues for teaching (C4), and how a talked-down bravest teaches
from its floor document and marks the body (RFC 0008 A3, RFC 0011 A1).

Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

from collections.abc import Callable, Sequence

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession, async_sessionmaker
from sqlmodel import col

from isekai_oracle.contract.common import Outcome, SocialBreakState, Verb
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.floor import Floor, FloorEvent
from isekai_oracle.core.config import settings
from isekai_oracle.floors import service as floor_service
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.invention_job import InventionJob
from isekai_oracle.models.motif_tracker_state import MotifTrackerState
from isekai_oracle.motifs.engine import MotifEngine, SkillFire
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.services import body_service, link_service, skill_service, teaching_service
from isekai_oracle.services.body_service import BodyState
from isekai_oracle.tests.helpers.events import make_ctx, make_event
from isekai_oracle.tests.integration.link_service.conftest import CROWD, _bravest_break
from isekai_oracle.tests.integration.support.bodies import body_row_is_locked, body_rows
from isekai_oracle.tests.integration.support.credit import committed_claim
from isekai_oracle.tests.integration.support.floors import BRAVEST_EVENT_ID, floor_with_bravest
from isekai_oracle.tests.integration.support.invention import _taught_jobs
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory
from isekai_oracle.tests.integration.support.wheel import turn_and_commit


class TestTeachingEnqueue:
    """C4: a social break against an NPC is what puts a taught skill in the queue.

    Wired here rather than folded into ``ingest_events``' own crossing loop:
    ``link_service`` sequences credit -> motifs -> invention, and teaching is a
    fourth step on the same events, not a different kind of crossing.
    """

    @pytest.fixture(autouse=True)
    def _engine(self) -> None:
        link_service.configure(MotifEngine(load_shipped_motifs()))

    @staticmethod
    def _break_event(actor: str, persona_id: str, **ctx_overrides: object) -> Event:
        return make_event(
            actor=actor,
            verb=Verb.PERSUADE,
            outcome=Outcome.SUCCESS,
            target=f"npc:{persona_id}",
            ctx=make_ctx(floor=FLOOR_WITH_PERSONAS, **ctx_overrides),
        )

    @pytest.mark.asyncio
    async def test_a_social_break_enqueues_a_teaching_job(
        self, session: AsyncSession, actor_factory: Callable[[], str], teaching_floor: Floor
    ) -> None:
        actor = actor_factory()
        persona = teaching_floor.personas[0]
        session.add(MotifTrackerState(actor=actor, motif_id=CROWD, score=9.0, last_hit_t=1, crossed=True))
        await session.commit()

        await link_service.ingest_events(
            session, [self._break_event(actor, persona.id, social_break=SocialBreakState.YIELD)]
        )
        await invention_service.drain_jobs()

        assert await _teaching_jobs(session, actor) == 1

    @pytest.mark.asyncio
    async def test_an_event_with_no_social_break_enqueues_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str], teaching_floor: Floor
    ) -> None:
        """The discriminator: the same verb against the same NPC, without the break."""
        actor = actor_factory()
        persona = teaching_floor.personas[0]
        session.add(MotifTrackerState(actor=actor, motif_id=CROWD, score=9.0, last_hit_t=1, crossed=True))
        await session.commit()

        await link_service.ingest_events(session, [self._break_event(actor, persona.id)])
        await invention_service.drain_jobs()

        assert await _teaching_jobs(session, actor) == 0

    @pytest.mark.asyncio
    async def test_the_taught_job_carries_the_teachers_own_text(
        self, session: AsyncSession, actor_factory: Callable[[], str], teaching_floor: Floor
    ) -> None:
        actor = actor_factory()
        persona = teaching_floor.personas[0]
        session.add(MotifTrackerState(actor=actor, motif_id=CROWD, score=9.0, last_hit_t=1, crossed=True))
        await session.commit()

        await link_service.ingest_events(
            session, [self._break_event(actor, persona.id, social_break=SocialBreakState.YIELD)]
        )
        await invention_service.drain_jobs()

        result = await session.execute(
            select(InventionJob).where(
                col(InventionJob.actor) == actor, col(InventionJob.teacher_persona_id).is_not(None)
            )
        )
        job = result.scalars().one()
        assert job.teacher_persona_id == persona.id
        assert job.teacher_text == persona.text

    @pytest.mark.asyncio
    async def test_a_rotation_zero_teacher_is_still_found_after_a_turn(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        teaching_floor: Floor,
    ) -> None:
        """The teacher is resolved by persona id, whose rotation picks the document (RFC 0010 D-WHEEL)."""
        actor = actor_factory()
        persona = teaching_floor.personas[0]
        await turn_and_commit(session_maker, settings.world_id)
        session.add(MotifTrackerState(actor=actor, motif_id=CROWD, score=9.0, last_hit_t=1, crossed=True))
        await session.commit()

        await link_service.ingest_events(
            session, [self._break_event(actor, persona.id, social_break=SocialBreakState.YIELD)]
        )
        await invention_service.drain_jobs()

        [job] = await _taught_jobs(session, actor)
        assert job.teacher_persona_id == persona.id
        assert job.teacher_text == persona.text

    @pytest.mark.asyncio
    async def test_a_break_against_an_anonymous_body_enqueues_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str], teaching_floor: Floor
    ) -> None:
        assert teaching_floor is not None
        actor = actor_factory()

        await link_service.ingest_events(
            session,
            [
                make_event(
                    actor=actor,
                    verb=Verb.PERSUADE,
                    outcome=Outcome.SUCCESS,
                    target="npc:room:0:1",
                    ctx=make_ctx(floor=FLOOR_WITH_PERSONAS, social_break=SocialBreakState.YIELD),
                )
            ],
        )
        await invention_service.drain_jobs()

        assert await _teaching_jobs(session, actor) == 0


@pytest.mark.usefixtures("parked_invention_jobs")
class TestBravestTeachingEnqueue:
    """D-BRAVEST (RFC 0008 A3): floor five's bravest, talked down, teaches from its own document.

    Nobody here has a crossed motif on record: the motif is the one the floor
    document names, which is the whole difference from a persona's teaching.
    """

    @pytest.fixture(autouse=True)
    def _engine(self) -> None:
        link_service.configure(MotifEngine(load_shipped_motifs()))

    @pytest.mark.asyncio
    @pytest.mark.parametrize("state", [SocialBreakState.YIELD, SocialBreakState.FOLLOW])
    async def test_a_bested_break_on_the_bravest_enqueues_a_taught_job_from_the_document(
        self, session: AsyncSession, actor_factory: Callable[[], str], state: SocialBreakState
    ) -> None:
        """``yield`` and ``follow`` are both "bested" (``BESTED_BREAK_STATES``), so both teach."""
        document = await floor_with_bravest(session, settings.world_id)
        bravest = document.event(BRAVEST_EVENT_ID)
        assert bravest is not None
        actor = actor_factory()

        await link_service.ingest_events(session, [_bravest_break(actor, state)])

        [job] = await _taught_jobs(session, actor)
        assert job.motif_id == bravest.motif_id == "dodge_then_strike"
        assert job.teacher_persona_id == BRAVEST_EVENT_ID
        assert job.teacher_text == bravest.text

    @pytest.mark.asyncio
    async def test_a_second_yield_break_on_the_same_bravest_enqueues_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        await floor_with_bravest(session, settings.world_id)
        actor = actor_factory()
        first = _bravest_break(actor, SocialBreakState.YIELD)
        second = _bravest_break(actor, SocialBreakState.YIELD).model_copy(update={"id": f"{first.id}-again"})

        await link_service.ingest_events(session, [first])
        await link_service.ingest_events(session, [second])

        assert len(await _taught_jobs(session, actor)) == 1

    @pytest.mark.asyncio
    async def test_a_bested_break_on_a_later_miniboss_floor_enqueues_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str], monkeypatch: pytest.MonkeyPatch
    ) -> None:
        document = await floor_with_bravest(session, settings.world_id)

        async def named_bravest(*_args: object) -> FloorEvent:
            return document.events[0]

        monkeypatch.setattr(teaching_service, "_bravest", named_bravest)
        event = _bravest_break(actor_factory(), SocialBreakState.YIELD).model_copy(
            update={"ctx": make_ctx(floor=15, social_break=SocialBreakState.YIELD)}
        )

        await link_service.ingest_events(session, [event])

        assert await _taught_jobs(session, event.actor) == []

    @pytest.mark.asyncio
    async def test_a_break_on_a_miniboss_event_id_the_floor_does_not_name_enqueues_nothing(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        await floor_with_bravest(session, settings.world_id)
        actor = actor_factory()

        await link_service.ingest_events(
            session, [_bravest_break(actor, SocialBreakState.YIELD, target="enemy:miniboss:event:5:9")]
        )

        assert await _taught_jobs(session, actor) == []


def _bested_key(actor: str, ordinal: int) -> str:
    return teaching_service._bravest_bested_key(settings.world_id, actor, BRAVEST_EVENT_ID, ordinal)


async def _bested(session_maker: async_sessionmaker[AsyncSession], actor: str) -> list[bool]:
    """Whether each of ``actor``'s bodies, in ordinal order, has bested the bravest, as committed."""
    return [row.bested_bravest_at is not None for row in await body_rows(session_maker, actor)]


async def _committed_jobs(session_maker: async_sessionmaker[AsyncSession], actor: str) -> int:
    async with session_maker() as observer:
        return len(await _taught_jobs(observer, actor))


async def _enqueue_nothing(*_args: object, **_kwargs: object) -> None:
    return None


async def _assert_no_body_lock_reaches_credit_fires(
    session: AsyncSession,
    session_maker: async_sessionmaker[AsyncSession],
    actor: str,
    grant_skill: GrantSkillFactory,
    monkeypatch: pytest.MonkeyPatch,
) -> None:
    """Break the bravest with a real fire, and ask from outside whether the body row is locked as credit begins.

    The fire is real because ``ingest_events`` calls ``credit_fires`` only
    ``if fires``, and a fire exists only for a granted skill of the same actor
    the event names: without it the probe below would never run.
    """
    await floor_with_bravest(session, settings.world_id)
    skill = await grant_skill(actor)
    real_credit_fires = skill_service.credit_fires
    locked_on_entry: list[bool] = []

    async def probe_then_credit(own: AsyncSession, fires: Sequence[SkillFire]) -> object:
        locked_on_entry.append(await body_row_is_locked(session_maker, actor))
        return await real_credit_fires(own, fires)

    monkeypatch.setattr(skill_service, "credit_fires", probe_then_credit)
    event = _bravest_break(actor, SocialBreakState.YIELD).model_copy(update={"skills_fired": [skill.id]})

    await link_service.ingest_events(session, [event])

    assert locked_on_entry == [False]
    assert await _bested(session_maker, actor) == [True]
    await session.refresh(skill)
    assert skill.use_count > 0.0


@pytest.mark.usefixtures("parked_invention_jobs")
class TestBravestTeachingMarksTheBody:
    """RFC 0011 A1 (#545) on the ingest path: the claim is once per body, and so is the mark.

    A won claim, its ``bested_bravest_at`` mark and its job commit together in
    ``enqueue_taught``'s transaction (operator option (c)), so nothing is left
    pending between events and no ``body`` lock is carried into
    ``credit_fires``' rank-6 ``skills`` lock.
    """

    @pytest.fixture(autouse=True)
    def _engine(self) -> None:
        link_service.configure(MotifEngine(load_shipped_motifs()))

    @pytest.mark.asyncio
    async def test_a_talked_down_bravest_marks_body_zero_and_pays_body_one_once_more(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
    ) -> None:
        await floor_with_bravest(session, settings.world_id)
        actor = actor_factory()
        first = _bravest_break(actor, SocialBreakState.YIELD)

        await link_service.ingest_events(session, [first])
        assert await _bested(session_maker, actor) == [True]
        assert await committed_claim(session_maker, _bested_key(actor, 0)) is True

        await body_service.end_current_body(session, actor)
        await session.commit()
        await link_service.ingest_events(session, [first.model_copy(update={"id": f"{first.id}-body-one"})])
        await link_service.ingest_events(session, [first.model_copy(update={"id": f"{first.id}-body-one-again"})])

        assert await _bested(session_maker, actor) == [True, True]
        assert await committed_claim(session_maker, _bested_key(actor, 1)) is True
        assert await _committed_jobs(session_maker, actor) == 2

    @pytest.mark.asyncio
    async def test_each_breaks_claim_mark_and_job_are_committed_before_the_next_event_is_read(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Nothing pending between events: by the second player's lazy read the first's whole reward is durable."""
        await floor_with_bravest(session, settings.world_id)
        first_player, second_player = actor_factory(), actor_factory()
        real_current_body = body_service.current_body
        seen_by_the_second: list[tuple[bool, list[bool], int]] = []

        async def watch(own: AsyncSession, actor: str) -> BodyState:
            if actor == second_player:
                seen_by_the_second.append(
                    (
                        await committed_claim(session_maker, _bested_key(first_player, 0)),
                        await _bested(session_maker, first_player),
                        await _committed_jobs(session_maker, first_player),
                    )
                )
            return await real_current_body(own, actor)

        monkeypatch.setattr(body_service, "current_body", watch)

        await link_service.ingest_events(
            session,
            [
                _bravest_break(first_player, SocialBreakState.YIELD),
                _bravest_break(second_player, SocialBreakState.YIELD),
            ],
        )

        assert seen_by_the_second == [(True, [True], 1)]
        for player in (first_player, second_player):
            assert await committed_claim(session_maker, _bested_key(player, 0)) is True
            assert await _bested(session_maker, player) == [True]
            assert await _committed_jobs(session_maker, player) == 1

    @pytest.mark.asyncio
    async def test_no_body_lock_is_held_when_credit_fires_takes_the_skills(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Released by ``enqueue_taught``'s own commit."""
        await _assert_no_body_lock_reaches_credit_fires(session, session_maker, actor, grant_skill, monkeypatch)

    @pytest.mark.asyncio
    async def test_no_body_lock_is_held_when_credit_fires_follows_a_claim_that_enqueued_nothing(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        """Released by the caller's defensive commit when ``enqueue_taught`` returns ``None``."""
        monkeypatch.setattr(invention_service, "enqueue_taught", _enqueue_nothing)

        await _assert_no_body_lock_reaches_credit_fires(session, session_maker, actor, grant_skill, monkeypatch)

    @pytest.mark.asyncio
    async def test_a_failure_inside_enqueue_taught_commits_neither_the_claim_nor_the_mark(
        self,
        session: AsyncSession,
        session_maker: async_sessionmaker[AsyncSession],
        actor_factory: Callable[[], str],
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        await floor_with_bravest(session, settings.world_id)
        actor = actor_factory()

        async def explode(*_args: object, **_kwargs: object) -> None:
            message = "the job could not be queued"
            raise RuntimeError(message)

        monkeypatch.setattr(invention_service, "_enqueue_and_schedule", explode)

        with pytest.raises(RuntimeError, match="the job could not be queued"):
            await link_service.ingest_events(session, [_bravest_break(actor, SocialBreakState.YIELD)])

        assert await committed_claim(session_maker, _bested_key(actor, 0)) is False
        assert await _bested(session_maker, actor) == [False]
        assert await body_row_is_locked(session_maker, actor) is True
        await session.rollback()
        assert await body_row_is_locked(session_maker, actor) is False


FLOOR_WITH_PERSONAS = 3


@pytest.fixture
async def teaching_floor(session: AsyncSession) -> Floor:
    """The floor the broken NPC stands on, so ``teaching_service`` can read its text."""
    return await floor_service.generate_floor(
        session,
        settings.world_id,
        FLOOR_WITH_PERSONAS,
        floor_service.seed_for_world(settings.world_id),
    )


async def _teaching_jobs(session: AsyncSession, actor: str) -> int:
    result = await session.execute(
        select(func.count())
        .select_from(InventionJob)
        .where(col(InventionJob.actor) == actor, col(InventionJob.teacher_persona_id).is_not(None))
    )
    return int(result.scalar_one())
