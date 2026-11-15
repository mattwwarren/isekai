"""The one definition of "this crossing's evidence is an offer, not a game event" (RFC 0017 A4).

A crossing built for a level-up offer, or for a pick on one, has no triggering
game event, so its ``event_ids`` name the offer instead: ``("offer:<id>",)``. The
passive mid-fight evolution carries the fire's real event ids. That persisted
difference is the only thing on a job row that tells a passive evolution (which
retires its parent) from a legacy bare ``evolve_id`` pick (which keeps it), so both
``invention.service`` and ``skill_pair_service`` read it from here; a pure leaf is
the one home both may import without closing an import cycle.

The ``offer:`` prefix is oracle-reserved by convention: a game-minted event id
starts with a run epoch of colon-joined integers (``game/net/link_buffer.gd``).

Pure, no I/O. Imported directly from this module, not re-exported.
"""

from __future__ import annotations

from collections.abc import Sequence
from typing import Final

OFFER_EVIDENCE_PREFIX: Final[str] = "offer:"
"""The prefix an offer-built crossing's event ids carry in place of a game event id."""


def offer_event_ids(offer_id: str) -> tuple[str, ...]:
    """The ``event_ids`` of a crossing built for ``offer_id``: the offer itself as the provenance."""
    return (f"{OFFER_EVIDENCE_PREFIX}{offer_id}",)


def is_offer_evidence(event_ids: Sequence[str]) -> bool:
    """True when ``event_ids`` is non-empty and every id names an offer rather than a game event."""
    return bool(event_ids) and all(event_id.startswith(OFFER_EVIDENCE_PREFIX) for event_id in event_ids)
