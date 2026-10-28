"""The link service's due-sets: actor growth (#185), actor skills (#784) and owned ready offers
(#613), and the growth an ingest marks due.

Integration rather than unit because every step is a write:
``tests/unit/conftest`` refuses a database session.
"""

from __future__ import annotations

import logging

import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.contract.event import Event
from isekai_oracle.models.verb_proficiency import ProficiencyDelta
from isekai_oracle.motifs.engine import MotifEngine
from isekai_oracle.services import credit_service, link_service
from isekai_oracle.tests.helpers.effects import make_skill
from isekai_oracle.tests.helpers.invention_actors import OFFER_REFUSED_ACTORS
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text
from isekai_oracle.tests.integration.link_service.conftest import _crossing_run


class TestActorGrowthDueSet:
    """The in-session half of vitals delivery (#185), mirroring the floor-refresh trio."""

    def test_marking_an_actor_makes_it_due(self) -> None:
        link_service.mark_actor_growth_due("player:1")

        assert link_service.actor_growth_due() == ["player:1"]

    def test_reading_does_not_clear(self) -> None:
        link_service.mark_actor_growth_due("player:1")

        assert link_service.actor_growth_due() == ["player:1"]
        assert link_service.actor_growth_due() == ["player:1"]

    def test_taking_clears(self) -> None:
        link_service.mark_actor_growth_due("player:2")
        link_service.mark_actor_growth_due("player:1")

        assert link_service.take_actor_growth() == ["player:1", "player:2"]
        assert link_service.take_actor_growth() == []

    def test_marking_the_same_actor_twice_owes_one_frame(self) -> None:
        link_service.mark_actor_growth_due("player:1")
        link_service.mark_actor_growth_due("player:1")

        assert link_service.take_actor_growth() == ["player:1"]

    def test_reset_clears_it_alongside_the_other_three(self) -> None:
        link_service.mark_actor_growth_due("player:1")
        link_service.mark_refresh_due(3)

        link_service.reset()

        assert link_service.take_actor_growth() == []
        assert link_service.take_refreshes() == []


class TestActorSkillsDueSet:
    """The skills push's due-set (#784), cloned from the taunt trio: scoped by actor when taken."""

    def test_marking_an_actor_makes_it_due(self) -> None:
        link_service.mark_actor_skills_due("player:1")

        assert link_service.actor_skills_due() == ["player:1"]

    def test_reading_does_not_clear(self) -> None:
        link_service.mark_actor_skills_due("player:1")

        assert link_service.actor_skills_due() == ["player:1"]
        assert link_service.actor_skills_due() == ["player:1"]

    def test_taking_clears(self) -> None:
        link_service.mark_actor_skills_due("player:2")
        link_service.mark_actor_skills_due("player:1")

        assert link_service.take_actor_skills_due() == ["player:1", "player:2"]
        assert link_service.take_actor_skills_due() == []

    def test_taking_is_scoped_to_the_actors_named_and_leaves_the_rest_pending(self) -> None:
        link_service.mark_actor_skills_due("player:1")
        link_service.mark_actor_skills_due("player:2")

        assert link_service.take_actor_skills_due(["player:2", "player:3"]) == ["player:2"]
        assert link_service.actor_skills_due() == ["player:1"]

    def test_marking_the_same_actor_twice_owes_one_frame(self) -> None:
        link_service.mark_actor_skills_due("player:1")
        link_service.mark_actor_skills_due("player:1")

        assert link_service.take_actor_skills_due() == ["player:1"]

    def test_reset_clears_it(self) -> None:
        link_service.mark_actor_skills_due("player:1")

        link_service.reset()

        assert link_service.actor_skills_due() == []


class TestReadyOffersAreOwned:
    """A ready level-up offer belongs to the actor that requested it (#613).

    The queue used to be one global list that any connection's drain emptied, so
    a second socket could carry (and lose) an offer a first socket's game was
    waiting for. A drain now names the actors its socket hosts, as the taunt
    drain does, and an offer nobody has claimed waits for its owner.
    """

    def test_a_drain_claims_only_the_offers_of_the_actors_it_names(self) -> None:
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)
        link_service.mark_offer_ready("offer:b:1", [], actor="player:b", exhausted=True)

        first = link_service.take_ready_offers(["player:a"])
        second = link_service.take_ready_offers(["player:b"])

        assert [ready.offer_id for ready in first] == ["offer:a:1"]
        assert [ready.offer_id for ready in second] == ["offer:b:1"]

    def test_an_offer_for_an_actor_nobody_named_is_held_for_its_owner(self) -> None:
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)

        assert link_service.take_ready_offers(["player:b"]) == []
        assert link_service.take_ready_offers([]) == []
        owned = link_service.take_ready_offers(["player:a"])

        assert [(ready.offer_id, ready.actor) for ready in owned] == [("offer:a:1", "player:a")]

    def test_a_claimed_offer_is_claimed_once(self) -> None:
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)

        assert len(link_service.take_ready_offers(["player:a"])) == 1
        assert link_service.take_ready_offers(["player:a"]) == []

    def test_marking_an_offer_again_replaces_it_rather_than_duplicating_it(self) -> None:
        """A replayed ``offer_request`` re-collects the same id and marks it a second time."""
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)
        link_service.mark_offer_ready(
            "offer:a:1", [make_skill(None, id="skill:later")], actor="player:a", exhausted=False
        )

        (ready,) = link_service.take_ready_offers(["player:a"])

        assert [skill.id for skill in ready.candidates] == ["skill:later"]
        assert ready.exhausted is False

    def test_a_drain_hands_over_an_actors_offers_oldest_first(self) -> None:
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)
        link_service.mark_offer_ready("offer:b:1", [], actor="player:b", exhausted=True)
        link_service.mark_offer_ready("offer:a:2", [], actor="player:a", exhausted=True)

        ready = link_service.take_ready_offers(["player:a", "player:b"])

        assert [offer.offer_id for offer in ready] == ["offer:a:1", "offer:b:1", "offer:a:2"]

    def test_the_held_queue_is_bounded_and_drops_the_oldest_loudly(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(link_service, "MAX_PENDING_OFFERS", 2)

        with capture_logs(link_service.LOGGER, logging.WARNING) as records:
            link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)
            link_service.mark_offer_ready("offer:b:1", [], actor="player:b", exhausted=True)
            link_service.mark_offer_ready("offer:c:1", [], actor="player:c", exhausted=True)

        ready = link_service.take_ready_offers(["player:a", "player:b", "player:c"])
        assert [offer.offer_id for offer in ready] == ["offer:b:1", "offer:c:1"]
        (dropped,) = logged_named(records, "link_offer_dropped")
        assert dropped.levelno == logging.WARNING
        assert logged_text(dropped, "reason") == "capacity"
        assert logged_text(dropped, "offer_id") == "offer:a:1"
        assert logged_text(dropped, "actor") == "player:a"

    def test_reset_empties_the_queue(self) -> None:
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)

        link_service.reset()

        assert link_service.take_ready_offers(["player:a"]) == []


class TestAHeldOfferIsNotReplacedByAnotherActor:
    """An ``offer_id`` held by one actor is not overwritten by another's mark (#883).

    The game routes an ``offer`` frame by ``offer_id`` alone, so a frame stored
    under a held id would reach the owner's menu. A different actor's mark is
    skipped, and logged once per sender kind; the same actor's re-mark still
    replaces (#879). A taken offer is no longer held.
    """

    SKIPPED = "link_offer_skipped_held"

    def test_a_second_actor_marking_a_held_id_changes_nothing(self) -> None:
        skill = make_skill(None, id="skill:held")
        link_service.mark_offer_ready("offer:x", [skill], actor="player:a", exhausted=False)
        link_service.mark_offer_ready("offer:y", [], actor="player:b", exhausted=True)

        link_service.mark_offer_ready("offer:x", [], actor="enemy:room:1:0:0", exhausted=True)

        assert link_service.take_ready_offers(["enemy:room:1:0:0"]) == []
        ready = link_service.take_ready_offers(["player:a", "player:b"])
        assert [offer.offer_id for offer in ready] == ["offer:x", "offer:y"]
        held = ready[0]
        assert held.actor == "player:a"
        assert [candidate.id for candidate in held.candidates] == ["skill:held"]
        assert held.exhausted is False

    @pytest.mark.parametrize(("kind", "sender"), OFFER_REFUSED_ACTORS)
    def test_the_skip_is_logged_with_the_senders_kind_and_the_holder(self, kind: str, sender: str) -> None:
        link_service.mark_offer_ready("offer:x", [], actor="player:a", exhausted=False)

        with capture_logs(link_service.LOGGER, logging.WARNING) as records:
            link_service.mark_offer_ready("offer:x", [], actor=sender, exhausted=True)

        (skipped,) = logged_named(records, self.SKIPPED)
        assert skipped.levelno == logging.WARNING
        assert logged_text(skipped, "actor_kind") == kind
        assert logged_text(skipped, "actor") == sender
        assert logged_text(skipped, "held_actor") == "player:a"
        assert logged_text(skipped, "offer_id") == "offer:x"
        assert logged_text(skipped, "reason") == "held_by_other_actor"

    def test_a_different_player_reusing_a_held_id_is_skipped_as_a_player(self) -> None:
        link_service.mark_offer_ready("offer:x", [], actor="player:a", exhausted=False)

        with capture_logs(link_service.LOGGER, logging.WARNING) as records:
            link_service.mark_offer_ready("offer:x", [], actor="player:b", exhausted=True)

        (skipped,) = logged_named(records, self.SKIPPED)
        assert logged_text(skipped, "actor_kind") == "player"
        assert logged_text(skipped, "held_actor") == "player:a"
        assert link_service.take_ready_offers(["player:b"]) == []
        (ready,) = link_service.take_ready_offers(["player:a"])
        assert ready.exhausted is False

    def test_the_same_actor_marking_again_still_replaces_and_goes_to_the_back(self) -> None:
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)
        link_service.mark_offer_ready("offer:b:1", [], actor="player:b", exhausted=True)

        with capture_logs(link_service.LOGGER, logging.WARNING) as records:
            link_service.mark_offer_ready(
                "offer:a:1", [make_skill(None, id="skill:later")], actor="player:a", exhausted=False
            )

        ready = link_service.take_ready_offers(["player:a", "player:b"])
        assert [offer.offer_id for offer in ready] == ["offer:b:1", "offer:a:1"]
        assert [skill.id for skill in ready[1].candidates] == ["skill:later"]
        assert ready[1].exhausted is False
        assert logged_named(records, self.SKIPPED) == []

    def test_a_taken_id_is_free_for_another_actor(self) -> None:
        link_service.mark_offer_ready("offer:x", [], actor="player:a", exhausted=False)
        link_service.take_ready_offers(["player:a"])

        with capture_logs(link_service.LOGGER, logging.WARNING) as records:
            link_service.mark_offer_ready("offer:x", [], actor="enemy:room:1:0:0", exhausted=True)

        assert logged_named(records, self.SKIPPED) == []
        (ready,) = link_service.take_ready_offers(["enemy:room:1:0:0"])
        assert (ready.offer_id, ready.exhausted) == ("offer:x", True)

    def test_it_logs_once_per_kind_and_a_reset_re_arms_it(self) -> None:
        link_service.mark_offer_ready("offer:x", [], actor="player:a", exhausted=False)

        with capture_logs(link_service.LOGGER, logging.WARNING) as records:
            link_service.mark_offer_ready("offer:x", [], actor="enemy:room:1:0:0", exhausted=True)
            link_service.mark_offer_ready("offer:x", [], actor="enemy:room:2:0:0", exhausted=True)
            link_service.mark_offer_ready("offer:x", [], actor="enemy:boss", exhausted=True)
            link_service.mark_offer_ready("offer:x", [], actor="player:b", exhausted=True)
            link_service.mark_offer_ready("offer:x", [], actor="player:c", exhausted=True)

        skipped = logged_named(records, self.SKIPPED)
        assert [logged_text(record, "actor_kind") for record in skipped] == ["enemy", "boss", "player"]

        link_service.reset()
        link_service.mark_offer_ready("offer:x", [], actor="player:a", exhausted=False)
        with capture_logs(link_service.LOGGER, logging.WARNING) as after_reset:
            link_service.mark_offer_ready("offer:x", [], actor="enemy:room:1:0:0", exhausted=True)

        assert len(logged_named(after_reset, self.SKIPPED)) == 1

    def test_a_skipped_mark_evicts_nothing(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(link_service, "MAX_PENDING_OFFERS", 2)
        link_service.mark_offer_ready("offer:a:1", [], actor="player:a", exhausted=True)
        link_service.mark_offer_ready("offer:b:1", [], actor="player:b", exhausted=True)

        with capture_logs(link_service.LOGGER, logging.WARNING) as records:
            link_service.mark_offer_ready("offer:a:1", [], actor="enemy:room:1:0:0", exhausted=True)

        assert logged_named(records, "link_offer_dropped") == []
        ready = link_service.take_ready_offers(["player:a", "player:b"])
        assert [offer.offer_id for offer in ready] == ["offer:a:1", "offer:b:1"]
        assert [offer.actor for offer in ready] == ["player:a", "player:b"]


class TestIngestMarksActorGrowth:
    async def test_it_marks_exactly_the_actors_credit_named(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        """Driven by ``ingest``'s second return value, never by the verb deltas.

        Verb credit fires on every event; growth-since-last-frame does not.
        """
        real_credit = credit_service.ingest

        async def credit_naming_a_target(
            db: AsyncSession, events: list[Event]
        ) -> tuple[list[ProficiencyDelta], set[str]]:
            deltas, _credited = await real_credit(db, events)
            return deltas, {"npc:bystander"}

        monkeypatch.setattr(credit_service, "ingest", credit_naming_a_target)

        await link_service.ingest_events(session, _crossing_run(actor))

        assert link_service.take_actor_growth() == ["npc:bystander"]

    async def test_a_batch_that_credits_no_vitals_owes_no_growth_frame(
        self, session: AsyncSession, crowd_engine: MotifEngine, actor: str, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        real_credit = credit_service.ingest

        async def credit_naming_nobody(
            db: AsyncSession, events: list[Event]
        ) -> tuple[list[ProficiencyDelta], set[str]]:
            deltas, _credited = await real_credit(db, events)
            return deltas, set()

        monkeypatch.setattr(credit_service, "ingest", credit_naming_nobody)

        await link_service.ingest_events(session, _crossing_run(actor))

        assert link_service.take_actor_growth() == []
