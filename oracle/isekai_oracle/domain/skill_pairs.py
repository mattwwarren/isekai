"""Which pairs of held skills one event pairs up, for the fuse count (RFC 0015 A5, proposal D-FUSE). Pure, no I/O.

A level-up may offer two held skills for a fusion once they have been paired
``skill_progress.FUSE_PAIR_COUNT`` times. An event pairs two skills by any of
three signals, and a pair counts once per event however many signals name it:

1. **Same resolution.** Both ids are in the event's ``skills_fired``: the
   authority fired them together.
2. **Infused type.** The event's ``ctx.infused_type`` is a damage type, a skill
   that fired is paired with every other held skill that carries a simple
   effect of that type, fired or not. The type is what links them.
3. **Chain link.** A held skill carries a chain effect (``from``, ``to``,
   ``window_turns``). It fired on a ``from`` verb earlier in the window, and
   another held skill fires on the ``to`` verb one to ``window_turns`` of the
   body's own turns later. Both events need an ``actor_turn``: an unstamped
   event has an unknown turn position and counts nothing (the contract's
   own rule for a legacy event). Only the chain skill's own ``skills_fired``
   counts on the ``from`` event; another skill that merely fired on that verb
   does not link.

A pair a fusion could never offer is not counted: a pair where either skill is
in the other's lineage, or both were granted from one motif (a fire credits
every skill of the motif, so they would co-fire trivially). The same predicate,
``structurally_fusable``, is applied again when an offer is listed and when a
pick is vetted.

The stored pair is canonical: the elder first, by ``(granted_at, id)``.
"""

from __future__ import annotations

from collections import Counter
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from datetime import datetime
from itertools import combinations
from typing import Any

from isekai_oracle.contract.effect import ChainEffect, SimpleEffect
from isekai_oracle.contract.event import Event
from isekai_oracle.contract.skill import Skill


@dataclass(frozen=True, slots=True)
class HeldSkill:
    """What the pair derivation needs of one held skill, read off its row and its document."""

    id: str
    motif_id: str
    granted_at: datetime
    lineage: tuple[str, ...] = ()
    damage_types: frozenset[str] = frozenset()
    """The ``damage_type`` of each of its simple effects that carries one."""
    chains: tuple[tuple[str, str, int], ...] = ()
    """``(from_verb, to_verb, window_turns)`` of each of its chain effects."""


def held_from_document(skill_id: str, motif_id: str, granted_at: datetime, document: Mapping[str, Any]) -> HeldSkill:
    """Build a ``HeldSkill`` from a stored row's columns and its ``skill_json`` document.

    Columns rather than a ``GrantedSkill``: this module is pure and imports no model.
    """
    skill = Skill.model_validate(document)
    damage_types = frozenset(
        str(effect.damage_type)
        for effect in skill.effects
        if isinstance(effect, SimpleEffect) and effect.damage_type is not None
    )
    chains = tuple(
        (str(effect.from_), str(effect.to), effect.window_turns)
        for effect in skill.effects
        if isinstance(effect, ChainEffect)
    )
    return HeldSkill(
        id=skill_id,
        motif_id=motif_id,
        granted_at=granted_at,
        lineage=tuple(skill.lineage),
        damage_types=damage_types,
        chains=chains,
    )


def canonical_pair(first: HeldSkill, second: HeldSkill) -> tuple[str, str]:
    """The pair's ``(elder, younger)`` ids: the earlier ``granted_at`` first, a tie broken by id."""
    elder, younger = sorted((first, second), key=lambda skill: (skill.granted_at, skill.id))
    return (elder.id, younger.id)


def structurally_fusable(first: HeldSkill, second: HeldSkill) -> bool:
    """Whether the pair could ever be fused: neither is in the other's lineage and they do not share a motif."""
    if first.id in second.lineage or second.id in first.lineage:
        return False
    return first.motif_id != second.motif_id


def pairs_for_event(event: Event, held: Mapping[str, HeldSkill], window: Sequence[Event] = ()) -> set[tuple[str, str]]:
    """The canonical pairs ``event`` contributes to the fuse count, each once.

    ``held`` is the event's actor's skills by id; an id not in it (never granted,
    or granted to somebody else) is ignored. ``window`` is that actor's persisted
    event window, read for the chain signal only.
    """
    fired = [held[skill_id] for skill_id in dict.fromkeys(event.skills_fired) if skill_id in held]
    candidates: set[frozenset[str]] = {frozenset((a.id, b.id)) for a, b in combinations(fired, 2)}
    candidates |= _infused_pairs(event, fired, held)
    candidates |= _chain_pairs(event, fired, held, window)
    pairs: set[tuple[str, str]] = set()
    for ids in candidates:
        first, second = (held[skill_id] for skill_id in sorted(ids))
        if structurally_fusable(first, second):
            pairs.add(canonical_pair(first, second))
    return pairs


def _infused_pairs(event: Event, fired: Sequence[HeldSkill], held: Mapping[str, HeldSkill]) -> set[frozenset[str]]:
    """Each fired skill with every other held skill that carries a simple effect of the event's infused type."""
    infused = event.ctx.infused_type
    if infused is None:
        return set()
    return {
        frozenset((skill.id, other.id))
        for skill in fired
        for other in held.values()
        if other.id != skill.id and str(infused) in other.damage_types
    }


def _chain_pairs(
    event: Event, fired: Sequence[HeldSkill], held: Mapping[str, HeldSkill], window: Sequence[Event]
) -> set[frozenset[str]]:
    """Each chain skill whose ``from`` fired inside its window, paired with every other skill fired here on ``to``."""
    if event.actor_turn is None:
        return set()
    earlier = [
        prior
        for prior in window
        if prior.actor == event.actor and prior.id != event.id and prior.actor_turn is not None
    ]
    pairs: set[frozenset[str]] = set()
    for chain_skill in held.values():
        for from_verb, to_verb, window_turns in chain_skill.chains:
            if str(event.verb) != to_verb:
                continue
            linked = any(
                str(prior.verb) == from_verb
                and chain_skill.id in prior.skills_fired
                and prior.actor_turn is not None
                and 1 <= event.actor_turn - prior.actor_turn <= window_turns
                for prior in earlier
            )
            if linked:
                pairs |= {frozenset((chain_skill.id, other.id)) for other in fired if other.id != chain_skill.id}
    return pairs


def count_pairs(
    events: Sequence[Event], held: Mapping[str, HeldSkill], window: Sequence[Event] = ()
) -> Counter[tuple[str, str]]:
    """The pair counts a batch adds: ``pairs_for_event`` summed over ``events`` in ``(t_ticks, id)`` order."""
    counts: Counter[tuple[str, str]] = Counter()
    for event in sorted(events, key=lambda each: (each.t_ticks, each.id)):
        counts.update(pairs_for_event(event, held, window))
    return counts
