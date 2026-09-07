"""Who taught what, read off one Event. Pure functions, no I/O (mirrors ``domain/credit.py``).

Two jobs. The first is deciding whether an event is a *teaching*: a social verb
that landed, against a persona-backed body, and broke it into a state that
leaves the square willing rather than gone. The second is the join between the
two id spaces the two processes speak -- Godot names a body ``npc:<persona_id>``
so a dying actor can be traced back to the persona the floor document named,
and nothing else on the wire carries that link.
"""

from __future__ import annotations

from isekai_oracle.contract.common import Outcome, SocialBreakState, Verb
from isekai_oracle.contract.event import Event

SOCIAL_VERBS = frozenset({Verb.PERSUADE, Verb.INTIMIDATE, Verb.DECEIVE, Verb.SOOTHE})

TEACHING_BREAK_STATES = frozenset({SocialBreakState.YIELD, SocialBreakState.FOLLOW})
"""The two breaks that leave somebody to learn from.

A square that fled, betrayed, or was merely emptied of what it knew is not
teaching anyone: it is gone, or it is fighting someone else. Yielding and
following are the two outcomes where the body is still there and now willing.
"""

NPC_ACTOR_PREFIX = "npc:"
PERSONA_ID_PREFIX = "persona:"


def detect_taught_break(event: Event) -> SocialBreakState | None:
    """The break state ``event`` taught, or ``None`` if it taught nothing.

    Keyed off ``ctx.social_break`` rather than ``ctx.target_will_pct``: the ctx
    is snapshotted before the verb applies, so the breaking event's own will
    percentage is the pre-damage figure, and soothe reaches ``follow`` without
    spending will at all. The game stamps the state it already knows.
    """
    state = event.ctx.social_break
    if state is None or state not in TEACHING_BREAK_STATES:
        return None
    if event.verb not in SOCIAL_VERBS or event.outcome is not Outcome.SUCCESS:
        return None
    if persona_id_from_actor(event.target) is None:
        return None
    return state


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
