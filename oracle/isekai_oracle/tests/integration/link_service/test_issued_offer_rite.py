"""The process-local record of which rite an offer's frame showed (RFC 0017 A5, ``link_service.issued_rites``).

No database: the record is in memory, a sibling of the issued entries. ``link_service.reset()`` runs
before each test (the integration conftest's autouse fixture).
"""

from __future__ import annotations

import logging
from uuid import uuid4

from isekai_oracle.services import link_service
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text

ACTOR = "player:1"
OTHER = "player:2"


def _rite(skill_id: str = "skill:rite") -> link_service.ShownRite:
    return link_service.ShownRite(job_id=uuid4(), skill_id=skill_id)


def _mark(offer_id: str, actor: str = ACTOR) -> None:
    link_service.mark_offer_ready(offer_id, [], actor=actor, exhausted=False)


class TestTheRecord:
    def test_a_recorded_rite_is_read_back_with_its_actor(self) -> None:
        rite = _rite()
        _mark("offer:1")
        link_service.record_issued_rite("offer:1", ACTOR, rite)
        assert link_service.issued_rite("offer:1") == link_service.IssuedRite(
            actor=ACTOR, job_id=rite.job_id, skill_id=rite.skill_id
        )

    def test_a_re_mark_replaces_the_record(self) -> None:
        first, second = _rite("skill:first"), _rite("skill:second")
        _mark("offer:1")
        link_service.record_issued_rite("offer:1", ACTOR, first)
        link_service.record_issued_rite("offer:1", ACTOR, second)
        issued = link_service.issued_rite("offer:1")
        assert issued is not None
        assert issued.job_id == second.job_id

    def test_a_frame_without_the_rite_clears_the_record(self) -> None:
        _mark("offer:1")
        link_service.record_issued_rite("offer:1", ACTOR, _rite())
        link_service.record_issued_rite("offer:1", ACTOR, None)
        assert link_service.issued_rite("offer:1") is None

    def test_an_offer_held_by_another_actor_records_nothing(self) -> None:
        _mark("offer:1", OTHER)
        link_service.record_issued_rite("offer:1", ACTOR, _rite())
        assert link_service.issued_rite("offer:1") is None

    def test_another_actors_call_on_a_held_offer_leaves_the_owners_record(self) -> None:
        rite = _rite()
        _mark("offer:1")
        link_service.record_issued_rite("offer:1", ACTOR, rite)
        link_service.record_issued_rite("offer:1", OTHER, _rite("skill:other"))
        link_service.record_issued_rite("offer:1", OTHER, None)
        assert link_service.issued_rite("offer:1") == link_service.IssuedRite(
            actor=ACTOR, job_id=rite.job_id, skill_id=rite.skill_id
        )

    def test_discard_forgets_the_record(self) -> None:
        _mark("offer:1")
        link_service.record_issued_rite("offer:1", ACTOR, _rite())
        link_service.discard_issued_rite("offer:1")
        assert link_service.issued_rite("offer:1") is None

    def test_reset_clears_every_record(self) -> None:
        _mark("offer:1")
        link_service.record_issued_rite("offer:1", ACTOR, _rite())
        link_service.reset()
        assert link_service.issued_rite("offer:1") is None

    def test_reading_the_record_consumes_nothing(self) -> None:
        _mark("offer:1")
        link_service.record_issued_rite("offer:1", ACTOR, _rite())
        link_service.take_ready_offers([ACTOR])
        assert link_service.issued_rite("offer:1") is not None
        assert link_service.issued_rite("offer:1") is not None


class TestTheBound:
    def test_over_the_bound_the_oldest_record_is_dropped_and_logged(self) -> None:
        with capture_logs(link_service.LOGGER, logging.WARNING) as records:
            for index in range(link_service.MAX_ISSUED_OFFERS + 1):
                link_service.record_issued_rite(f"offer:{index}", ACTOR, _rite())
        assert link_service.issued_rite("offer:0") is None
        assert link_service.issued_rite(f"offer:{link_service.MAX_ISSUED_OFFERS}") is not None
        (dropped,) = logged_named(records, "link_offer_rite_dropped")
        assert (logged_text(dropped, "offer_id"), logged_text(dropped, "reason")) == ("offer:0", "capacity")

    def test_a_pending_offer_evicted_over_capacity_takes_its_record(self) -> None:
        _mark("offer:first")
        link_service.record_issued_rite("offer:first", ACTOR, _rite())
        for index in range(link_service.MAX_PENDING_OFFERS):
            _mark(f"offer:{index}")
        assert link_service.issued_rite("offer:first") is None
