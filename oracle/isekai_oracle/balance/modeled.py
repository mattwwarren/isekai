"""What the balance sim models of an effect's ``when``, and the round it evaluates one over.

D-NET (ARCHITECTURE.md). The stat-level sim varies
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

Two effect forms are named rather than evaluated: a shape (``"shape"``) and
an effect that carries a rider (``"rider"``, RFC 0014 A1; D-RIDERPRICE, not
yet in ARCHITECTURE.md), which the sim never sees or models.

A leaf module on purpose: ``stats`` and ``fight`` import it, ``check`` and
``skills.budget`` read it, and it imports none of them, so no cycle can form
through it. It names no stat key.
"""

from __future__ import annotations

from collections.abc import Sequence
from dataclasses import dataclass, fields
from typing import Any

from isekai_oracle.contract.common import WHEN_CONDITION_FIELDS, Condition, EffectForm, Verb, condition_leaves
from isekai_oracle.contract.effect import AuraEffect, Effect, ShapeEffect, SimpleEffect
from isekai_oracle.contract.rider import carries_rider
from isekai_oracle.motifs.conditions import evaluate_condition


@dataclass(frozen=True, slots=True)
class RoundContext:
    """The modeled fields of one simulated round, read at the round's start.

    Hashable, so a baseline history is a ``Counter`` of distinct contexts.
    Never coarsened: flooring a percentage would change a ``gt``/``ge``
    verdict. ``target_will_pct`` is ``None`` only where an event has no target,
    which the sim never produces; ``last_verbs`` is most recent first, padded
    with ``None``, as the event contract defines it.

    ``mana_pct`` reads the mana pool only, and since RFC 0015 A1 a skill-less
    fight never draws it (verbs charge the body), so a ``mana_pct`` gate holds
    in a baseline fight only if it holds at a full pool. The body pool has no
    field here: ``body_pct`` is not a legal ``when`` field (RFC 0015 S1).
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
        mapping: dict[str, Any] = {}
        for field in fields(self):
            value = getattr(self, field.name)
            if isinstance(value, tuple):
                value = [None if verb is None else str(verb) for verb in value]
            mapping[field.name] = value
        return mapping


MODELED_CONDITION_FIELDS: frozenset[str] = frozenset(field.name for field in fields(RoundContext))
"""The ``when`` fields the sim's round state varies; ``test_modeled`` partitions ``WHEN_CONDITION_FIELDS`` with it."""


def condition_fields(condition: Condition) -> frozenset[str]:
    """Every field a condition's leaves read, at any depth. An empty ``all``/``any`` reads none."""
    return frozenset(leaf.field for leaf in condition_leaves(condition))


def unmodeled_leaf_fields(condition: Condition) -> frozenset[str]:
    """The fields a condition reads that the sim does not vary."""
    return condition_fields(condition) - MODELED_CONDITION_FIELDS


def is_modeled(condition: Condition) -> bool:
    """True when the sim can evaluate every leaf; a leafless condition is modeled (and trivially decided)."""
    return not unmodeled_leaf_fields(condition)


SHAPE_UNMODELED = EffectForm.SHAPE.value
"""The name a shape effect flags a verdict with (RFC 0012 A7; D-NET in ARCHITECTURE.md).

A code constant, outside ``WHEN_CONDITION_FIELDS``: a shape writes terrain on
a floor and the sim has no position model, so it never sees one.
"""
RIDER_UNMODELED = "rider"
"""The name an effect carrying a rider flags a verdict with (RFC 0014 A1; D-RIDERPRICE, not yet in ARCHITECTURE.md).

A code constant, outside ``WHEN_CONDITION_FIELDS``: a simple or shape effect
whose ``damage_type`` has a row in the contract's rider table
(``contract.rider.carries_rider``) attaches a timed debuff or a delay to what
it lands on, and the sim never models a rider, so the budget prices it in full
(``skills.budget.RIDER_SURCHARGE``) and the verdict says so (D-NET).
"""
UNMODELED_NAMES: frozenset[str] = WHEN_CONDITION_FIELDS | {SHAPE_UNMODELED, RIDER_UNMODELED}
"""Every name an ``unmodeled_fields`` can carry: a closed-enum ``when`` field, the shape or the rider sentinel."""


def unmodeled_form_names(effects: Sequence[Effect]) -> tuple[str, ...]:
    """The sentinels of what the sim never sees by name, sorted: ``"rider"`` and ``"shape"``, or ``()``.

    ``SHAPE_UNMODELED`` when any effect is a shape; ``RIDER_UNMODELED`` when any
    effect carries a rider (RFC 0014 A1), so the default heat shape names both.
    Chain, convert and aura are not named, though the sim does not read them
    either; flagging them would move every recorded ``balance_unmodeled`` rate.
    """
    names: set[str] = set()
    if any(isinstance(effect, ShapeEffect) for effect in effects):
        names.add(SHAPE_UNMODELED)
    if any(carries_rider(effect) for effect in effects):
        names.add(RIDER_UNMODELED)
    return tuple(sorted(names))


def unmodeled_when_fields(effects: Sequence[Effect]) -> tuple[str, ...]:
    """The ``when`` half of ``unmodeled_fields``: closed-enum ``when`` field names only, sorted and deduped.

    An unmodeled leaf of a simple or aura effect's ``when``, filtered to
    ``WHEN_CONDITION_FIELDS``; no form sentinel, so a reader that counts
    condition-unmodeled effects is not moved by a shape or a rider.
    """
    names: set[str] = set()
    for effect in effects:
        if isinstance(effect, SimpleEffect | AuraEffect) and effect.when is not None:
            names |= unmodeled_leaf_fields(effect.when) & WHEN_CONDITION_FIELDS
    return tuple(sorted(names))


def unmodeled_fields(effects: Sequence[Effect]) -> tuple[str, ...]:
    """What the sim cannot model across a skill's effects: static, tier-free.

    Sorted and deduped. Each name is a closed-enum ``when`` field name
    (``unmodeled_when_fields``) or a code-constant form sentinel, ``"shape"``
    (``SHAPE_UNMODELED``) or ``"rider"`` (``RIDER_UNMODELED``), never a
    model-authored string. An aura's ``when`` counts; the aura form itself does
    not (the sim does not read it either way).
    """
    return tuple(sorted({*unmodeled_form_names(effects), *unmodeled_when_fields(effects)}))


def evaluate_round(condition: Condition, context: RoundContext) -> bool:
    """The shared evaluator over one round's modeled fields; no second evaluator exists."""
    return evaluate_condition(condition, context.as_mapping())
