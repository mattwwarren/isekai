"""The one home for the clash table's test doubles (RFC 0020 S2, proposal D-ODDS, not yet in ARCHITECTURE.md).

``doctored_clash_schema`` is a ``load_schema`` whose ``common`` carries a clash
table of the test's choosing, so a suite can show the table is read from the
contract rather than restated. ``clash.clash_table`` is cached;
``tests/unit/conftest.py``'s autouse ``fresh_clash_table`` clears it around
every unit test.
"""

from __future__ import annotations

from collections.abc import Callable, Mapping
from typing import Any

from isekai_oracle.contract import validate


def doctored_clash_schema(table: Mapping[str, Mapping[str, str]]) -> Callable[[str], dict[str, Any]]:
    """A ``load_schema`` whose ``common`` carries ``table`` as the clash ``const``; every other schema is real."""
    real = validate.load_schema

    def fake(name: str) -> dict[str, Any]:
        schema = real(name)
        if name != "common":
            return schema
        defs = {**schema["$defs"], "clash": {**schema["$defs"]["clash"], "const": table}}
        return {**schema, "$defs": defs}

    return fake
