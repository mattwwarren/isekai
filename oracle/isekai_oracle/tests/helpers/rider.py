"""The one home for the rider table's test doubles (RFC 0014 A1, proposal D-RIDERTABLE, not yet in ARCHITECTURE.md).

``doctored_rider_schema`` is a ``load_schema`` whose ``common`` carries a rider
table of the test's choosing, so a suite can show the table is read from the
contract rather than restated, and that the budget's surcharge and the balance
check's ``"rider"`` flag follow it. ``rider.rider_table`` is cached;
``tests/unit/conftest.py``'s autouse ``fresh_rider_table`` clears it around
every unit test.
"""

from __future__ import annotations

from collections.abc import Callable, Mapping
from typing import Any

from isekai_oracle.contract import validate


def doctored_rider_schema(table: Mapping[str, Mapping[str, str]]) -> Callable[[str], dict[str, Any]]:
    """A ``load_schema`` whose ``common`` carries ``table`` as the rider ``const``; every other schema is real."""
    real = validate.load_schema

    def fake(name: str) -> dict[str, Any]:
        schema = real(name)
        if name != "common":
            return schema
        defs = {**schema["$defs"], "rider": {**schema["$defs"]["rider"], "const": table}}
        return {**schema, "$defs": defs}

    return fake
