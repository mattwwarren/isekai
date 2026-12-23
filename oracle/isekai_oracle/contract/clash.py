"""The clash table, read from the contract (RFC 0020 proposal D-ODDS, not yet in ARCHITECTURE.md).

``common.json``'s ``$defs/clash`` names, per reaction, the attribute of the
struck body and the attribute of the striker whose gap its chance is read off.
The oracle and the game each read this one table rather than restating it, so
this module holds no copy: it reads the ``const`` through
``validate.load_schema``, called through the module so a test can doctor the
schema it reads. The base rates, the factor and the ceiling are tuning and are
not here.

A module of its own, as ``opposition`` and ``rider`` are: one table, one cached
accessor. Its production reader is the sim's ``balance.clash`` (A2, #1226).
"""

from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from functools import cache
from types import MappingProxyType

from isekai_oracle.contract import common, validate


@dataclass(frozen=True)
class ClashPair:
    """The two attributes one reaction is read off: the struck body's, and the striker's."""

    target: str
    striker: str


@cache
def clash_table() -> Mapping[str, ClashPair]:
    """The table, reaction to its attribute pair, read-only. Raises ``ValueError`` on a non-attribute."""
    rows = validate.load_schema("common")["$defs"]["clash"]["const"]
    table = {reaction: ClashPair(target=row["target"], striker=row["striker"]) for reaction, row in rows.items()}
    for reaction, pair in table.items():
        for attribute in (pair.target, pair.striker):
            if attribute not in common.ATTRIBUTES:
                msg = f"the clash table's {reaction} row names {attribute!r}, which is not one of {common.ATTRIBUTES}"
                raise ValueError(msg)
    return MappingProxyType(table)
