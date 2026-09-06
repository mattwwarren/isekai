"""The documented depth curves (RFC 0001 A7).

A7's acceptance asks that "depth scales telegraph speed and roster motif
complexity per a documented curve". These integer functions *are* that curve:
they are the one place a change to how the descent escalates can be made, and
``tests/unit/floors/test_curves.py`` pins every one of them by table.

Every curve is monotonic in ``floor`` and every cap is deliberate -- an
uncapped telegraph tier eventually produces an enemy no player can read.
"""

from __future__ import annotations

CHAMBER_BASE = 6
CHAMBER_COUNT_MAX = 25
TELEGRAPH_TIER_MAX = 5
PERSONA_COUNT_MAX = 5
EXTRA_EDGES_MAX = 4
RUMOR_COUNT_MAX = 6


def chamber_count(floor: int) -> int:
    """Rooms besides the entry. The boss and checkpoint relabel two of these.

    Capped like every other curve: uncapped, a room graph this large is the
    O(n^2) candidate list ``layout._loop_edges`` builds, which an
    unauthenticated caller could otherwise drive arbitrarily high.
    """
    return min(CHAMBER_BASE + floor // 2, CHAMBER_COUNT_MAX)


def telegraph_tier(floor: int) -> int:
    """How readable a hostile's wind-up is; higher is faster, so harder to react to."""
    return min(floor // 3, TELEGRAPH_TIER_MAX)


def boss_telegraph_tier(floor: int) -> int:
    """Deliberately uncapped relative to the roster: the boss always out-reads its floor."""
    return telegraph_tier(floor) + 1


def hostiles_per_room(floor: int) -> int:
    return 1 + floor // 5


def persona_count(floor: int) -> int:
    """A handful of NPC personas (A7) -- capped so a floor never becomes a crowd."""
    return min(2 + floor // 4, PERSONA_COUNT_MAX)


def extra_edges(floor: int) -> int:
    """Loop corridors added on top of the spanning tree, so deeper floors are less linear."""
    return min(floor // 4, EXTRA_EDGES_MAX)


def rumor_count(floor: int) -> int:
    return min(2 + floor // 3, RUMOR_COUNT_MAX)
