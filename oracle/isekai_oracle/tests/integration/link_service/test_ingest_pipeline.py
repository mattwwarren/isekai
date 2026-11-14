"""The link's ingest pipeline and its grant-delivery bookkeeping (RFC 0001 C1).

``ingest_events`` is the one place credit, motifs and the crossing bank run in
sequence, so the ordering assertion below is the contract: a crossing the motif
engine has not seen yet cannot bank, and the bank is the last write (RFC 0017
A1), so nothing it adds can abort credit, evolution, teaching or pair counting
on events already claimed.

Integration rather than unit because every step of that sequence is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

from collections.abc import Callable, Sequence
from uuid import UUID

import pytest
from sqlalchemy import func, select
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.event import Event
from isekai_oracle.contract.link_report import MeditatePayload
from isekai_oracle.contract.skill import Skill
from isekai_oracle.invention import service as invention_service
from isekai_oracle.models.skill import GrantedSkill
from isekai_oracle.models.verb_proficiency import ProficiencyDelta
from isekai_oracle.motifs.compiler import compile_motif
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.motifs.export import motif_document
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services import (
    credit_service,
    crossing_bank_service,
    link_service,
    mining_service,
    skill_pair_service,
    skill_service,
    teaching_service,
)
from isekai_oracle.services.crossing_bank_service import FlooredCrossing
from isekai_oracle.tests.helpers.mining import MINED_MOTIF_ID, mined_motif_document
from isekai_oracle.tests.integration.link_service.conftest import CROWD, _crossing_run, _in_transaction, _no_enqueue
from isekai_oracle.tests.integration.support.skills import GrantSkillFactory, MinedMotifRowFactory
from isekai_oracle.tests.unit.motifs.test_model_mined import MINED_DOC


class TestPipelineOrder:
    async def test_it_runs_credit_then_motifs_and_banks_last(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The bank and its partition reads come after every pre-existing step (RFC 0017 A1)."""
        calls: list[str] = []
        real_credit = credit_service.ingest
        real_batch = crowd_engine.ingest_batch
        real_teaching = teaching_service.maybe_enqueue_teaching
        real_pairs = skill_pair_service.record_pairs
        real_miner = mining_service.maybe_schedule
        real_held = skill_service.held_motif_ids
        real_bank = crossing_bank_service.bank_crossings

        def record(name: str) -> None:
            if not calls or calls[-1] != name:
                calls.append(name)

        async def record_credit(db: AsyncSession, events: list[Event]) -> tuple[list[ProficiencyDelta], set[str]]:
            record("credit")
            return await real_credit(db, events)

        async def record_batch(db: AsyncSession, events: Sequence[Event]) -> list[MotifCrossing]:
            record("motifs")
            return await real_batch(db, events)

        async def record_teaching(db: AsyncSession, event: Event) -> UUID | None:
            record("teaching")
            return await real_teaching(db, event)

        async def record_pairs(db: AsyncSession, events: Sequence[Event]) -> None:
            record("pairs")
            await real_pairs(db, events)

        async def record_miner(db: AsyncSession, owner: str, events: Sequence[Event]) -> UUID | None:
            record("miner")
            return await real_miner(db, owner, events)

        async def record_held(db: AsyncSession, who: str) -> set[str]:
            record("held")
            return await real_held(db, who)

        async def record_bank(db: AsyncSession, entries: Sequence[FlooredCrossing], *, rotation: int) -> int:
            record("bank")
            return await real_bank(db, entries, rotation=rotation)

        monkeypatch.setattr(credit_service, "ingest", record_credit)
        monkeypatch.setattr(crowd_engine, "ingest_batch", record_batch)
        monkeypatch.setattr(teaching_service, "maybe_enqueue_teaching", record_teaching)
        monkeypatch.setattr(skill_pair_service, "record_pairs", record_pairs)
        monkeypatch.setattr(mining_service, "maybe_schedule", record_miner)
        monkeypatch.setattr(skill_service, "held_motif_ids", record_held)
        monkeypatch.setattr(crossing_bank_service, "bank_crossings", record_bank)

        await link_service.ingest_events(session, _crossing_run(actor))

        assert calls == ["credit", "motifs", "teaching", "pairs", "miner", "held", "bank"]

    async def test_a_batch_that_crosses_nothing_banks_nothing(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, banked: list[MotifCrossing]
    ) -> None:
        assert crowd_engine is not None

        await link_service.ingest_events(session, _crossing_run(actor)[:2])

        assert banked == []

    async def test_an_empty_batch_is_a_no_op(self, session: AsyncSession, crowd_engine: MotifEngine) -> None:
        assert crowd_engine is not None

        assert await link_service.ingest_events(session, []) == []


class TestGrantsReturned:
    async def test_a_granted_skill_comes_back_as_an_actor_skill_pair(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        granted = await link_service.ingest_events(session, _crossing_run(actor))

        assert [(grant.actor, grant.skill.id) for grant in granted] == [(actor, "skill:tide-step")]
        assert isinstance(granted[0][1], Skill)
        # A shipped trigger: nothing to carry beside the skill (#781).
        assert granted[0].motif is None

    async def test_a_repeat_call_does_not_re_offer_a_grant_already_dispatched(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        first = await link_service.ingest_events(session, _crossing_run(actor))
        link_service.record_dispatch(actor, link_service.next_seq(), first[0][1].id)
        second = await link_service.ingest_events(session, _crossing_run(actor))

        assert second == []

    async def test_another_actors_grant_is_not_offered_on_this_actors_batch(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)
        mine, theirs = actor_factory(), actor_factory()
        await grant_skill(theirs, id="skill:their-step", motif_id=CROWD)

        granted = await link_service.ingest_events(session, _crossing_run(mine))

        assert granted == []


class TestAckCoverageGatesDelivery:
    async def test_a_dispatched_grant_is_not_sent_until_an_ack_covers_its_seq(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)
        await link_service.ingest_events(session, _crossing_run(actor))
        seq = link_service.next_seq()
        link_service.record_dispatch(actor, seq, "skill:tide-step")

        assert await link_service.undelivered_grants(session, [actor]) != []

        link_service.apply_ack(seq, [actor])

        assert await link_service.undelivered_grants(session, [actor]) == []

    async def test_an_ack_covering_the_seq_does_not_settle_an_actor_the_caller_does_not_host(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
    ) -> None:
        """The outbound seq is one counter for every socket: a watermark settles only the actors its sender hosts."""
        mine, theirs = actor_factory(), actor_factory()
        await grant_skill(mine, id="skill:tide-step", motif_id=CROWD)
        seq = link_service.next_seq()
        link_service.record_dispatch(mine, seq, "skill:tide-step")

        link_service.apply_ack(seq, [theirs])

        assert await link_service.undelivered_grants(session, [mine]) != []

        link_service.apply_ack(seq, [mine])

        assert await link_service.undelivered_grants(session, [mine]) == []

    async def test_an_ack_for_no_actors_settles_nothing(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
    ) -> None:
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)
        seq = link_service.next_seq()
        link_service.record_dispatch(actor, seq, "skill:tide-step")

        link_service.apply_ack(seq, [])

        assert await link_service.undelivered_grants(session, [actor]) != []

    async def test_an_ack_short_of_the_grants_seq_leaves_it_undelivered(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor: str,
        grant_skill: GrantSkillFactory,
        monkeypatch: pytest.MonkeyPatch,
    ) -> None:
        assert crowd_engine is not None
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)
        await link_service.ingest_events(session, _crossing_run(actor))
        earlier = link_service.next_seq()
        seq = link_service.next_seq()
        link_service.record_dispatch(actor, seq, "skill:tide-step")

        link_service.apply_ack(earlier, [actor])

        assert await link_service.undelivered_grants(session, [actor]) != []

    async def test_undispatched_grants_skips_dispatched_and_confirmed_skills(
        self,
        session: AsyncSession,
        actor_factory: Callable[[], str],
        grant_skill: GrantSkillFactory,
    ) -> None:
        """What the reply to an ``offer_choice`` or an ``event`` sends: grants no frame has carried yet (#614)."""
        mine, theirs = actor_factory(), actor_factory()
        await grant_skill(mine, id="skill:tide-step", motif_id=CROWD)
        await grant_skill(theirs, id="skill:their-step", motif_id=CROWD)

        before = await link_service.undispatched_grants(session, [mine])

        seq = link_service.next_seq()
        link_service.record_dispatch(mine, seq, "skill:tide-step")
        dispatched = await link_service.undispatched_grants(session, [mine])
        # Dispatched but unconfirmed: a hello still resends it, an event or a pick's reply does not.
        resendable = await link_service.undelivered_grants(session, [mine])

        link_service.apply_ack(seq, [mine])
        confirmed = await link_service.undispatched_grants(session, [mine])

        assert [(grant.actor, grant.skill.id) for grant in before] == [(mine, "skill:tide-step")]
        assert dispatched == []
        assert [(grant.actor, grant.skill.id) for grant in resendable] == [(mine, "skill:tide-step")]
        assert confirmed == []

    async def test_a_mined_trigger_comes_back_with_its_document(
        self,
        session: AsyncSession,
        actor: str,
        grant_skill: GrantSkillFactory,
        mined_motif_row: MinedMotifRowFactory,
    ) -> None:
        """#781: the grant carries the stored document of its ``mined:`` trigger, compiled, for the link to send."""
        await mined_motif_row(actor, mined_motif_document())
        await grant_skill(actor, id="skill:guard", motif_id=MINED_MOTIF_ID)

        (grant,) = await link_service.undelivered_grants(session, [actor])

        assert grant.skill.trigger == MINED_MOTIF_ID
        assert grant.motif is not None
        assert motif_document(grant.motif) == mined_motif_document()

    async def test_a_shipped_trigger_comes_back_with_no_document(
        self, session: AsyncSession, actor: str, grant_skill: GrantSkillFactory
    ) -> None:
        await grant_skill(actor, id="skill:tide-step", motif_id=CROWD)

        (grant,) = await link_service.undispatched_grants(session, [actor])

        assert grant == link_service.OwedGrant(actor, grant.skill)
        assert grant.motif is None

    async def test_the_outbound_seq_is_monotonic_across_the_process(self) -> None:
        first = link_service.next_seq()
        second = link_service.next_seq()

        assert second == first + 1
        assert first >= 1


class TestReplayIdempotency:
    async def test_a_replayed_batch_does_not_double_apply_motif_state(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, banked: list[MotifCrossing]
    ) -> None:
        """The link buffer guarantees at-least-once delivery: a lost ack + reconnect
        replays the identical batch (same event ids). The motif tracker and window
        must see that as a no-op the second time, the same way credit already does.
        """
        events = _crossing_run(actor)
        await link_service.ingest_events(session, events)
        assert len(banked) == 1
        state_after_first = crowd_engine._tracker.get(actor, CROWD)

        await link_service.ingest_events(session, events)

        assert len(banked) == 1
        assert crowd_engine._tracker.get(actor, CROWD) == state_after_first

    async def test_a_within_batch_duplicate_event_id_does_not_double_apply_motif_state(
        self,
        session: AsyncSession,
        crowd_engine: MotifEngine,
        actor_factory: Callable[[], str],
        banked: list[MotifCrossing],
    ) -> None:
        """``credit_service.ingest`` already collapses two ``Event`` objects that
        share an id within one call to a single ``ProficiencyDelta``. The dedup
        filter downstream of it has to match that same collapse -- by consumed
        count, not by set membership -- or a within-batch duplicate id slips
        both copies past the filter and folds the duplicate into the motif
        engine a second time.
        """
        clean_actor, duped_actor = actor_factory(), actor_factory()
        clean_events = _crossing_run(clean_actor)
        duped_events = _crossing_run(duped_actor)

        await link_service.ingest_events(session, clean_events)
        await link_service.ingest_events(session, [*duped_events, duped_events[0]])

        assert len(banked) == 2
        assert crowd_engine._tracker.get(duped_actor, CROWD) == crowd_engine._tracker.get(clean_actor, CROWD)


class TestGrantsSessionHygiene:
    async def test_ingest_events_does_not_leave_the_session_idle_in_transaction(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        assert crowd_engine is not None
        monkeypatch.setattr(invention_service, "enqueue", _no_enqueue)

        await link_service.ingest_events(session, _crossing_run(actor)[:1])

        assert _in_transaction(session) is False

    async def test_undelivered_grants_does_not_leave_the_session_idle_in_transaction(
        self, session: AsyncSession
    ) -> None:
        """Regression for the ``hello`` path: a hello that names no actors used to
        short-circuit ``_grants`` before it reached its commit, leaving whatever the
        connection's session had already opened idle in a transaction for the rest of
        the connection's life. The commit is unconditional, so even an empty actor set
        closes it.
        """
        await session.execute(select(func.count()).select_from(GrantedSkill))
        assert _in_transaction(session) is True

        await link_service.undelivered_grants(session, [])

        assert _in_transaction(session) is False


class TestMeditationSessionHygiene:
    """A meditation commits and leaves nothing idle in a transaction (RFC 0006 A1).

    The link session is connection-lived, so a path that wrote without
    committing would hold a Postgres transaction open for as long as the player
    stayed connected.
    """

    @pytest.mark.asyncio
    async def test_crediting_a_meditation_leaves_no_open_transaction(
        self, session: AsyncSession, actor_factory: Callable[[], str]
    ) -> None:
        await credit_service.credit_meditation(
            session,
            MeditatePayload(actor=actor_factory(), floor=1, t_ms=0, exhaustion_cleared=10.0, exhaustion_residue=0.0),
        )

        assert _in_transaction(session) is False


class TestMiningIsScheduledFromIngest:
    """C3: ingest is where an actor's window is offered to the miner.

    ``ingest_events`` already computes the actors a batch touched and holds the
    engine that owns their windows, so nothing new has to be plumbed through --
    which is exactly why the scheduling call belongs here and not in a stream of
    its own.
    """

    async def test_it_offers_each_touched_actors_window_to_the_miner(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """The engine's window, not the batch.

        Mining asks what an actor *keeps* doing, which is a question about the
        accumulated window the engine holds -- the widest loaded motif's turns,
        plus a player's newest own events up to the mining floor
        (``MINING_WINDOW_EVENTS``, #773) -- and not about the events that
        happened to arrive in this frame. A player's persisted window therefore
        holds all of its own events here, up to that floor.
        """
        offered: list[tuple[str, list[str]]] = []

        async def record(_session: AsyncSession, owner: str, events: Sequence[Event]) -> None:
            offered.append((owner, [event.id for event in events]))

        monkeypatch.setattr(mining_service, "maybe_schedule", record)

        await link_service.ingest_events(session, _crossing_run(actor))

        assert [owner for owner, _ in offered] == [actor]
        assert offered[0][1] == [event.id for event in crowd_engine.actor_windows([actor])[actor]]

    async def test_a_miner_failure_does_not_cost_the_batch_its_grants(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Mining is opportunistic; ingest is not. A miner that raises must not fail the frame."""

        async def explode(_session: AsyncSession, _owner: str, _events: Sequence[Event]) -> None:
            msg = "the miner fell over"
            raise RuntimeError(msg)

        monkeypatch.setattr(mining_service, "maybe_schedule", explode)

        assert await link_service.ingest_events(session, _crossing_run(actor)) == []


class TestAddMinedMotif:
    def test_it_reaches_the_engine_the_lifespan_configured(self, crowd_engine: MotifEngine) -> None:
        compiled = compile_motif(MINED_DOC)

        link_service.add_mined_motif(compiled)

        assert str(MINED_DOC["id"]) in {compiled.motif.id for compiled in crowd_engine._motifs}

    def test_it_does_not_disturb_the_motifs_already_loaded(self, crowd_engine: MotifEngine) -> None:
        before = {compiled.motif.id for compiled in crowd_engine._motifs}

        link_service.add_mined_motif(compile_motif(MINED_DOC))

        assert before <= {compiled.motif.id for compiled in crowd_engine._motifs}
