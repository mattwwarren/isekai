"""The one home for the opposition table's test doubles (RFC 0013 S2, proposal D-OPPOSE, not yet in ARCHITECTURE.md).

``doctored_load_schema`` is a ``load_schema`` whose ``common`` carries a table
of the test's choosing, so a suite can show the table is read from the contract
rather than restated. ``opposition.opposition_table`` is cached, so a test that
doctors it also clears the cache: ``tests/unit/conftest.py``'s
``fresh_opposition_table`` fixture, activated with
``pytest.mark.usefixtures("fresh_opposition_table")``. Lifted out of
``tests/unit/contract/test_opposition.py``, which held the only copy, when the
sim's strike (RFC 0013 A2) became the second suite to doctor the table.
"""

from __future__ import annotations

from collections.abc import Callable
from typing import Any

from isekai_oracle.contract import validate


def doctored_load_schema(table: dict[str, str]) -> Callable[[str], dict[str, Any]]:
    """A ``load_schema`` whose ``common`` carries ``table`` as the opposition ``const``; every other schema is real."""
    real = validate.load_schema

    def fake(name: str) -> dict[str, Any]:
        schema = real(name)
        if name != "common":
            return schema
        defs = {**schema["$defs"], "opposition": {**schema["$defs"]["opposition"], "const": table}}
        return {**schema, "$defs": defs}

    return fake
