"""One body's skill XP in its open run, as facts folded into a bounded state (RFC 0017 A2).

Proposal D-SKILLXP, not yet in ARCHITECTURE.md. Skill XP fills from new patterns:
a banked crossing earns ``skill_xp_earned(floor)`` only when its motif is new to
the body in this run, or its ``score`` is strictly greater than the best this
body has banked for the motif in this run. An equal or lower score earns
nothing, so a repeat cannot farm XP, and the difficulty tier is ignored. Every
number is a starting value, tuning.

The state is ``{earned, ordinal, banked}``: ``earned`` the whole XP accrued,
saturating at ``MAX_INPUT``; ``ordinal`` the body's next offer number, which A2
only reads (default 1) and A4 advances; ``banked`` the best score per motif,
never lowered. It lives in the run row's ``skill_xp`` column keyed by actor
(``models/run.py``), never in the run's ``record``, whose size cap and game
mirror it must not touch, so it resets with the run.

``load`` never raises. A value it cannot read -- a wrong type, a bound broken,
an extra key -- is ``None``, not the empty state: treating it as empty would
overwrite the stored history and let a repeat earn again, and an extra key is
how a newer build's state would look, so that state is frozen rather than
rewritten. ``accrue`` never raises for data either. A crossing it skips (a bad
score or floor, ``BAD_INPUT``; a new motif once ``MAX_BANKED_MOTIFS`` are held,
``BANKED_BOUND``) records nothing and earns nothing, so its XP is lost, accepted:
nothing re-derives it from the bank rows. A bound-skipped motif is not recorded,
so a later repeat of it cannot earn either.

Pure, no I/O. The caller (``services/skill_xp_service.py``) owns locking and
persistence.
"""

from __future__ import annotations

import enum
import math
from typing import Final, NamedTuple, TypedDict

from isekai_oracle.domain.skill_xp import MAX_INPUT, skill_xp_earned

MAX_BANKED_MOTIFS: Final[int] = 256
"""The most motifs one body's state remembers in one run. Starting value, tuning."""

FIRST_ORDINAL: Final[int] = 1
"""The ordinal a body's first offer carries; A2 never advances it (A4 does)."""

_KEYS: Final[frozenset[str]] = frozenset({"earned", "ordinal", "banked"})


class SkillXpState(TypedDict):
    """One body's skill XP in its open run: what it earned, its next offer's number, its best score per motif."""

    earned: int
    ordinal: int
    banked: dict[str, float]


class Skip(enum.StrEnum):
    """Why a crossing earned nothing and recorded nothing."""

    BANKED_BOUND = "banked_bound"
    BAD_INPUT = "bad_input"


class Accrual(NamedTuple):
    """What one crossing did to the state: the XP it added, and why it was skipped, if it was."""

    gained: int
    skip: Skip | None


def empty() -> SkillXpState:
    """The state of a body that has banked nothing in this run."""
    return {"earned": 0, "ordinal": FIRST_ORDINAL, "banked": {}}


def load(raw: object) -> SkillXpState | None:
    """``raw`` as a state, a fresh copy; ``None`` or ``{}`` is the empty state, anything unreadable is ``None``."""
    if raw is None or raw == {}:
        return empty()
    if not isinstance(raw, dict) or set(raw) != _KEYS:
        return None
    earned, ordinal, banked = raw["earned"], raw["ordinal"], raw["banked"]
    if not _whole(earned, 0) or not _whole(ordinal, FIRST_ORDINAL):
        return None
    if not isinstance(banked, dict) or len(banked) > MAX_BANKED_MOTIFS:
        return None
    best: dict[str, float] = {}
    for motif_id, score in banked.items():
        if not isinstance(motif_id, str) or not _finite(score):
            return None
        best[motif_id] = float(score)
    return {"earned": earned, "ordinal": ordinal, "banked": best}


def load_for(run_value: object, actor: str) -> SkillXpState | None:
    """``actor``'s state out of a run's whole ``skill_xp`` value; a run value that is not an object is unreadable."""
    if not isinstance(run_value, dict):
        return None
    return load(run_value.get(actor))


def accrue(state: SkillXpState, motif_id: str, score: float, floor: int) -> Accrual:
    """Fold one banked crossing into ``state`` in place, and say what it earned.

    It earns ``skill_xp_earned(floor)`` only when ``motif_id`` is new to the state
    or ``score`` is strictly greater than its stored best, and then records
    ``score`` as the best. ``earned`` saturates at ``MAX_INPUT``, so ``gained`` is
    what was actually added. Never raises for data: a non-finite score or a floor
    outside ``0..MAX_INPUT`` is ``BAD_INPUT``, and a new motif once the state holds
    ``MAX_BANKED_MOTIFS`` is ``BANKED_BOUND``; both leave the state untouched.
    """
    if not _finite(score) or not _whole(floor, 0):
        return Accrual(0, Skip.BAD_INPUT)
    best = state["banked"].get(motif_id)
    if best is None and len(state["banked"]) >= MAX_BANKED_MOTIFS:
        return Accrual(0, Skip.BANKED_BOUND)
    if best is not None and score <= best:
        return Accrual(0, None)
    before = state["earned"]
    state["earned"] = min(MAX_INPUT, before + skill_xp_earned(floor))
    state["banked"][motif_id] = float(score)
    return Accrual(state["earned"] - before, None)


def _whole(value: object, minimum: int) -> bool:
    """An ``int`` (never a ``bool``) in ``minimum..MAX_INPUT``."""
    return isinstance(value, int) and not isinstance(value, bool) and minimum <= value <= MAX_INPUT


def _finite(value: object) -> bool:
    """A finite ``int`` or ``float`` score, never a ``bool``."""
    if not isinstance(value, int | float) or isinstance(value, bool):
        return False
    try:
        return math.isfinite(value)
    except OverflowError:
        return False
