"""The world's answer to a wipe, derived from the dead run's record (RFC 0013 A4).

Proposal D-ANSWER (and D-KILLS for the figures it reads), not yet in
ARCHITECTURE.md. The record's ``weighted_kills`` (A3) say how the run killed;
the answer is the world's reply to that, a stored-only rotation move
(``contract.rotation.Answer``) that no model ever offers:

* ``verb`` is the dominant killing verb: every floor's weight summed, in
  integer milli-units (``run_record.KILL_WEIGHT_SCALE``) so float noise cannot
  flip a tie, and a tie broken by verb name ascending;
* ``attribute`` opposes that verb's governing attribute in the contract's
  opposition table (``domain.credit.GOVERNING_VERBS``, then
  ``contract.opposition``), the first governing attribute with a row;
  a verb none of whose attributes has a row gives no answer;
* ``strength`` is the verb's share of every kill, bucketed by
  ``ANSWER_SHARE_FIRM`` and ``ANSWER_SHARE_STRONG``;
* ``damage_type`` is present only when the top type's weight is at least
  ``ANSWER_TYPE_DOMINANCE`` of every kill, and is never null.

The weights are already capped by the A3 fold (``KILL_OVERKILL_CAP``), so this
module never re-caps. A verb or type key outside the vocabulary (a hand-written
record: ``run_record.load`` checks only the shape) is skipped, never raised on.

One answer slot per world. A fresh derivation replaces the previous answer
whole; with none, the previous is carried as the same move one strength step
weaker, and dropped at zero (``next_answer``). ``floors.turn`` calls this at a
run's death close and stores the result. A floor generated afterward in that
rotation, floor 0 included, applies it under ``ISEKAI_SPAWN_ATTRIBUTES``
(RFC 0013 A5): its chambers' archetypes tilt toward the answered attribute,
and its hostiles and boss gain that attribute and, typed, that resistance
(``roster.generate_roster``, ``stat_block.apply_answer``).

Pure: no I/O, no model call (D-LLM), no service import.
"""

from __future__ import annotations

from dataclasses import dataclass

from isekai_oracle.contract import opposition
from isekai_oracle.contract.common import DamageType, Verb
from isekai_oracle.contract.rotation import ANSWER_STRENGTH_MAX, ANSWER_STRENGTH_MIN, Answer
from isekai_oracle.domain.credit import GOVERNING_VERBS
from isekai_oracle.domain.run_record import KILL_WEIGHT_SCALE, RunRecord, weighted_kills

ANSWER_SHARE_FIRM = 0.5
"""The dominant verb's share of every kill at or above which an answer is strength 2 (tuning; E1 retunes it).

Below it the answer is ``ANSWER_STRENGTH_MIN``. A derivation constant, not
contract: the contract holds only the 1 to 3 clamp (``contract/rotation.py``).
"""

ANSWER_SHARE_STRONG = 0.75
"""The dominant verb's share at or above which an answer is ``ANSWER_STRENGTH_MAX`` (tuning, as the firm one)."""

ANSWER_TYPE_DOMINANCE = 0.5
"""The top damage type's share of every kill at or above which the answer carries it (tuning).

Every kill, typed or not, is the denominator, so dominant untyped kills leave
the answer untyped.
"""


@dataclass(frozen=True, slots=True)
class SettledAnswer:
    """The answer a wipe stores, and whether it was carried (decayed) rather than freshly derived."""

    answer: Answer
    carried: bool


def derive_answer(record: RunRecord) -> Answer | None:
    """The answer ``record``'s kills call for, or ``None`` with no kills or no opposing attribute for the top verb."""
    verbs, types = _milli_totals(record)
    total = sum(verbs.values())
    if total <= 0:
        return None
    verb = _top(verbs)
    attribute = _opposing_for_verb(verb)
    if attribute is None:
        return None
    document: dict[str, object] = {
        "op": "answer",
        "verb": verb.value,
        "attribute": attribute,
        "strength": _strength(verbs[verb] / total),
    }
    if types:
        damage_type = _top(types)
        if types[damage_type] / total >= ANSWER_TYPE_DOMINANCE:
            document["damage_type"] = damage_type.value
    # Validated, not constructed: an explicit ``damage_type=None`` is refused, and ``attribute`` is a Literal.
    return Answer.model_validate(document)


def decay_answer(previous: Answer) -> Answer | None:
    """``previous`` one strength step weaker, all else unchanged; ``None`` once it would fall below the clamp."""
    strength = previous.strength - 1
    if strength < ANSWER_STRENGTH_MIN:
        return None
    return previous.model_copy(update={"strength": strength})


def next_answer(record: RunRecord | None, previous: Answer | None) -> SettledAnswer | None:
    """The answer the new rotation stores: a fresh derivation whole, else the decayed previous, else ``None``.

    ``record`` of ``None`` is a record that could not be read: nothing to
    derive from, so the previous decays.
    """
    derived = None if record is None else derive_answer(record)
    if derived is not None:
        return SettledAnswer(answer=derived, carried=False)
    decayed = None if previous is None else decay_answer(previous)
    return None if decayed is None else SettledAnswer(answer=decayed, carried=True)


def _milli_totals(record: RunRecord) -> tuple[dict[Verb, int], dict[DamageType, int]]:
    """Each verb's and each type's weight summed across floors, in milli-units; keys outside the vocabulary skipped."""
    verbs: dict[Verb, int] = {}
    types: dict[DamageType, int] = {}
    known_verbs = {verb.value: verb for verb in Verb}
    known_types = {damage_type.value: damage_type for damage_type in DamageType}
    for entry in weighted_kills(record).values():
        for name, weight in entry["verbs"].items():
            if name in known_verbs:
                verb = known_verbs[name]
                verbs[verb] = verbs.get(verb, 0) + round(weight * KILL_WEIGHT_SCALE)
        for name, weight in entry["types"].items():
            if name in known_types:
                damage_type = known_types[name]
                types[damage_type] = types.get(damage_type, 0) + round(weight * KILL_WEIGHT_SCALE)
    return verbs, types


def _top[Key: (Verb, DamageType)](weights: dict[Key, int]) -> Key:
    """The heaviest key, a tie broken by name ascending, whatever order the dict was built in."""
    return min(weights, key=lambda key: (-weights[key], key.value))


def _strength(share: float) -> int:
    if share >= ANSWER_SHARE_STRONG:
        return ANSWER_STRENGTH_MAX
    if share >= ANSWER_SHARE_FIRM:
        return ANSWER_STRENGTH_MIN + 1
    return ANSWER_STRENGTH_MIN


def _opposing_for_verb(verb: Verb) -> str | None:
    """The attribute opposing ``verb``'s first governing attribute that has a row in the opposition table."""
    for governing, governed in GOVERNING_VERBS.items():
        if verb in governed:
            opposing = opposition.opposing_attribute(governing)
            if opposing is not None:
                return opposing
    return None
