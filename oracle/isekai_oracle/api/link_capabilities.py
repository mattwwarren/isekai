"""What one socket's game can read, and the gate it puts on what the oracle sends it (RFC 0012 proposal, #739).

Each side of the link lists on its ``hello`` what it can read
(``hello.capabilities``): the game ``shape_effect``, ``mined_motif`` and
``skill_proficiency``, and also ``grant_report`` and ``offer_entries`` (and, from B1, ``skill_xp``), the oracle
``world_shaped``.
The oracle puts its own list in the reply ``hello`` only when the game's
``hello`` carried the field, so a game from before the field gets
the hello it always got, and the order "oracle on every instance first, then
installed game builds" is safe for an older game against a newer oracle.

A grant or an offer candidate whose skill carries a ``shape`` is withheld
unless this socket's game declared ``shape_effect``. Nothing closes the socket
for it: a withheld grant is never recorded as dispatched, so it stays owed in
Postgres and every later send re-evaluates it -- the next ``hello``'s resend
included -- while the ack bookkeeping, which walks only dispatched grants, never
waits on it. A withheld candidate is dropped from its offer; an offer left with
no candidate, ``evolve`` or ``fuse`` goes out exhausted, since the contract ties
``exhausted`` to all three being empty and the game's canned fallback owns that
case. An offer's ``evolve`` and ``fuse`` (RFC 0015 S4) go only to a game that
declared ``offer_entries``; the rest are dropped and logged
(``filter_candidates``), and the oracle never lists the member back.

A grant carrying ``motif``, the document of its mined trigger (#781), goes
whole only to a game that declared ``mined_motif``. To a game whose ``hello``
was processed without it, the document is stripped and the grant is sent
anyway: the skill still applies and only its trigger stays unresolved there.
Before this socket's first ``hello`` nothing is known about the game, so such
a grant is held -- not recorded as dispatched, like a withheld one -- until a
``hello`` decides which of the two it gets.

A refresh's ``skills`` (#784), the absolute proficiency of a body's skills,
goes only to a game that declared ``skill_proficiency``
(``filter_proficiencies``). For any other game, before its first ``hello``
included, every entry is withheld and the refresh goes out without the field
(or not at all, when nothing else rides it). The skill rows are still read for
such a game so each withheld skill is logged once per socket.

A refresh's ``skill_xp`` (RFC 0017 A2, proposal D-SKILLXP, not yet in
ARCHITECTURE.md), a body's skill XP toward its next offer, goes only to a game
that declared ``skill_xp`` (``filter_skill_xp``), logged once per socket, with no
skill id: the surface alone is the dedupe key. For any other game, before its
first ``hello`` included, the refresh goes out without the field (or not at all,
when nothing else rides it), because a build that cannot read it refuses the
whole ``refresh`` frame. The report is still read for such a game, as the skill
rows are, so the withhold is logged.

A grant stripped of its document is marked ``motif_stripped``
(``link_service.DEGRADED_MOTIF_STRIPPED``, #786), so its ack does not make it
final: it stays owed, tracked and resent at a ``hello`` until it can go whole or
reaches the cap. ``grant_report`` (#786) is the one member a game declares to
say what it will send rather than what it reads: that it reports every grant
it is sent. ``reports_grants`` reads it, and the oracle never lists it back.

State is per socket: ``api/link_connection.py``'s ``LinkConnection`` holds one of these, and
each ``hello`` replaces what it declared, so a new connection starts with
nothing declared. ``skill_needs`` is the one skill-level predicate, where a
later gated skill form adds its capability; the grant-level document is gated
in ``filter_grants``.
"""

from __future__ import annotations

import logging
from collections.abc import Sequence
from typing import NamedTuple

from isekai_oracle.contract.effect import ShapeEffect
from isekai_oracle.contract.link_capability import (
    CAPABILITY_GRANT_REPORT,
    CAPABILITY_MINED_MOTIF,
    CAPABILITY_OFFER_ENTRIES,
    CAPABILITY_OFFER_UPGRADE,
    CAPABILITY_SHAPE_EFFECT,
    CAPABILITY_SKILL_PROFICIENCY,
    CAPABILITY_SKILL_XP,
    CAPABILITY_WORLD_SHAPED,
    Capability,
)
from isekai_oracle.contract.link_growth import SkillXp
from isekai_oracle.contract.link_offer import OfferCandidate, offer_exhausted
from isekai_oracle.contract.skill import Skill
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.services.link_service import DEGRADED_MOTIF_STRIPPED, OwedGrant

LOGGER = logging.getLogger(__name__)

ORACLE_ADVERTISES: tuple[Capability, ...] = (CAPABILITY_WORLD_SHAPED,)
"""What this oracle can read, as its reply ``hello`` lists it: the ``world_shaped`` frame."""

GRANT_SURFACE = "grant"
OFFER_SURFACE = "offer"
GRANT_MOTIF_SURFACE = "grant_motif"
"""A grant sent without its mined document, to a game whose ``hello`` did not list ``mined_motif``."""
GRANT_MOTIF_HELD_SURFACE = "grant_motif_held"
"""A grant carrying a mined document, held because this socket has not sent a ``hello`` yet."""
SKILL_PROFICIENCY_SURFACE = "skill_proficiency"
"""A skill's proficiency left off a refresh, for a game whose latest ``hello`` did not list ``skill_proficiency``."""
SKILL_XP_SURFACE = "skill_xp"
"""A refresh's ``skill_xp`` left off, for a game whose latest ``hello`` did not list ``skill_xp`` (RFC 0017 A2)."""
OFFER_ENTRIES_SURFACE = "offer_entries"
"""An offer's ``evolve`` or ``fuse`` entry left off, for a game that did not list ``offer_entries``."""
OFFER_UPGRADE_SURFACE = CAPABILITY_OFFER_UPGRADE
"""An upgrade candidate dropped from an offer, for a game that did not list both ``offer_upgrade`` and
``offer_entries`` (RFC 0017 A4)."""


class FilteredOffer(NamedTuple):
    """One offer as this socket's game may read it: what is left of each list and the ``exhausted`` it then carries."""

    candidates: list[Skill]
    evolve: list[str]
    fuse: list[tuple[str, str]]
    exhausted: bool


def skill_needs(skill: Skill) -> Capability | None:
    """The capability a game must have declared to be sent ``skill``, or ``None`` when any game can read it.

    A skill carrying a ``shape`` effect anywhere in its flat effect list needs
    ``shape_effect``: a game from before the form refuses the whole frame.
    """
    if any(isinstance(effect, ShapeEffect) for effect in skill.effects):
        return CAPABILITY_SHAPE_EFFECT
    return None


class GameCapabilities:
    """The capabilities one socket's game declared on its latest ``hello``, and the sends they permit.

    ``None`` means the game's hello carried no ``capabilities`` field (or none
    has arrived yet), which advertises nothing and earns no reply field. Each
    withheld skill is logged once per ``(surface, skill_id)`` for the socket's
    lifetime: a resend withholds the same grant on every ``hello`` and reply.
    """

    def __init__(self, world: str) -> None:
        self._world = world
        self._declared: frozenset[Capability] | None = None
        self._hello_seen = False
        self._logged: set[tuple[str, str]] = set()

    def declare(self, advertised: Sequence[Capability] | None) -> None:
        """Replace what the game declared with what its latest ``hello`` carried; ``None`` declares nothing.

        Called on every ``hello``, with the field or without it, so it is also
        what ends the hold on a grant carrying a mined document.
        """
        self._hello_seen = True
        self._declared = None if advertised is None else frozenset(advertised)

    def reply(self) -> list[Capability] | None:
        """The oracle's own list for its reply ``hello``, or ``None`` to leave the field out.

        Sent only to a game whose own ``hello`` carried the field: that game
        has a reader for it, and an older one would refuse the key.
        """
        return None if self._declared is None else list(ORACLE_ADVERTISES)

    def permits(self, skill: Skill) -> bool:
        """Whether this socket's game can read a frame carrying ``skill``."""
        needs = skill_needs(skill)
        return needs is None or (self._declared is not None and needs in self._declared)

    def filter_grants(self, grants: Sequence[OwedGrant]) -> list[OwedGrant]:
        """The grants this game can read, in order; each one withheld, held or stripped is logged.

        The shape gate runs first: a skill the game cannot read at all is
        withheld whole, document and all. A grant that passes it and carries a
        mined document is held before this socket's first ``hello``, sent
        without the document to a game that did not list ``mined_motif``, and
        sent whole to one that did. A stripped grant is marked
        ``DEGRADED_MOTIF_STRIPPED`` so it stays owed (#786).
        """
        kept: list[OwedGrant] = []
        for grant in grants:
            if not self._passes(GRANT_SURFACE, grant.actor, grant.skill):
                continue
            if grant.motif is None or self._reads_mined_motifs():
                kept.append(grant)
            elif not self._hello_seen:
                self._log_once(GRANT_MOTIF_HELD_SURFACE, grant.actor, grant.skill.id, CAPABILITY_MINED_MOTIF)
            else:
                self._log_once(GRANT_MOTIF_SURFACE, grant.actor, grant.skill.id, CAPABILITY_MINED_MOTIF)
                kept.append(grant._replace(motif=None, degraded=DEGRADED_MOTIF_STRIPPED))
        return kept

    def filter_candidates(
        self,
        actor: str,
        candidates: Sequence[Skill],
        *,
        evolve: Sequence[str] = (),
        fuse: Sequence[tuple[str, str]] = (),
    ) -> FilteredOffer:
        """The offer this game can read, in order, and the ``exhausted`` flag it then carries.

        ``exhausted`` is recomputed from what is left (``offer_exhausted``): an
        offer whose every candidate was withheld goes out exhausted rather than
        not at all. ``evolve`` and ``fuse`` (RFC 0015 S4) pass whole to a game that
        listed ``offer_entries`` and are dropped, each logged once per socket,
        for one that did not; a fuse pair is logged under the composite
        ``"elder+younger"`` in the log's ``skill_id`` field. An offer left with
        only entries and no candidates is not exhausted.

        An upgrade candidate (an ``OfferCandidate`` carrying ``upgrade``, RFC 0017 A4) passes only to a
        game that reads upgrades (``reads_upgrades``) and is otherwise dropped and logged under
        ``offer_upgrade`` with the first member the game lacks as ``needs``. This covers a stored offer
        re-sent after a reconnect to a build that no longer lists ``offer_upgrade``.
        """
        kept = [
            skill
            for skill in candidates
            if self._passes(OFFER_SURFACE, actor, skill) and self._passes_upgrade(actor, skill)
        ]
        if self._reads_offer_entries():
            evolve_kept, fuse_kept = list(evolve), list(fuse)
        else:
            evolve_kept, fuse_kept = [], []
            for skill_id in evolve:
                self._log_once(OFFER_ENTRIES_SURFACE, actor, skill_id, CAPABILITY_OFFER_ENTRIES)
            for elder, younger in fuse:
                self._log_once(OFFER_ENTRIES_SURFACE, actor, f"{elder}+{younger}", CAPABILITY_OFFER_ENTRIES)
        return FilteredOffer(kept, evolve_kept, fuse_kept, offer_exhausted(kept, evolve_kept, fuse_kept))

    def filter_proficiencies(self, actor: str, entries: Sequence[tuple[str, float]]) -> list[tuple[str, float]]:
        """``actor``'s ``(skill_id, proficiency)`` entries this game can read: all of them, or none (#784).

        A game that did not declare ``skill_proficiency`` -- no ``hello`` yet
        included -- gets none, and each entry withheld is logged once per skill
        for this socket.
        """
        if self._reads_skill_proficiency():
            return list(entries)
        for skill_id, _proficiency in entries:
            self._log_once(SKILL_PROFICIENCY_SURFACE, actor, skill_id, CAPABILITY_SKILL_PROFICIENCY)
        return []

    def filter_skill_xp(self, actor: str, report: SkillXp | None) -> SkillXp | None:
        """``actor``'s skill XP report if this game can read it, else ``None`` (RFC 0017 A2).

        ``None`` in is ``None`` out, logging nothing: there is nothing to withhold.
        A game that did not declare ``skill_xp`` -- no ``hello`` yet included --
        gets ``None``, and the withhold is logged once for this socket's lifetime,
        under the empty skill id, naming the first actor withheld.
        """
        if report is None:
            return None
        if self._reads_skill_xp():
            return report
        self._log_once(SKILL_XP_SURFACE, actor, "", CAPABILITY_SKILL_XP)
        return None

    def reports_grants(self) -> bool:
        """Whether this socket's game declared ``grant_report`` on its latest ``hello`` (#786).

        False before any ``hello``: a socket that has declared nothing has its
        grants settled by an ack, as before.
        """
        return self._declared is not None and CAPABILITY_GRANT_REPORT in self._declared

    def reads_upgrades(self) -> bool:
        """Whether this game may be sent upgrade candidates: it listed ``offer_upgrade`` and ``offer_entries``.

        Both, because a pick of an upgrade is answered with a ``grant`` carrying ``retires``, which
        ``offer_entries`` gates (RFC 0017 A4, contract/README "An offer candidate can be an upgrade").
        """
        return self._missing_upgrade_member() is None

    def _missing_upgrade_member(self) -> Capability | None:
        """The first upgrade member this game did not list, ``offer_upgrade`` checked first; ``None`` for neither."""
        declared = self._declared or frozenset()
        for member in (CAPABILITY_OFFER_UPGRADE, CAPABILITY_OFFER_ENTRIES):
            if member not in declared:
                return member
        return None

    def _passes_upgrade(self, actor: str, skill: Skill) -> bool:
        if not isinstance(skill, OfferCandidate) or skill.upgrade is None:
            return True
        needs = self._missing_upgrade_member()
        if needs is None:
            return True
        self._log_once(OFFER_UPGRADE_SURFACE, actor, skill.id, needs)
        return False

    def _reads_offer_entries(self) -> bool:
        return self._declared is not None and CAPABILITY_OFFER_ENTRIES in self._declared

    def _reads_skill_proficiency(self) -> bool:
        return self._declared is not None and CAPABILITY_SKILL_PROFICIENCY in self._declared

    def _reads_skill_xp(self) -> bool:
        return self._declared is not None and CAPABILITY_SKILL_XP in self._declared

    def _reads_mined_motifs(self) -> bool:
        return self._declared is not None and CAPABILITY_MINED_MOTIF in self._declared

    def _passes(self, surface: str, actor: str, skill: Skill) -> bool:
        if self.permits(skill):
            return True
        self._log_once(surface, actor, skill.id, skill_needs(skill))
        return False

    def _log_once(self, surface: str, actor: str, skill_id: str, needs: Capability | None) -> None:
        """``link_capability_withheld``, once per ``(surface, skill_id)`` for this socket's lifetime."""
        key = (surface, skill_id)
        if key in self._logged:
            return
        self._logged.add(key)
        LOGGER.info(
            "link_capability_withheld",
            extra={
                **get_logging_context(),
                "world": self._world,
                "surface": surface,
                "actor": actor,
                "skill_id": skill_id,
                "needs": needs,
            },
        )
