"""The once-per-(source, kind) log of an invention the actor gate withheld (#869).

Only a player body and exactly the boss call the model for a skill
(``domain.social.invention_withheld_kind``, an allowlist that fails closed).
Four paths ask it, each in its own service: a tracker crossing
(``link_service``), an evolution (``skill_service``), a teaching
(``teaching_service``) and a level-up offer (``offer_service``, #879). The
offer asks a stricter form (``domain.social.offer_withheld_kind``): it admits a
player only, so the boss is refused there too, as a sixth kind. A refused body
is not an error, and refusals are frequent -- every enemy that crosses a motif
is one -- so each path logs only the first refusal of each kind of id, and this
module holds what it has already logged.

Its own leaf module, because neither neighbour can hold it: ``link_service``
imports ``skill_service`` and ``teaching_service``, so state kept there would
need an import back (a cycle), and ``domain.social`` is pure, no I/O. This
module imports no service.

The dedupe set is process-lifetime, like ``link_service``'s own state, and is
cleared only through ``link_service.reset()``, which has no production caller:
that coupling is what lets the integration suite's autouse
``quiet_refresh_state`` fixture isolate it with no fixture of its own. So at
most twenty-one lines a process (three sources of five kinds, plus the
offer's six), and each logs again after a restart.
"""

from __future__ import annotations

import logging

from isekai_oracle.core.logging import get_logging_context

LOGGER = logging.getLogger(__name__)

INVENTION_GATED = "invention_gated"
REASON_ACTOR_KIND = "actor_kind"

SOURCE_CROSSING = "crossing"
SOURCE_EVOLUTION = "evolution"
SOURCE_TEACHING = "teaching"
SOURCE_OFFER = "offer"

_logged: set[tuple[str, str]] = set()
"""Every ``(source, kind)`` already logged: keyed by path too, so one path's line cannot hide another's."""


def log_withheld_once(source: str, kind: str, actor: str, motif_id: str | None, score: float | None = None) -> None:
    """Log ``invention_gated`` at INFO the first time ``source`` withholds an id of ``kind``; otherwise nothing.

    ``actor``, ``motif_id`` and ``score`` are the sample: the first refused
    body of the kind. A teaching has no motif at its gate, and only a crossing
    has a score, so either may be ``None``. Synchronous, so the check and the
    add have no ``await`` between them on the one event loop.
    """
    key = (source, kind)
    if key in _logged:
        return
    _logged.add(key)
    LOGGER.info(
        INVENTION_GATED,
        extra={
            **get_logging_context(),
            "source": source,
            "actor": actor,
            "motif_id": motif_id,
            "score": score,
            "actor_kind": kind,
            "reason": REASON_ACTOR_KIND,
        },
    )


def reset() -> None:
    """Forget every logged pair, so each logs again; called from ``link_service.reset()`` only."""
    _logged.clear()
