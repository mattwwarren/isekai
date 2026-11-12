"""The record of entries issued on an offer, which an evolve pick must match (RFC 0015 A4).

``take_ready_offers`` clears an offer on read, so the record that binds a later
pick to what the oracle listed lives apart from ``pending_offers``: written when
the offer is marked ready, consumed whole by the first accepted pick.

No database: ``link_service``'s state is process-lifetime and the autouse
``quiet_refresh_state`` fixture resets it around every test.
"""

from __future__ import annotations

import logging

import pytest

from isekai_oracle.services import link_service
from isekai_oracle.tests.helpers.logs import capture_logs, logged_named, logged_text

ACTOR = "player:a"
OFFER = "offer:a:1"


def _mark(offer_id: str = OFFER, *, actor: str = ACTOR, entries: link_service.OfferEntries) -> None:
    link_service.mark_offer_ready(offer_id, [], actor=actor, exhausted=False, entries=entries)


def _held(offer_id: str = OFFER) -> link_service.IssuedEntries | None:
    return link_service._STATE.issued_entries.get(offer_id)


def _claim(offer_id: str = OFFER, *, actor: str = ACTOR, entry: str = "a") -> bool:
    return link_service.claim_issued_entry(offer_id, actor=actor, kind=link_service.EntryKind.EVOLVE, entry=entry)


class TestRecording:
    def test_an_offer_with_evolve_entries_is_recorded(self) -> None:
        _mark(entries=link_service.OfferEntries(evolve=("a", "b")))

        assert _held() == link_service.IssuedEntries(actor=ACTOR, entries=link_service.OfferEntries(evolve=("a", "b")))

    def test_an_offer_with_no_entries_records_nothing(self) -> None:
        _mark(entries=link_service.NO_OFFER_ENTRIES)

        assert _held() is None

    def test_re_marking_replaces_the_record(self) -> None:
        _mark(entries=link_service.OfferEntries(evolve=("a",)))
        _mark(entries=link_service.OfferEntries(evolve=("b",)))

        assert _claim(entry="a") is False
        assert _claim(entry="b") is True

    def test_re_marking_with_none_removes_the_record(self) -> None:
        _mark(entries=link_service.OfferEntries(evolve=("a",)))
        _mark(entries=link_service.NO_OFFER_ENTRIES)

        assert _held() is None

    def test_reset_clears_the_record(self) -> None:
        _mark(entries=link_service.OfferEntries(evolve=("a",)))

        link_service.reset()

        assert _held() is None


class TestClaiming:
    def test_a_listed_entry_is_claimed_once_and_only_once(self) -> None:
        _mark(entries=link_service.OfferEntries(evolve=("a", "b")))

        assert _claim(entry="a") is True
        assert _claim(entry="a") is False

    def test_the_whole_offer_is_consumed_by_one_claim(self) -> None:
        _mark(entries=link_service.OfferEntries(evolve=("a", "b")))

        assert _claim(entry="a") is True
        assert _claim(entry="b") is False

    def test_an_entry_never_issued_is_refused_and_leaves_the_record(self) -> None:
        _mark(entries=link_service.OfferEntries(evolve=("a",)))

        assert _claim(entry="never-listed") is False
        assert _claim(entry="a") is True

    def test_another_actors_claim_is_refused_and_leaves_the_record(self) -> None:
        _mark(entries=link_service.OfferEntries(evolve=("a",)))

        assert _claim(actor="player:b") is False
        assert _claim() is True

    def test_an_offer_never_marked_cannot_be_claimed(self) -> None:
        assert _claim(offer_id="offer:unknown") is False

    def test_taking_the_ready_offer_leaves_the_record(self) -> None:
        _mark(entries=link_service.OfferEntries(evolve=("a",)))

        assert [offer.offer_id for offer in link_service.take_ready_offers([ACTOR])] == [OFFER]

        assert _claim() is True

    def test_a_fuse_pair_is_claimed_in_the_issued_order_only(self) -> None:
        _mark(entries=link_service.OfferEntries(fuse=(("elder", "younger"),)))

        assert (
            link_service.claim_issued_entry(
                OFFER, actor=ACTOR, kind=link_service.EntryKind.FUSE, entry=("younger", "elder")
            )
            is False
        )
        assert (
            link_service.claim_issued_entry(
                OFFER, actor=ACTOR, kind=link_service.EntryKind.FUSE, entry=("elder", "younger")
            )
            is True
        )


class TestDiscarding:
    def test_a_discarded_record_cannot_be_claimed(self) -> None:
        _mark(entries=link_service.OfferEntries(evolve=("a",)))

        link_service.discard_issued_entries(OFFER)

        assert _claim() is False

    def test_discarding_an_unknown_offer_is_a_no_op(self) -> None:
        link_service.discard_issued_entries("offer:unknown")


class TestHeldByAnotherActor:
    def test_a_skipped_mark_records_nothing_and_leaves_the_owners_record(self) -> None:
        _mark(entries=link_service.OfferEntries(evolve=("a",)))

        _mark(actor="player:b", entries=link_service.OfferEntries(evolve=("intruder",)))

        assert _held() == link_service.IssuedEntries(actor=ACTOR, entries=link_service.OfferEntries(evolve=("a",)))
        assert _claim(actor="player:b", entry="intruder") is False
        assert _claim() is True


class TestBounds:
    def test_the_record_is_bounded_and_drops_the_oldest_loudly(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(link_service, "MAX_ISSUED_OFFERS", 2)

        with capture_logs(link_service.LOGGER, logging.WARNING) as records:
            for index in (1, 2, 3):
                _mark(f"offer:{index}", entries=link_service.OfferEntries(evolve=("a",)))

        assert _claim("offer:1") is False
        assert _claim("offer:2") is True
        (dropped,) = logged_named(records, "link_offer_entries_dropped")
        assert dropped.levelno == logging.WARNING
        assert logged_text(dropped, "offer_id") == "offer:1"
        assert logged_text(dropped, "actor") == ACTOR
        assert logged_text(dropped, "reason") == "capacity"
        assert [offer.offer_id for offer in link_service.take_ready_offers([ACTOR])] == [
            "offer:1",
            "offer:2",
            "offer:3",
        ]

    def test_an_offer_evicted_from_the_pending_queue_loses_its_record(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(link_service, "MAX_PENDING_OFFERS", 2)

        for index in (1, 2, 3):
            _mark(f"offer:{index}", entries=link_service.OfferEntries(evolve=("a",)))

        assert _claim("offer:1") is False
        assert _claim("offer:2") is True
        assert _claim("offer:3") is True
