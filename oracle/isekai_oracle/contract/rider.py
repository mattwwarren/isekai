"""The rider table, read from the contract (RFC 0014 A1; proposal D-RIDERTABLE, not yet in ARCHITECTURE.md).

``common.json``'s ``$defs/rider`` names, per damage type, the rider a typed blow
or a typed hazard tick attaches to the body it lands on: ``heat`` and ``chill``
an ``attr`` rider on one attribute, ``shock`` a ``delay``; ``dark`` and
``light`` have no row and so no rider. The oracle and the game each read this
one table rather than restating it, so this module holds no copy: it reads the
``const`` through ``validate.load_schema``, called through the module so a test
can doctor the schema it reads.

The oracle uses only the table's keys: whether a type carries a rider at all,
which is what the budget's surcharge (``skills.budget.RIDER_SURCHARGE``) and the
balance check's ``"rider"`` flag (``balance.modeled.RIDER_UNMODELED``) read,
both through ``carries_rider`` (RFC 0014 D-RIDERPRICE, not yet in
ARCHITECTURE.md). The rider's magnitudes are tuning held by the vectors in
``contract/fixtures/rider_vectors/``, which this module never reads, so a
retuned magnitude never reaches the oracle.

Its own module for the reason ``opposition`` is: ``common`` cannot import
``validate`` without a cycle. It imports nothing from ``skills`` or
``balance``, so ``balance`` can read it without importing ``skills``.
"""

from __future__ import annotations

from collections.abc import Mapping
from functools import cache
from types import MappingProxyType

from isekai_oracle.contract import common, validate
from isekai_oracle.contract.common import DamageType
from isekai_oracle.contract.effect import Effect, ShapeEffect, SimpleEffect

RIDER_KIND_ATTR = "attr"
RIDER_KIND_DELAY = "delay"
RIDER_KINDS = frozenset({RIDER_KIND_ATTR, RIDER_KIND_DELAY})
"""The two kinds a row may name: a timed attribute delta, or a pushed-back next action."""
RIDER_ATTRIBUTE_KEY = "attribute"


@cache
def rider_table() -> Mapping[str, Mapping[str, str]]:
    """The table, damage type to rider row, read-only. Raises ``ValueError`` on a malformed row."""
    raw: dict[str, dict[str, str]] = dict(validate.load_schema("common")["$defs"]["rider"]["const"])
    damage_types = {member.value for member in DamageType}
    table: dict[str, Mapping[str, str]] = {}
    for damage_type, row in raw.items():
        if damage_type not in damage_types:
            msg = f"the rider table names {damage_type!r}, which is not one of {sorted(damage_types)}"
            raise ValueError(msg)
        _check_row(damage_type, row)
        table[damage_type] = MappingProxyType(dict(row))
    return MappingProxyType(table)


def has_rider(damage_type: str) -> bool:
    """True when the table has a row for ``damage_type``: the one fact the oracle reads from it."""
    return damage_type in rider_table()


def carries_rider(effect: Effect) -> bool:
    """True for a simple or shape effect whose ``damage_type`` has a rider row.

    An untyped simple effect, and every chain, convert and aura effect (none has
    a ``damage_type``), carries none; so does a ``dark`` or ``light`` one, which
    has no row. The target does not matter: a typed effect on any target
    carries its type's rider.
    """
    return (
        isinstance(effect, SimpleEffect | ShapeEffect)
        and effect.damage_type is not None
        and has_rider(effect.damage_type)
    )


def _check_row(damage_type: str, row: Mapping[str, str]) -> None:
    kind = row.get("kind")
    if kind not in RIDER_KINDS:
        msg = f"the rider table's {damage_type!r} row has kind {kind!r}, which is not one of {sorted(RIDER_KINDS)}"
        raise ValueError(msg)
    attribute = row.get(RIDER_ATTRIBUTE_KEY)
    if kind == RIDER_KIND_ATTR and attribute not in common.ATTRIBUTES:
        msg = (
            f"the rider table's {damage_type!r} attr row names {attribute!r}, which is not one of {common.ATTRIBUTES}"
        )
        raise ValueError(msg)
    if kind == RIDER_KIND_DELAY and RIDER_ATTRIBUTE_KEY in row:
        msg = f"the rider table's {damage_type!r} delay row names an attribute, which a delay rider never carries"
        raise ValueError(msg)
