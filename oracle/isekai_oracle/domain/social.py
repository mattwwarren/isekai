"""Who taught what, read off one Event. Pure functions, no I/O (mirrors ``domain/credit.py``).

Two jobs. The first is deciding whether an event is a *teaching*: a social verb
that landed, against a persona-backed body or floor five's bravest, and broke it into a state that
leaves the square willing rather than gone. The second is the join between the
two id spaces the two processes speak -- Godot names a body ``npc:<persona_id>``
so a dying actor can be traced back to the persona the floor document named,
and nothing else on the wire carries that link.

The same two questions are asked of a third id space, ``enemy:miniboss:<event_id>``:
whether a social verb bested floor five's bravest (D-TAUNT), and which floor
event the bravest stood for.

One more question reads the same prefixes: which bodies may call the model for
a skill at all (``invention_withheld_kind``, #869) -- only a player and the boss.
A level-up offer asks it a stricter way (``offer_withheld_kind``, #879): only a
player levels up, so the boss is refused there.
"""

from __future__ import annotations

from isekai_oracle.contract.common import Outcome, SocialBreakState
from isekai_oracle.contract.event import Event
from isekai_oracle.domain.credit import SOCIAL_VERBS

BESTED_BREAK_STATES = frozenset({SocialBreakState.YIELD, SocialBreakState.FOLLOW})
"""The two breaks that leave the target bested rather than gone.

A square that fled, betrayed, or was merely emptied of what it knew is not
bested in the sense either question that reads this constant cares about: it
is gone, or it is fighting someone else. Yielding and following are the two
outcomes where the body is still there and now compliant -- shared by
``detect_taught_break`` (is there a persona left to teach) and
``social_bests_miniboss`` (did floor five's bravest go down), so the reward
and the taunt (RFC 0008 A3, A4) read one definition of "bested" rather than
two sets with the same members that could drift apart.
"""

NPC_ACTOR_PREFIX = "npc:"
PLAYER_ACTOR_PREFIX = "player:"
"""Mirrors ``game/floors/floor_spawner.gd``'s own: every player body is ``player:<peer_id>``."""
PERSONA_ID_PREFIX = "persona:"
MINIBOSS_ACTOR_PREFIX = "enemy:miniboss:"
"""Mirrors ``game/floors/floor_spawner.gd``'s own: the bravest is ``enemy:miniboss:<event_id>``."""
ENEMY_ACTOR_PREFIX = "enemy:"
"""Mirrors ``game/floors/floor_spawner.gd``'s own: hostile bodies are ``enemy:<...>``."""
BOSS_ACTOR_ID = "enemy:boss"
"""Mirrors ``game/floors/floor_spawner.gd``'s own ``BOSS_ACTOR_ID``: the one hostile that invents skills (#869)."""
UNIDENTIFIED_ACTOR_PREFIX = "actor:"
"""Mirrors ``game/actors/actor.gd`` ``_ready()``: a body that reaches the tree without an ``actor_id``
is named ``actor:<instance_id>``. It is an unidentified body."""

# The kinds ``invention_withheld_kind`` returns: a closed set of five, so its once-per-kind log is bounded.
# ``offer_withheld_kind`` adds ``boss`` to it: a closed set of six.
# ``ACTOR_KIND_PLAYER`` is the sender-kind label for an admitted player (#883), where a
# sender's kind is wanted although the player is not withheld; it is never a withheld kind.
ACTOR_KIND_MINIBOSS = "miniboss"
ACTOR_KIND_ENEMY = "enemy"
ACTOR_KIND_NPC = "npc"
ACTOR_KIND_UNIDENTIFIED = "unidentified"
ACTOR_KIND_OTHER = "other"
ACTOR_KIND_BOSS = "boss"
ACTOR_KIND_PLAYER = "player"

_WITHHELD_PREFIX_KINDS = (
    # The miniboss before the generic enemy prefix: ``enemy:miniboss:`` sits under ``enemy:``.
    (MINIBOSS_ACTOR_PREFIX, ACTOR_KIND_MINIBOSS),
    (ENEMY_ACTOR_PREFIX, ACTOR_KIND_ENEMY),
    (NPC_ACTOR_PREFIX, ACTOR_KIND_NPC),
    (UNIDENTIFIED_ACTOR_PREFIX, ACTOR_KIND_UNIDENTIFIED),
)


def is_player_actor(actor: str) -> bool:
    """True when ``actor`` is a player body. A positive prefix test: an unknown prefix is a non-player (#860)."""
    return actor.startswith(PLAYER_ACTOR_PREFIX)


def learns_by_watching(actor: str) -> bool:
    """True when ``actor`` folds an event it merely watched into its own windows.

    Only an NPC does (D-NPC): it detects motifs on events within its perception
    range. A player or an enemy that watched an event did not play it, and
    folding it in let a player score an enemy's strikes as its own (#773).
    """
    return actor.startswith(NPC_ACTOR_PREFIX)


def is_hostile_or_npc(actor: str) -> bool:
    """True for an ``enemy:`` or ``npc:`` body, which the miner never reads (#773).

    A negative test on purpose: an id with no known prefix is treated as a
    mineable body. The authority always prefixes production ids
    (``player:<peer>``, ``enemy:...``, ``npc:...``), so the test is exact there;
    a mined motif is world-wide, so what it must keep out is a hostile's or an
    NPC's habits becoming one.
    """
    return actor.startswith((ENEMY_ACTOR_PREFIX, NPC_ACTOR_PREFIX))


def is_non_boss_hostile(actor: str) -> bool:
    """True for an ``enemy:`` id other than ``enemy:boss``, a miniboss included: a body never owed a grant.

    Only the boss of the hostiles invents (#869), and the game applies a skill
    only to a player or the boss, so the link has no skill to hand any other
    hostile. Ordinary floor hostiles are ``enemy:room:<r>:<s>:<i>``, the same id
    on every run, so a skill row granted to one before that gate would be
    resent by every event naming it, until the game's ``SkillLedger``
    synchronizer reported ``Synchronizer delta bigger than MTU``.

    An exact test, not derived from ``invention_withheld_kind``: that gate also
    withholds ``npc:``, ``actor:`` and unknown ids, and this one deliberately
    does not. D-NPC has NPCs accruing proficiency, so whether an NPC's old rows
    should reach the game is a separate question, left as it was. The
    ``refresh.skills`` push reads the same rows but only for the bodies a
    ``hello`` names, which are player bodies, so it needs no filter here.
    """
    return actor.startswith(ENEMY_ACTOR_PREFIX) and actor != BOSS_ACTOR_ID


def invention_withheld_kind(actor: str) -> str | None:
    """``None`` when ``actor`` may call the model for a skill; otherwise the kind of id that may not.

    An ALLOWLIST that fails closed (#869): only ``player:<peer>`` (a non-empty
    peer part) and exactly ``enemy:boss`` may, by any path: a tracker crossing,
    an evolution or a teaching. Everything else is refused, including an id the
    oracle has never seen. Not ``is_hostile_or_npc``, which is a denylist on
    purpose for its own readers (the miner and the window trim, D-NPC / #773)
    and would admit every id it does not list. Production ids are NOT always
    prefixed: ``game/actors/actor.gd`` ``_ready()`` names a body that reached
    the tree without an id ``actor:<instance_id>``, an unidentified body that
    must not invent. The boss is an exact match (``enemy:boss:2`` is an enemy),
    and a player id is matched as sent, with no case-folding or trimming.

    The result is the once-per-kind log key, a closed set: miniboss, enemy,
    npc, unidentified, other.
    """
    if actor == BOSS_ACTOR_ID:
        return None
    if actor.startswith(PLAYER_ACTOR_PREFIX) and len(actor) > len(PLAYER_ACTOR_PREFIX):
        return None
    for prefix, kind in _WITHHELD_PREFIX_KINDS:
        if actor.startswith(prefix):
            return kind
    return ACTOR_KIND_OTHER


def offer_withheld_kind(actor: str) -> str | None:
    """``None`` when ``actor`` may ask for a level-up offer; otherwise the kind of id that may not (#879).

    ``invention_withheld_kind`` less the boss: the boss may invent a skill, but
    it never levels up, so an offer asked for in its name is a fault, and is
    its own kind, ``boss``, apart from the five ``invention_withheld_kind``
    returns. That leaves ``player:<peer>`` (a non-empty peer part) as the only
    admitted shape, on the same fail-closed allowlist rather than a second
    spelling of it.

    The result is the once-per-kind log key, a closed set: miniboss, enemy,
    npc, unidentified, other, boss.
    """
    if actor == BOSS_ACTOR_ID:
        return ACTOR_KIND_BOSS
    return invention_withheld_kind(actor)


def detect_taught_break(event: Event) -> SocialBreakState | None:
    """The break state ``event`` taught, or ``None`` if it taught nothing.

    Keyed off ``ctx.social_break`` rather than ``ctx.target_will_pct``: the ctx
    is snapshotted before the verb applies, so the breaking event's own will
    percentage is the pre-damage figure, and soothe reaches ``follow`` without
    spending will at all. The game stamps the state it already knows.

    Two bodies can teach: a persona, and floor five's bravest (D-BRAVEST,
    RFC 0008 A3). Which one it was is the caller's question -- the two resolve
    their teacher through different halves of the floor document.
    """
    state = event.ctx.social_break
    if state is None or state not in BESTED_BREAK_STATES:
        return None
    if event.verb not in SOCIAL_VERBS or event.outcome is not Outcome.SUCCESS:
        return None
    if persona_id_from_actor(event.target) is None and miniboss_event_id_from_actor(event.target) is None:
        return None
    return state


def social_bests_miniboss(event: Event) -> bool:
    """True when ``event`` is the social verb that bested a miniboss (D-TAUNT, D-SOCIAL).

    "Bested" is ``BESTED_BREAK_STATES`` -- ``yield`` or ``follow`` -- not all
    five ``SocialBreakState``s: ``flee``, ``extract`` and ``betray`` leave the
    bravest gone or still fighting, and fire nothing here. Which floor counts is
    the caller's question, not this one's.
    """
    if event.ctx.social_break not in BESTED_BREAK_STATES:
        return False
    if event.verb not in SOCIAL_VERBS or event.outcome is not Outcome.SUCCESS:
        return False
    return miniboss_event_id_from_actor(event.target) is not None


def miniboss_event_id_from_actor(actor: str | None) -> str | None:
    """The floor event behind a miniboss's actor id, or ``None`` for anybody who is not one.

    The game names the bravest after the ``FloorEvent`` it stands for, so this
    is the join back to the floor document, the way ``persona_id_from_actor``
    is for a persona.
    """
    if actor is None or not actor.startswith(MINIBOSS_ACTOR_PREFIX):
        return None
    return actor.removeprefix(MINIBOSS_ACTOR_PREFIX) or None


def persona_id_from_actor(actor: str | None) -> str | None:
    """The persona behind an actor id, or ``None`` for anybody who is not one.

    ``Arena`` mints ``npc:<persona_id>`` for a persona-backed spawn and falls
    back to a room-derived id for an anonymous one, so the ``persona:`` prefix
    is what tells the two apart -- a bare ``npc:`` prefix is not enough.
    """
    if actor is None or not actor.startswith(NPC_ACTOR_PREFIX):
        return None
    persona_id = actor.removeprefix(NPC_ACTOR_PREFIX)
    return persona_id if persona_id.startswith(PERSONA_ID_PREFIX) else None


def actor_from_persona_id(persona_id: str) -> str:
    """The exact reverse of ``persona_id_from_actor``.

    Needed wherever a persona has to be looked up under the raw actor id the
    motif engine writes its rows under -- an NPC accrues crossed motifs the
    same way a player does (D-NPC), keyed by whatever string the Event carried.
    """
    return f"{NPC_ACTOR_PREFIX}{persona_id}"
