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

PERSONA_WILL_MAX_BASE = 40
PERSONA_WILL_MAX_PER_FLOOR = 10
PERSONA_WILL_MAX_CAP = 120
PERSONA_HP_MAX_BASE = 30
PERSONA_HP_MAX_PER_FLOOR = 5
PERSONA_HP_MAX_CAP = 80

BOSS_HP_MAX_BASE = 120
BOSS_HP_MAX_PER_FLOOR = 40
BOSS_WILL_MAX_BASE = 100
BOSS_WILL_MAX_PER_FLOOR = 20

# Flat stand-ins, not curves: S1 only defines the fields, so every floor gets
# today's behaviour -- a hostile that matches the player's own starting 100/12
# and a kill that heals in full. A1 replaces the first two with the real
# per-floor curves (D-FODDER) and B1 the third (D-HEAL); until then a constant
# is the honest shape, because a function of `floor` that ignores `floor` would
# read as a curve that had already been tuned.
HOSTILE_HP_MAX_DEFAULT = 100
HOSTILE_STRIKE_POWER_DEFAULT = 12
HEAL_ON_KILL_DEFAULT = 1.0

# How long a cleared floor stays cleared (D-ASCENT). A flat constant for the same
# reason as the three above: B5 owns the pressure curve that makes this shorten
# with depth, and a function of `floor` that ignores `floor` would read as one
# that had already been tuned.
RESPAWN_AFTER_S_DEFAULT = 300.0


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


def persona_will_max(floor: int) -> int:
    """Social health: the pool a social verb depletes (D-SOCIAL).

    Capped, unlike the boss curves below: a persona a player cannot talk down
    inside one descent is a locked door wearing a face.
    """
    return min(PERSONA_WILL_MAX_BASE + PERSONA_WILL_MAX_PER_FLOOR * floor, PERSONA_WILL_MAX_CAP)


def persona_hp_max(floor: int) -> int:
    """A persona is a target for every verb, not only social ones."""
    return min(PERSONA_HP_MAX_BASE + PERSONA_HP_MAX_PER_FLOOR * floor, PERSONA_HP_MAX_CAP)


def boss_hp_max(floor: int) -> int:
    """Deliberately uncapped, like ``boss_telegraph_tier``: the boss out-scales its floor."""
    return BOSS_HP_MAX_BASE + BOSS_HP_MAX_PER_FLOOR * floor


def boss_will_max(floor: int) -> int:
    """Uncapped for the same reason as ``boss_hp_max``: a boss is beatable socially, not cheaply."""
    return BOSS_WILL_MAX_BASE + BOSS_WILL_MAX_PER_FLOOR * floor
