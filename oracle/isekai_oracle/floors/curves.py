"""The documented depth curves (RFC 0001 A7).

A7's acceptance asks that "depth scales telegraph speed and roster motif
complexity per a documented curve". These integer functions *are* that curve:
they are the one place a change to how the descent escalates can be made, and
``tests/unit/floors/test_curves.py`` pins every one of them by table.

Every curve here is monotonic in ``floor`` except two, which both step down at
floor five: ``effective_chamber_count`` gives the fodder band two extra chambers
and takes them back, and ``hostiles_per_room`` crowds a fodder room with three
one-strike hostiles and then restarts from one. Each dip is pinned by its own
test rather than swept with the rest. Every cap is deliberate -- an uncapped
telegraph tier eventually produces an enemy no player can read.

The persona allotment is the one seeded exception. Personas are rare, so the
floors of each ten-floor decade share a keyed draw of 0 to ``PERSONAS_PER_DECADE_MAX``
personas, and a floor holds a persona only if the draw picked it. It is not
monotonic and it is not positive: a floor may hold none. The unlock gates it
(#1094, RFC 0019 A1): rotation zero holds no persona, and a later rotation holds
its draw only when the run that turned it cleared ``UNLOCK_FLOOR``
(``clears_unlock``), which the caller passes as ``admitted``. ``persona_count``
is a pure function of ``(seed, rotation, floor, admitted)``, so generation and
any later reader agree without reading state; ``persona_floors`` stays the raw,
ungated draw, and ``kin_headroom`` is what that draw leaves of the decade's
budget for kin.
"""

from __future__ import annotations

from isekai_oracle.domain.rounding import round_half_away_from_zero
from isekai_oracle.floors.keyed_rng import keyed_random

CHAMBER_BASE = 6
CHAMBER_COUNT_MAX = 25
TELEGRAPH_TIER_MAX = 5
DECADE_FLOORS = 10
PERSONAS_PER_DECADE_MAX = 2
PERSONA_ALLOTMENT_KIND = "persona-allotment"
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

# The bravest's will pool (D-BRAVEST). Mirrors `game/floors/local_floor_generator.gd`'s
# offline miniboss; retuning either means retuning both.
MINIBOSS_WILL_MAX_BASE = 60
MINIBOSS_WILL_MAX_PER_FLOOR = 10

# The flat numbers a non-hostile spawn still carries. An ordinary hostile now
# answers to the D-FODDER curves below, but a persona's neutral spawn does not:
# D-FODDER is about what the descent throws at the player, and a persona is
# someone to talk to rather than a difficulty dial.
HOSTILE_HP_MAX_DEFAULT = 100
HOSTILE_STRIKE_POWER_DEFAULT = 12
HEAL_ON_KILL_DEFAULT = 1.0

# The boss cadence (D-CADENCE): a boss on every tenth floor from ten on, a
# miniboss event on the fives between. Floor zero is the first combat floor,
# not a tenth one, so it never carries a boss.
BOSS_FLOOR_INTERVAL = 10
MINIBOSS_FLOOR_OFFSET = 5

# The literal cadence floor, not every miniboss floor: no deeper bravest triggers a taunt (D-TAUNT).
TAUNT_FLOOR = 5

# The unlock (RFC 0019 A1, D-UNLOCK): a rotation holds wanderers only when the
# run that turned it went past the first boss floor. Arriving on the floor below
# proves the clear, because floor ten's stairs open only once it is clear and the
# body answered "go on" (D-BOTTOM).
UNLOCK_FLOOR = BOSS_FLOOR_INTERVAL

# The lost return (RFC 0019 A2, D-LOST as proposed): how many of the record's
# facts the lost persona carries, by how deep her run went. One from the
# unlock, one more every five floors past it. Record rumors are minted per
# ``lost.facts`` (RFC 0019 A3) and are not capped by the pool, so this clamp is
# tuning only. Tuning, for E1 (#1099).
LOST_FACTS_MIN = 1
LOST_FACTS_MAX = 4
LOST_FLOORS_PER_FACT = 5

# The toughness curve (D-FODDER). The opening floors are deliberately soft --
# flat, telegraph-free, and two chambers longer -- so a new descent is a place
# to learn the verbs rather than a wall. A fodder hostile falls to one plain
# player strike at equal attributes, and a room holds three (RFC 0020 D-ONEHIT).
# From floor five the curve ramps, from a base of its own, to the player's own
# starting 100/12 at the first boss floor and keeps the same slope past it. The
# game also divides a fodder body's XP by the head-count. These mirror
# `game/floors/local_floor_generator.gd`: D-SPLIT lets the two runtimes be
# independent, not divergent, so retuning either means retuning both.
FODDER_FLOOR_MAX = 4
FODDER_HP_MAX = 10
FODDER_STRIKE_POWER = 9
FODDER_EXTRA_CHAMBERS = 2
FODDER_HOSTILES_PER_ROOM = 3
HOSTILE_HP_RAMP_BASE = 30
HOSTILE_HP_MAX_PER_FLOOR = 70 / 6
HOSTILE_STRIKE_POWER_PER_FLOOR = 3 / 6

# The attribute curve (RFC 0012 A2). A generated body's six attributes centre on
# this base, flat through the fodder band and then rising on the same ramp as
# the toughness curve. ``ATTRIBUTE_BASE`` is the balance sim's
# ``NEUTRAL_ATTRIBUTE_VALUE`` and the game's ``ActorAttributes.NEUTRAL`` (a
# parity test holds the first; B3, #696, re-types these in the game's offline
# floor mirror). Whole numbers: the contract's attribute scale is integral.
ATTRIBUTE_BASE = 50
ATTRIBUTE_PER_FLOOR = 1
BOSS_ATTRIBUTE_LIFT = 15

# The heal ramp (D-HEAL): a kill restores the whole bar while the floors are
# fodder, half of it once the curve bites, and a quarter on a boss floor.
HEAL_ON_KILL_FODDER = 1.0
HEAL_ON_KILL_DEEP = 0.5
HEAL_ON_KILL_BOSS = 0.25

# The defeat shares (D-DEFEATPAY, proposal): a defeat refunds this share of
# each pool's max, as (body, mana). Two tiers only: every non-boss floor,
# fodder included, takes the non-boss pair. The boss pair is an E1 (#989)
# placeholder, not a product ruling. Mirrors
# `game/floors/local_floor_generator.gd` and
# `contract/fixtures/pool_on_defeat/01_vectors.json`; a retune edits the
# constant, its GDScript twin, and regenerates the vector file.
POOL_ON_DEFEAT_NON_BOSS: tuple[float, float] = (0.25, 0.15)
POOL_ON_DEFEAT_BOSS: tuple[float, float] = (0.125, 0.075)

# How long a cleared floor stays cleared, in the game's clock ticks (D-ASCENT):
# the shipped 300 seconds at one tick per nominal millisecond (RFC 0009's
# `BASE_INTERVAL_TICKS = 700` per 700 ms action). A flat constant for the same
# reason as the three above: B5 owns the pressure curve that makes this shorten
# with depth, and a function of `floor` that ignores `floor` would read as one
# that had already been tuned.
RESPAWN_AFTER_TICKS_DEFAULT = 300_000

# A tick is one nominal millisecond, so a stored document's legacy seconds carry
# over exactly rather than being reset to the default.
TICKS_PER_LEGACY_SECOND = 1000


def chamber_count(floor: int) -> int:
    """Rooms besides the entry. The boss and checkpoint relabel two of these.

    Capped like every other curve: uncapped, a room graph this large is the
    O(n^2) candidate list ``layout._loop_edges`` builds, which an
    unauthenticated caller could otherwise drive arbitrarily high.
    """
    return min(CHAMBER_BASE + floor // 2, CHAMBER_COUNT_MAX)


def effective_chamber_count(floor: int) -> int:
    """``chamber_count`` plus the fodder band's two extra chambers (D-FODDER).

    The one curve here that is deliberately not monotonic: floor five takes the
    two back. They are a teaching space, not a difficulty dial -- by then the
    roster curve is what should be growing, not the floor plan.
    """
    bonus = FODDER_EXTRA_CHAMBERS if is_fodder_floor(floor) else 0
    return chamber_count(floor) + bonus


def is_fodder_floor(floor: int) -> bool:
    """Whether ``floor`` is in the opening band that stays flat and readable (D-FODDER)."""
    return floor <= FODDER_FLOOR_MAX


def is_boss_floor(floor: int) -> bool:
    """Whether ``floor`` ends in a boss (D-CADENCE). Floor numbering is literal and zero-based."""
    return floor > 0 and floor % BOSS_FLOOR_INTERVAL == 0


def is_miniboss_floor(floor: int) -> bool:
    """Whether ``floor`` is the halfway mark that may carry a miniboss event (D-CADENCE)."""
    return floor % BOSS_FLOOR_INTERVAL == MINIBOSS_FLOOR_OFFSET


def is_test_floor(floor: int) -> bool:
    """Whether ``floor`` is a boss or a miniboss floor, where a crossing banks nothing.

    D-CADENCE places the boss and miniboss floors; RFC 0017 D-TESTFLOOR
    (proposal, not yet in ARCHITECTURE.md) makes them tests of what a player
    already holds. Every floor five modulo ten counts, whether or not its
    miniboss event rolled.
    """
    return is_boss_floor(floor) or is_miniboss_floor(floor)


def boss_floor_below(floor: int) -> int | None:
    """The next boss floor after a miniboss floor, or ``None`` off the cadence (D-CADENCE).

    Floor five's is floor ten, fifteen's is twenty, and so on -- always the
    fixed gap between a miniboss floor and the boss floor that follows it.
    """
    if not is_miniboss_floor(floor):
        return None
    return floor + (BOSS_FLOOR_INTERVAL - MINIBOSS_FLOOR_OFFSET)


def hostile_hp_max(floor: int) -> int:
    """How much damage an ordinary hostile on ``floor`` takes before it falls (D-FODDER)."""
    if is_fodder_floor(floor):
        return FODDER_HP_MAX
    return HOSTILE_HP_RAMP_BASE + round_half_away_from_zero(HOSTILE_HP_MAX_PER_FLOOR * _ramp(floor))


def hostile_strike_power(floor: int) -> int:
    """What one ordinary hostile's strike takes off the player on ``floor`` (D-FODDER)."""
    return FODDER_STRIKE_POWER + round_half_away_from_zero(HOSTILE_STRIKE_POWER_PER_FLOOR * _ramp(floor))


def hostile_telegraph_tier(floor: int) -> int:
    """Flat zero through the fodder band, then the roster curve (D-FODDER).

    A fodder hostile is readable by construction: the opening floors are where
    the player learns what a wind-up looks like, so they have none to misread.
    """
    return 0 if is_fodder_floor(floor) else telegraph_tier(floor)


def heal_on_kill(floor: int) -> float:
    """The share of max HP a credited kill restores on ``floor`` (D-HEAL)."""
    if is_fodder_floor(floor):
        return HEAL_ON_KILL_FODDER
    return HEAL_ON_KILL_BOSS if is_boss_floor(floor) else HEAL_ON_KILL_DEEP


def pool_on_defeat(floor: int) -> tuple[float, float]:
    """The (body, mana) shares of each pool's max a defeat refunds on ``floor`` (D-DEFEATPAY)."""
    return POOL_ON_DEFEAT_BOSS if is_boss_floor(floor) else POOL_ON_DEFEAT_NON_BOSS


def _ramp(floor: int) -> int:
    """How many floors past the fodder band ``floor`` stands; zero inside it."""
    return max(0, floor - FODDER_FLOOR_MAX)


def attribute_base(floor: int) -> int:
    """The attribute value an ordinary body on ``floor`` centres on (RFC 0012 A2): neutral through the fodder band."""
    return ATTRIBUTE_BASE + ATTRIBUTE_PER_FLOOR * _ramp(floor)


def boss_attribute_base(floor: int) -> int:
    """The boss's attribute base: its floor's, lifted, so the boss out-reads its floor here too."""
    return attribute_base(floor) + BOSS_ATTRIBUTE_LIFT


def telegraph_tier(floor: int) -> int:
    """How readable a hostile's wind-up is; higher is faster, so harder to react to."""
    return min(floor // 3, TELEGRAPH_TIER_MAX)


def boss_telegraph_tier(floor: int) -> int:
    """Deliberately uncapped relative to the roster: the boss always out-reads its floor."""
    return telegraph_tier(floor) + 1


def hostiles_per_room(floor: int) -> int:
    """Three on a fodder floor, then one from floor five, stepping on the floor after each fifth (6, 11, 16, ...).

    Past the fodder band a multiple of five keeps the count of the floor before it, so it never doubles on a boss
    or miniboss floor. Floor five is the exception: it drops from the fodder crowd back to one.
    """
    if is_fodder_floor(floor):
        return FODDER_HOSTILES_PER_ROOM
    return 1 + max(0, floor - 1) // 5


def decade_of(floor: int) -> int:
    """The ten-floor decade a floor belongs to: floors 0-9 are decade 0."""
    return floor // DECADE_FLOORS


def persona_floors(seed: int, rotation: int, decade: int) -> frozenset[int]:
    """The floors of one decade that hold a persona: 0 to PERSONAS_PER_DECADE_MAX of them.

    One keyed stream per ``(seed, rotation, decade)`` draws the count first,
    then the distinct floors. Draw order is part of the contract: future draws
    append only.
    """
    first = decade * DECADE_FLOORS
    rng = keyed_random(seed, first, PERSONA_ALLOTMENT_KIND, f"r{rotation}:d{decade}")
    count = rng.randint(0, PERSONAS_PER_DECADE_MAX)
    return frozenset(rng.sample(range(first, first + DECADE_FLOORS), count))


def clears_unlock(deepest: int) -> bool:
    """Whether a run whose deepest floor is ``deepest`` cleared ``UNLOCK_FLOOR`` (it arrived on the floor below)."""
    return deepest > UNLOCK_FLOOR


def lost_fact_count(deepest: int) -> int:
    """How many record facts the lost persona of a run whose deepest floor is ``deepest`` carries.

    Pure and monotone non-decreasing in ``deepest``, clamped to
    ``LOST_FACTS_MIN..LOST_FACTS_MAX``: 11 to 15 carry one, 16 to 20 two, 21 to
    25 three, and 26 on four.
    """
    grown = LOST_FACTS_MIN + max(0, deepest - UNLOCK_FLOOR - 1) // LOST_FLOORS_PER_FACT
    return min(grown, LOST_FACTS_MAX)


def _inhabited(rotation: int, *, admitted: bool) -> bool:
    """Rotation zero is never inhabited; a later rotation only when its turning run admitted it."""
    return admitted and rotation >= 1


def persona_count(seed: int, rotation: int, floor: int, *, admitted: bool) -> int:
    """1 if this floor is one of its decade's persona floors and the rotation is admitted, else 0.

    Floors are distinct, so a floor never holds two from one allotment. A floor
    may hold none, and every floor of rotation zero or of a rotation that is not
    ``admitted`` holds none. Pure in ``(seed, rotation, floor, admitted)``: no
    state is read.
    """
    if not _inhabited(rotation, admitted=admitted):
        return 0
    return int(floor in persona_floors(seed, rotation, decade_of(floor)))


def kin_headroom(seed: int, rotation: int, decade: int, *, admitted: bool) -> int:
    """How many kin (``add_standing``) the decade may still take: its budget less its base draw, or 0 if not inhabited.

    So base plus kin never exceeds ``PERSONAS_PER_DECADE_MAX`` on a decade built
    under this rule.
    """
    if not _inhabited(rotation, admitted=admitted):
        return 0
    return PERSONAS_PER_DECADE_MAX - len(persona_floors(seed, rotation, decade))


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


def miniboss_will_max(floor: int) -> int:
    """The figure a social verb depletes to best the bravest without a strike (D-BRAVEST)."""
    return MINIBOSS_WILL_MAX_BASE + MINIBOSS_WILL_MAX_PER_FLOOR * floor
