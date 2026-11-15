"""Offer evidence on a crossing's event ids (RFC 0017 A4, ``domain/offer_evidence.py``)."""

from __future__ import annotations

import pytest

from isekai_oracle.domain.offer_evidence import OFFER_EVIDENCE_PREFIX, is_offer_evidence, offer_event_ids


def test_offer_event_ids_names_the_offer() -> None:
    assert offer_event_ids("x") == ("offer:x",)
    assert offer_event_ids("x")[0].startswith(OFFER_EVIDENCE_PREFIX)


@pytest.mark.parametrize("event_ids", [("offer:abc",), ("offer:sweep-1", "offer:sweep-2")])
def test_offer_ids_are_offer_evidence(event_ids: tuple[str, ...]) -> None:
    assert is_offer_evidence(event_ids)


@pytest.mark.parametrize(
    "event_ids",
    [
        ("123:456:789-1",),
        ("3fa85f64-5717-4562-b3fc-2c963f66afa6",),
        (),
        ("123:4:5-1", "offer:abc"),
        ("offer:abc", "123:4:5-1"),
    ],
)
def test_game_event_ids_are_not_offer_evidence(event_ids: tuple[str, ...]) -> None:
    assert not is_offer_evidence(event_ids)
