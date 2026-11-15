"""The bravest's banked rite (RFC 0017 A5): the marker, the recipient rule, the row predicates and ``compose``.

Pure: every row is an unsaved ``InventionJob``, so no database is touched (``tests/unit/conftest``).
"""

from __future__ import annotations

import re
from uuid import uuid4

import pytest

from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.services import rite_bank_service
from isekai_oracle.services.crossing_bank_service import BankedMotif
from isekai_oracle.services.rite_bank_service import BANK_PREFIX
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
    def test_a_taught_parentless_row_under_a_marker_is_a_rite(self) -> None:
        assert rite_bank_service.is_rite(_rite())

    def test_a_persona_taught_row_an_upgrade_and_a_plain_candidate_are_not(self) -> None:
        assert not rite_bank_service.is_rite(_job(offer_id=None, teacher="persona:3:0"))
        assert not rite_bank_service.is_rite(_job(parents=("skill:a",)))
        assert not rite_bank_service.is_rite(_job(teacher=BRAVEST, parents=("skill:a",)))
        assert not rite_bank_service.is_rite(_job())

    def test_a_client_offer_id_with_the_bank_prefix_and_no_teacher_is_not_a_rite(self) -> None:
        assert not rite_bank_service.is_rite(_job(offer_id=f"{BANK_PREFIX}client"))

    def test_excluding_drops_the_rite_motif_from_bank_news(self) -> None:
        banked = [
            BankedMotif(motif_id="dodge_then_strike", score=9.0, difficulty_tier=1, event_ids=()),
            BankedMotif(motif_id="sneak_observe", score=8.0, difficulty_tier=1, event_ids=()),
        ]
        assert rite_bank_service.excluding(banked, "dodge_then_strike") == [banked[1]]
        assert rite_bank_service.excluding(banked, None) == banked

    def test_same_motif_names_only_offered_new_skill_cards_of_that_motif(self) -> None:
        news = _job(motif_id="dodge_then_strike")
        upgrade = _job(motif_id="dodge_then_strike", parents=("skill:a",))
        running = _job(JobStatus.RUNNING, motif_id="dodge_then_strike")
        other = _job(motif_id="sneak_observe")
        rite = _rite()
        rows = [news, upgrade, running, other, rite]
        assert rite_bank_service.same_motif(rows, "dodge_then_strike") == [news.id]


class TestCompose:
    def test_no_rite_leaves_the_offered_rows_unchanged(self) -> None:
        rows = [_scored("a", 3.0), _scored("b", 2.0), _scored("c", 1.0)]
        framed = rite_bank_service.compose(rows, None, [])
        assert framed == rite_bank_service.Frame(own=rows, rite=None, dropped=[])

    def test_a_rite_not_offered_yet_is_not_shown_and_drops_nothing(self) -> None:
        rows = [_scored("a", 3.0), _scored("b", 2.0), _scored("c", 1.0)]
        framed = rite_bank_service.compose(rows, _rite(JobStatus.RUNNING), [])
        assert framed.rite is None
        assert framed.own == rows
        assert framed.dropped == []

    def test_a_full_offer_leaves_out_its_lowest_ranked_new_skill_card(self) -> None:
        rows = [_scored("a", 3.0), _scored("b", 2.0), _scored("c", 1.0)]
        rite = _rite()
        framed = rite_bank_service.compose(rows, rite, [])
        assert framed.rite is rite
        assert framed.own == rows[:2]
        assert framed.dropped == [rows[2].id]
        assert len(framed.own) + 1 == 3

    def test_the_rites_same_motif_card_is_left_out_first(self) -> None:
        dupe = _scored("dodge_then_strike", 9.0)
        rows = [dupe, _scored("b", 2.0), _scored("c", 1.0)]
        framed = rite_bank_service.compose(rows, _rite(), [])
        assert framed.dropped == [dupe.id]
        assert framed.own == rows[1:]

    def test_an_all_upgrade_offer_leaves_out_the_last_in_rotation(self) -> None:
        first, second, last = (_job(parents=(f"skill:{key}",)) for key in "abc")
        order = [("skill:a", None), ("skill:b", None), ("skill:c", None)]
        framed = rite_bank_service.compose([first, second, last], _rite(), order)
        assert framed.dropped == [last.id]

    def test_a_mixed_offer_leaves_out_the_new_skill_card_and_keeps_the_upgrades(self) -> None:
        upgrades = [_job(parents=("skill:a",)), _job(parents=("skill:b",))]
        news = _scored("n", 9.0)
        framed = rite_bank_service.compose([*upgrades, news], _rite(), [])
        assert framed.dropped == [news.id]
        assert framed.own == upgrades

    def test_fewer_than_three_cards_drop_nothing(self) -> None:
        rows = [_scored("a", 3.0), _scored("b", 2.0)]
        framed = rite_bank_service.compose(rows, _rite(), [])
        assert framed.own == rows
        assert framed.dropped == []
        assert framed.rite is not None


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
        """``compose`` passes its overflow straight through, negative for an offer short of three cards."""
        rows = [_scored("a", 2.0), _scored("b", 1.0), _scored("c", 0.5)]
        assert rite_bank_service.lowest_ranked(rows, [], -1) == []

    def test_a_row_with_no_stored_score_ranks_as_zero(self) -> None:
        unscored = _job(motif_id="a")
        scored = _scored("b", 0.5)
        assert rite_bank_service.lowest_ranked([scored, unscored], [], 1) == [unscored.id]
