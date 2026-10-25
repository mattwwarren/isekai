"""The opposition table, read from the contract (RFC 0013 proposal D-OPPOSE, not yet in ARCHITECTURE.md).

``common.json``'s ``$defs/opposition`` names, per governing attribute, the
attribute that opposes it: a plain strike's HP damage reads the gap curve
between the attacker's governing attribute and the target's opposing one, and
the rotation ``answer`` derives its ``attribute`` from the same table. The
oracle and the game each read this one table rather than restating it, so this
module holds no copy: it reads the ``const`` through ``validate.load_schema``,
called through the module so a test can doctor the schema it reads.

Its own module because ``common`` cannot import ``validate`` without a cycle,
and the strike (B1, the game's) and the sim (A2) want one cached accessor.
``validate`` imports nothing from here.
"""

from __future__ import annotations

from collections.abc import Mapping
from functools import cache
from types import MappingProxyType

from isekai_oracle.contract import common, validate


@cache
def opposition_table() -> Mapping[str, str]:
    """The table, governing attribute to opposing attribute, read-only. Raises ``ValueError`` on a non-attribute."""
    table: dict[str, str] = dict(validate.load_schema("common")["$defs"]["opposition"]["const"])
    for governing, opposing in table.items():
        for attribute in (governing, opposing):
            if attribute not in common.ATTRIBUTES:
                msg = f"the opposition table names {attribute!r}, which is not one of {common.ATTRIBUTES}"
                raise ValueError(msg)
    return MappingProxyType(table)


def opposing_attribute(governing: str) -> str | None:
    """The attribute opposing ``governing``, or ``None`` where the table has no row for it."""
    return opposition_table().get(governing)
