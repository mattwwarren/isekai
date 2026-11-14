"""The skill XP an offer costs, a curve on the deepest floor with a seeded jitter (RFC 0017 S2).

Proposal D-SKILLXP, not yet in ARCHITECTURE.md. ``skill_xp_required(ordinal,
deepest_floor, seed)`` is ``skill_xp_base(deepest_floor) + skill_xp_jitter(seed,
ordinal, deepest_floor)``: the skill XP one offer costs, not a cumulative total
(the consumer accrues and resets). Every number is a starting value, tuning, for
the operator's E1 report; none is a product ruling.

Through ``FLAT_FLOORS`` the curve is flat at ``BASE_REQUIRED`` with no jitter. Past
it the base grows by ``INFLATE_PERCENT`` of ``BASE_REQUIRED`` a floor and the
jitter's half-width by one for every ``JITTER_FLOORS_PER_STEP`` floors. The jitter
is a pure function of ``(seed, ordinal)`` through ``skill_xp_jitter_hash``; the
floor only sets the band's width. The ordinal does not scale the cost, it varies
the jitter. The "earned inflates too" half of D-SKILLXP is the earn side, which
this module does not build.

Unit assumption: a newly banked pattern is one skill XP and a typical run banks
about one a floor, so a five XP offer opens near floor 5 and near floor 10.

Everything is integer arithmetic, so the golden vectors in
``contract/fixtures/skill_xp/`` are asserted for equality, with no tolerance, and
no float RNG, ``random`` or ``hash()`` is used: the hash is portable to GDScript.

This is a deliberate twin of ``game/run/skill_xp.gd`` (D-SPLIT). Both sides assert
the vectors, and a retune edits the vectors and both twins in one change.
Nothing consumes this function yet: RFC 0017 wires it in later (A2, B1, A4).
The word "slot" stays D-KEEP's.

Pure, no I/O. Imported directly from this module, not re-exported.
"""

from __future__ import annotations

from typing import Final

FLAT_FLOORS: Final[int] = 10
"""Through this floor the curve is flat and the jitter is zero. Starting value, tuning."""

BASE_REQUIRED: Final[int] = 5
"""The skill XP an offer costs through ``FLAT_FLOORS``. Starting value, tuning."""

INFLATE_PERCENT: Final[int] = 20
"""Percent of ``BASE_REQUIRED`` added per floor past ``FLAT_FLOORS``. Starting value, tuning."""

JITTER_FLOORS_PER_STEP: Final[int] = 2
"""Floors past ``FLAT_FLOORS`` per point of jitter half-width. Starting value, tuning."""

MAX_INPUT: Final[int] = 0x7FFFFFFF
"""The upper bound on seed, ordinal and deepest floor, keeping the 4-byte hash feed and int64 agreeing."""

_HASH_BASIS: Final[int] = 2166136261
_HASH_PRIME: Final[int] = 16777619
_HASH_MASK: Final[int] = 0x7FFFFFFF
_HASH_FOLD: Final[int] = 15
_HASH_BYTES: Final[int] = 4


def skill_xp_base(deepest_floor: int) -> int:
    """Return the un-jittered threshold at ``deepest_floor``: flat, then rising."""
    over = max(0, deepest_floor - FLAT_FLOORS)
    return BASE_REQUIRED + (BASE_REQUIRED * over * INFLATE_PERCENT) // 100


def skill_xp_jitter_width(deepest_floor: int) -> int:
    """Return the half-width of the jitter band at ``deepest_floor``; zero through ``FLAT_FLOORS``."""
    return max(0, deepest_floor - FLAT_FLOORS) // JITTER_FLOORS_PER_STEP


def skill_xp_jitter_hash(seed: int, ordinal: int) -> int:
    """Return the raw 31-bit hash of ``(seed, ordinal)``, a pure function of the two.

    FNV-1a over eight bytes, the four little-endian bytes of ``seed`` then of
    ``ordinal``, masked to 31 bits after each multiply so GDScript's int64 never
    overflows, then folded by ``v ^= v >> 15``. The step is written fully
    parenthesised, and the game twin writes it the same way.
    """
    value = _HASH_BASIS
    for part in (seed, ordinal):
        for index in range(_HASH_BYTES):
            value = ((value ^ ((part >> (8 * index)) & 0xFF)) * _HASH_PRIME) & _HASH_MASK
    return value ^ (value >> _HASH_FOLD)


def skill_xp_jitter(seed: int, ordinal: int, deepest_floor: int) -> int:
    """Return the signed offset on the threshold, within the band of ``deepest_floor``.

    Both operands of ``%`` are non-negative, so it agrees with GDScript's.
    """
    width = skill_xp_jitter_width(deepest_floor)
    return skill_xp_jitter_hash(seed, ordinal) % (2 * width + 1) - width


def skill_xp_required(ordinal: int, deepest_floor: int, seed: int) -> int:
    """Return the skill XP offer ``ordinal`` costs at ``deepest_floor`` under ``seed``.

    Always at least one: the band's half-width is under half the base. Raises
    ``ValueError`` for an ordinal outside ``1..MAX_INPUT``, a deepest floor outside
    ``0..MAX_INPUT``, a seed outside ``0..MAX_INPUT``, and for a ``bool`` (a
    subclass of ``int``, refused so ``True`` is never read as one).
    """
    if isinstance(ordinal, bool) or not 1 <= ordinal <= MAX_INPUT:
        message = f"skill_xp_required needs an ordinal of at least 1 and at most {MAX_INPUT}, got {ordinal!r}"
        raise ValueError(message)
    if isinstance(deepest_floor, bool) or not 0 <= deepest_floor <= MAX_INPUT:
        message = (
            f"skill_xp_required needs a deepest floor of at least 0 and at most {MAX_INPUT}, got {deepest_floor!r}"
        )
        raise ValueError(message)
    if isinstance(seed, bool) or not 0 <= seed <= MAX_INPUT:
        message = f"skill_xp_required needs a seed in 0..{MAX_INPUT}, got {seed!r}"
        raise ValueError(message)
    return skill_xp_base(deepest_floor) + skill_xp_jitter(seed, ordinal, deepest_floor)
