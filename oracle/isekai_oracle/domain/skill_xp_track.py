"""One body's skill XP in its open run, as facts folded into a bounded state (RFC 0017 A2).

Proposal D-SKILLXP, not yet in ARCHITECTURE.md. Skill XP fills from new patterns:
a banked crossing earns ``skill_xp_earned(floor)`` only when its motif is new to
the body in this run, or its ``score`` is strictly greater than the best this
body has banked for the motif in this run. An equal or lower score earns
nothing, so a repeat cannot farm XP, and the difficulty tier is ignored. Every
number is a starting value, tuning.

The state is ``{earned, ordinal, banked}`` and, while an offer is open, ``offer``:
``earned`` the whole XP accrued, saturating at ``MAX_INPUT``; ``ordinal`` the
body's next offer number (default 1), which accrual only reads and a resolved
offer advances by one; ``banked`` the best score per motif, never lowered;
``offer`` the open offer's ``{offer_id, required}``, stamped when the offer's
rows are first made (``open_offer``) so the cost in force then is the one a
resolution consumes however the deepest floor has moved since, and cleared by
the resolution (``consume``), which is also what keeps a replay from consuming
twice. A resolved offer, picked or declined, subtracts that ``required`` from
``earned`` (clamped at 0) and advances the ordinal. It lives in the run row's ``skill_xp`` column keyed by actor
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
from typing import Final, Literal, NamedTuple, NotRequired, TypedDict

from isekai_oracle.domain.skill_xp import MAX_INPUT, skill_xp_earned

MAX_BANKED_MOTIFS: Final[int] = 256
"""The most motifs one body's state remembers in one run. Starting value, tuning."""

FIRST_ORDINAL: Final[int] = 1
"""The ordinal a body's first offer carries; a resolved offer advances it."""

_KEYS: Final[frozenset[str]] = frozenset({"earned", "ordinal", "banked"})
"""The keys a stored state must carry; ``offer`` is the one optional key beside them."""
OFFER_KEY: Final[Literal["offer"]] = "offer"
"""The optional persisted key holding the body's currently open offer."""
_OFFER_KEYS: Final[frozenset[str]] = frozenset({"offer_id", "required"})


class OpenOffer(TypedDict):
    """The offer a body has open: its id, and the XP it costs, fixed when it opened."""

    offer_id: str
    required: int


class SkillXpState(TypedDict):
    """One body's skill XP in its open run: what it earned, its next offer's number, its best score per motif.

    ``offer`` is present only while an offer is open.
    """

    earned: int
    ordinal: int
    banked: dict[str, float]
    offer: NotRequired[OpenOffer]


class Skip(enum.StrEnum):
    """Why a crossing earned nothing and recorded nothing."""

    BANKED_BOUND = "banked_bound"
    BAD_INPUT = "bad_input"


class Accrual(NamedTuple):
    """What one crossing did to the state: the XP it added, and why it was skipped, if it was."""

    gained: int
    skip: Skip | None


class Consumed(NamedTuple):
    """What a resolved offer took: the XP subtracted (``earned`` may have been short), and its ``required``."""

    taken: int
    required: int


def empty() -> SkillXpState:
    """The state of a body that has banked nothing in this run."""
    return {"earned": 0, "ordinal": FIRST_ORDINAL, "banked": {}}


def load(raw: object) -> SkillXpState | None:
    """``raw`` as a state, a fresh copy; ``None`` or ``{}`` is the empty state, anything unreadable is ``None``."""
    if raw is None or raw == {}:
        return empty()
    if not isinstance(raw, dict) or set(raw) - {OFFER_KEY} != _KEYS:
        return None
    earned, ordinal, banked = raw["earned"], raw["ordinal"], raw["banked"]
    if not _whole(earned, 0) or not _whole(ordinal, FIRST_ORDINAL):
        return None
    best = _load_banked(banked)
    if best is None:
        return None
    state: SkillXpState = {"earned": earned, "ordinal": ordinal, "banked": best}
    if OFFER_KEY in raw:
        offer = _load_offer(raw[OFFER_KEY])
        if offer is None:
            return None
        state[OFFER_KEY] = offer
    return state


def _load_banked(raw: object) -> dict[str, float] | None:
    """``raw`` as the best score per motif, a fresh copy, or ``None`` when it is oversized or ill-typed."""
    if not isinstance(raw, dict) or len(raw) > MAX_BANKED_MOTIFS:
        return None
    best: dict[str, float] = {}
    for motif_id, score in raw.items():
        if not isinstance(motif_id, str) or not _finite(score):
            return None
        best[motif_id] = float(score)
    return best


def _load_offer(raw: object) -> OpenOffer | None:
    """``raw`` as an open offer, a fresh copy, or ``None`` when it is not exactly ``{offer_id, required}``."""
    if not isinstance(raw, dict) or set(raw) != _OFFER_KEYS:
        return None
    offer_id, required = raw["offer_id"], raw["required"]
    if not isinstance(offer_id, str) or not offer_id or not _positive_int(required):
        return None
    return {"offer_id": offer_id, "required": required}


def dump(state: SkillXpState) -> dict[str, object]:
    """``state`` as the value stored under its actor, a copy with ``offer`` left out when none is open."""
    stored: dict[str, object] = {
        "earned": state["earned"],
        "ordinal": state["ordinal"],
        "banked": dict(state["banked"]),
    }
    if OFFER_KEY in state:
        stored[OFFER_KEY] = dict(state[OFFER_KEY])
    return stored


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


def open_offer(state: SkillXpState, offer_id: str, required: int) -> bool:
    """Stamp ``offer_id`` as the open offer at ``required`` in place; ``True`` when that changed the state.

    A repeat of the open offer does not restamp: its ``required`` is the one in
    force when it opened. A different ``offer_id`` replaces the record, so an
    offer abandoned without a resolution is overwritten by the next one.
    """
    current = state.get(OFFER_KEY)
    if current is not None and current["offer_id"] == offer_id:
        return False
    state[OFFER_KEY] = {"offer_id": offer_id, "required": required}
    return True


def consume(state: SkillXpState, offer_id: str) -> Consumed | None:
    """Take the open offer's ``required`` from ``earned`` and advance the ordinal, in place; ``None`` if not open.

    Only the open offer consumes: a replay (its record already cleared), an
    offer abandoned and overwritten, or one never stamped finds no match and
    leaves the state untouched. ``earned`` clamps at 0, so a body that resolves
    short still advances. The ordinal saturates at ``MAX_INPUT``.
    """
    offer = state.get(OFFER_KEY)
    if offer is None or offer["offer_id"] != offer_id:
        return None
    taken = min(state["earned"], offer["required"])
    state["earned"] -= taken
    state["ordinal"] = min(MAX_INPUT, state["ordinal"] + 1)
    del state[OFFER_KEY]
    return Consumed(taken, offer["required"])


def _whole(value: object, minimum: int) -> bool:
    """An ``int`` (never a ``bool``) in ``minimum..MAX_INPUT``."""
    return isinstance(value, int) and not isinstance(value, bool) and minimum <= value <= MAX_INPUT


def _positive_int(value: object) -> bool:
    """A positive integer threshold, never a ``bool``; unlike bounded state inputs it may exceed ``MAX_INPUT``."""
    return isinstance(value, int) and not isinstance(value, bool) and value >= 1


def _finite(value: object) -> bool:
    """A finite ``int`` or ``float`` score, never a ``bool``."""
    if not isinstance(value, int | float) or isinstance(value, bool):
        return False
    try:
        return math.isfinite(value)
    except OverflowError:
        return False
