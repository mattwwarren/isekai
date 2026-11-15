"""The bravest's banked rite (RFC 0017 A5): the marker, the recipient rule and the pure row predicates.

Pure: every row is an unsaved ``InventionJob``, so no database is touched (``tests/unit/conftest``).
"""

from __future__ import annotations

import re
from uuid import uuid4

import pytest

from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.services import rite_bank_service
from isekai_oracle.services.crossing_bank_service import BankedMotif
from isekai_oracle.services.rite_bank_service import BANK_PREFIX, RiteCard
from isekai_oracle.tests.helpers.invention_actors import OFFER_ADMITTED_ACTORS, OFFER_REFUSED_ACTORS

ACTOR = "player:1"
BRAVEST = "event:5:0"


def _job(
    status: JobStatus = JobStatus.OFFERED,
    *,
    motif_id: str = "dodge_then_strike",
    offer_id: str | None = "offer:1",
    teacher: str | None = None,
    parents: tuple[str, ...] = (),
) -> InventionJob:
    return InventionJob(
        id=uuid4(),
        actor=ACTOR,
        motif_id=motif_id,
        offer_id=offer_id,
        status=status,
        teacher_persona_id=teacher,
        parent_skill_id=parents[0] if parents else None,
        second_parent_skill_id=parents[1] if len(parents) > 1 else None,
    )


def _scored(motif_id: str, score: float, status: JobStatus = JobStatus.OFFERED) -> InventionJob:
    """A new-skill card whose stored crossing carries ``score``, as an offer's bank row writes it."""
    job = _job(status, motif_id=motif_id)
    job.crossing_json = {"score": score}
    return job


def _rite(status: JobStatus = JobStatus.OFFERED, *, motif_id: str = "dodge_then_strike") -> InventionJob:
    return _job(status, motif_id=motif_id, offer_id=rite_bank_service.bank_offer_id(), teacher=BRAVEST)


class TestTheMarker:
    def test_a_marker_is_the_prefix_and_an_unguessable_hex_suffix(self) -> None:
        first, second = rite_bank_service.bank_offer_id(), rite_bank_service.bank_offer_id()
        assert first.startswith(BANK_PREFIX)
        assert re.fullmatch(r"[0-9a-f]{32}", first.removeprefix(BANK_PREFIX))
        assert first != second


class TestWhoBanks:
    @pytest.mark.parametrize("actor", OFFER_ADMITTED_ACTORS)
    def test_an_actor_that_can_ask_for_an_offer_banks(self, actor: str) -> None:
        marker = rite_bank_service.bank_id_for(actor)
        assert marker is not None
        assert marker.startswith(BANK_PREFIX)

    @pytest.mark.parametrize(("kind", "actor"), OFFER_REFUSED_ACTORS)
    def test_an_actor_that_can_never_ask_keeps_the_grant_on_the_spot(self, kind: str, actor: str) -> None:
        assert kind
        assert rite_bank_service.bank_id_for(actor) is None

    @pytest.mark.parametrize("actor", ["enemy:boss", "player:", ""])
    def test_the_boss_an_empty_peer_and_an_empty_id_do_not_bank(self, actor: str) -> None:
        assert rite_bank_service.bank_id_for(actor) is None


class TestWhatIsARite:
    def test_a_taught_parentless_row_under_an_offer_id_is_a_rite(self) -> None:
        assert rite_bank_service.is_rite(_rite())

    def test_a_persona_taught_row_an_upgrade_and_a_plain_candidate_are_not(self) -> None:
        assert not rite_bank_service.is_rite(_job(offer_id=None, teacher="persona:3:0"))
        assert not rite_bank_service.is_rite(_job(parents=("skill:a",)))
        assert not rite_bank_service.is_rite(_job(teacher=BRAVEST, parents=("skill:a",)))
        assert not rite_bank_service.is_rite(_job())

    def test_carries_rite_sees_a_rite_in_any_status(self) -> None:
        assert rite_bank_service.carries_rite([_job(), _rite(JobStatus.REJECTED)])
        assert not rite_bank_service.carries_rite([_job(), _job(parents=("skill:a",))])

    def test_rite_ids_names_only_unfinished_rites(self) -> None:
        queued, running, offered = _rite(JobStatus.QUEUED), _rite(JobStatus.RUNNING), _rite()
        plain = _job(JobStatus.RUNNING)
        assert rite_bank_service.rite_ids([queued, running, offered, plain]) == {queued.id, running.id}

    def test_without_rites_keeps_every_other_row_in_order(self) -> None:
        first, rite, last = _job(), _rite(), _job(JobStatus.RUNNING)
        assert rite_bank_service.without_rites([first, rite, last]) == [first.id, last.id]

    def test_excluding_drops_the_rite_motif_from_bank_news(self) -> None:
        banked = [
            BankedMotif(motif_id="dodge_then_strike", score=9.0, difficulty_tier=1, event_ids=()),
            BankedMotif(motif_id="sneak_observe", score=8.0, difficulty_tier=1, event_ids=()),
        ]
        rites = [RiteCard(job_id=uuid4(), motif_id="dodge_then_strike")]
        assert rite_bank_service.excluding(banked, rites) == [banked[1]]
        assert rite_bank_service.excluding(banked, []) == banked


class TestDeliverableCards:
    def test_deliverable_keeps_only_the_retirable_statuses(self) -> None:
        kept = [_job(JobStatus.QUEUED), _job(JobStatus.RUNNING), _job(JobStatus.OFFERED)]
        dropped = [
            _job(status) for status in (JobStatus.REJECTED, JobStatus.FAILED, JobStatus.DECLINED, JobStatus.GRANTED)
        ]
        assert rite_bank_service.deliverable([*kept, *dropped]) == kept

    def test_same_motif_names_only_deliverable_new_skill_cards_of_that_motif(self) -> None:
        news = _job(motif_id="dodge_then_strike")
        upgrade = _job(motif_id="dodge_then_strike", parents=("skill:a",))
        rejected = _job(JobStatus.REJECTED, motif_id="dodge_then_strike")
        other = _job(motif_id="sneak_observe")
        rows = [news, upgrade, rejected, other]
        assert rite_bank_service.same_motif(rows, "dodge_then_strike") == [news.id]


class TestUndelivered:
    def test_a_queued_or_running_rite_is_undelivered_with_no_flight(self) -> None:
        queued, running = _rite(JobStatus.QUEUED), _rite(JobStatus.RUNNING)
        assert rite_bank_service.undelivered([queued, running], ()) == [queued.id, running.id]

    def test_an_offered_rite_is_undelivered_only_while_its_flight_lists_it(self) -> None:
        offered = _rite()
        assert rite_bank_service.undelivered([offered], (offered.id,)) == [offered.id]
        assert rite_bank_service.undelivered([offered], ()) == []

    def test_a_plain_running_row_and_a_rejected_rite_are_never_returned(self) -> None:
        plain, rejected = _job(JobStatus.RUNNING), _rite(JobStatus.REJECTED)
        assert rite_bank_service.undelivered([plain, rejected], (plain.id, rejected.id)) == []


class TestLowestRanked:
    def test_the_lowest_score_loses(self) -> None:
        nine = _scored("a", 9.0)
        seven = _scored("b", 7.0)
        five = _scored("c", 5.0)
        assert rite_bank_service.lowest_ranked([nine, five, seven], [], 1) == [five.id]

    def test_a_score_tie_loses_to_the_greater_motif_id(self) -> None:
        first = _scored("alpha", 5.0)
        second = _scored("beta", 5.0)
        assert rite_bank_service.lowest_ranked([second, first], [], 1) == [second.id]

    def test_a_new_skill_card_goes_before_any_upgrade(self) -> None:
        upgrade = _job(motif_id="a", parents=("skill:a",))
        news = _scored("b", 9.0)
        assert rite_bank_service.lowest_ranked([upgrade, news], [("skill:a", None)], 1) == [news.id]

    def test_among_upgrades_the_last_in_rotation_and_then_an_unlisted_one_lose(self) -> None:
        first = _job(parents=("skill:a",))
        last = _job(parents=("skill:b",))
        unlisted = _job(parents=("skill:z",))
        order = [("skill:a", None), ("skill:b", None)]
        assert rite_bank_service.lowest_ranked([first, last], order, 1) == [last.id]
        assert rite_bank_service.lowest_ranked([first, last, unlisted], order, 2) == [unlisted.id, last.id]

    def test_the_final_tie_break_is_deterministic(self) -> None:
        low = _job(motif_id="m", parents=("skill:a",))
        high = _job(motif_id="m", parents=("skill:b",))
        assert rite_bank_service.lowest_ranked([low, high], [], 1) == [high.id]
        assert rite_bank_service.lowest_ranked([high, low], [], 1) == [high.id]

    def test_count_past_the_rows_takes_every_row_and_zero_takes_none(self) -> None:
        rows = [_scored("a", 2.0), _scored("b", 1.0)]
        assert rite_bank_service.lowest_ranked(rows, [], 5) == [rows[1].id, rows[0].id]
        assert rite_bank_service.lowest_ranked(rows, [], 0) == []

    def test_a_negative_count_takes_none(self) -> None:
        """``top_up`` passes ``free`` straight through, negative for an offer short of three cards."""
        rows = [_scored("a", 2.0), _scored("b", 1.0), _scored("c", 0.5)]
        assert rite_bank_service.lowest_ranked(rows, [], -1) == []

    def test_a_terminal_row_is_never_returned_even_with_the_worst_score(self) -> None:
        rejected = _scored("a", 0.0, JobStatus.REJECTED)
        failed = _scored("b", 0.0, JobStatus.FAILED)
        kept = _scored("c", 9.0)
        assert rite_bank_service.lowest_ranked([rejected, failed, kept], [], 3) == [kept.id]

    def test_a_row_with_no_stored_score_ranks_as_zero(self) -> None:
        unscored = _job(motif_id="a")
        scored = _scored("b", 0.5)
        assert rite_bank_service.lowest_ranked([scored, unscored], [], 1) == [unscored.id]
