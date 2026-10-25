"""A doctored opposition table, for tests that move the answer by moving the contract (RFC 0013 S2, D-OPPOSE).

``contract.opposition`` reads its table through ``validate.load_schema``, so a
test replaces that one call rather than restating the table. Shared by the
table's own suite and the answer derivation's (``floors.answer``), so the two
cannot doctor the schema two different ways. The cached table is cleared
around every unit test by ``tests/unit/conftest.py``'s ``fresh_opposition_table``.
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
