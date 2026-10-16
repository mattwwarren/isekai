"""What the balance sim models of an effect's ``when``, and the round it evaluates one over.

RFC 0012 proposal D-NET, not yet in ARCHITECTURE.md. The stat-level sim varies
exactly five event-context fields from one round to the next:
``MODELED_CONDITION_FIELDS``. A ``when`` that reads only those is evaluated per
simulated round. Every other ``when`` field -- the event fields the sim holds
constant (``distance``, ``enemies_in_range``, ``ms_since_last_verb``,
``telegraph_tier``, ``floor``, ``target_kind``) and every world field -- is
*unmodeled*: the sim cannot say when it holds, so an effect gated on it is
applied always and priced at full.

The sim's evaluator is never handed a world key: a ``RoundContext`` carries
only the five modeled fields, so a world leaf that reached
``evaluate_condition`` would be absent, hence false under every op (``not``
over it true), exactly as the shared condition vectors pin. There is
therefore no event/world split to own on this side.

A leaf module on purpose: ``stats`` and ``fight`` import it, ``check`` and
``skills.budget`` read it, and it imports none of them, so no cycle can form
through it. It names no stat key.
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass
from typing import Any

from isekai_oracle.contract.common import WHEN_CONDITION_FIELDS, Condition, Verb, condition_leaves
from isekai_oracle.contract.effect import AuraEffect, Effect, SimpleEffect
from isekai_oracle.motifs.conditions import evaluate_condition

MODELED_CONDITION_FIELDS: frozenset[str] = frozenset(
    {"hp_pct", "mana_pct", "exhaustion", "target_will_pct", "last_verbs"}
)
"""The ``when`` fields the sim's round state varies; ``test_modeled`` partitions ``WHEN_CONDITION_FIELDS`` with it."""


@dataclass(frozen=True, slots=True)
class RoundContext:
    """The modeled fields of one simulated round, read at the round's start.

    Hashable, so a baseline history is a ``Counter`` of distinct contexts.
    Never coarsened: flooring a percentage would change a ``gt``/``ge``
    verdict. ``target_will_pct`` is ``None`` only where an event has no target,
    which the sim never produces; ``last_verbs`` is most recent first, padded
    with ``None``, as the event contract defines it.
    """

    hp_pct: float
    mana_pct: float
    exhaustion: float
    target_will_pct: float | None
    last_verbs: tuple[Verb | None, ...]

    def as_mapping(self) -> dict[str, Any]:
        """The flat mapping ``evaluate_condition`` reads: the five modeled keys and nothing else.

        ``last_verbs`` is a list of plain strings, as an ``EventCtx`` dumps it:
        a tuple would never ``eq`` a contract list.
        """
        return {
            "hp_pct": self.hp_pct,
            "mana_pct": self.mana_pct,
            "exhaustion": self.exhaustion,
            "target_will_pct": self.target_will_pct,
            "last_verbs": [None if verb is None else str(verb) for verb in self.last_verbs],
        }


def condition_fields(condition: Condition) -> frozenset[str]:
    """Every field a condition's leaves read, at any depth. An empty ``all``/``any`` reads none."""
    return frozenset(leaf.field for leaf in condition_leaves(condition))


def unmodeled_leaf_fields(condition: Condition) -> frozenset[str]:
    """The fields a condition reads that the sim does not vary."""
    return condition_fields(condition) - MODELED_CONDITION_FIELDS


def is_modeled(condition: Condition) -> bool:
    """True when the sim can evaluate every leaf; a leafless condition is modeled (and trivially decided)."""
    return not unmodeled_leaf_fields(condition)


def unmodeled_fields(effects: Sequence[Effect]) -> tuple[str, ...]:
    """The unmodeled ``when`` fields across a skill's simple and aura effects: static, tier-free.

    Sorted, deduped and filtered to ``WHEN_CONDITION_FIELDS``, so it can only
    name a closed-enum field, never a model-authored string. An aura's ``when``
    counts; the aura form itself does not (the sim does not read it either
    way). Chain, convert and shape carry no ``when``.
    """
    names: set[str] = set()
    for effect in effects:
        if isinstance(effect, SimpleEffect | AuraEffect) and effect.when is not None:
            names |= unmodeled_leaf_fields(effect.when)
    return tuple(sorted(names & WHEN_CONDITION_FIELDS))


def evaluate_round(condition: Condition, context: RoundContext) -> bool:
    """The shared evaluator over one round's modeled fields; no second evaluator exists."""
    return evaluate_condition(condition, context.as_mapping())
