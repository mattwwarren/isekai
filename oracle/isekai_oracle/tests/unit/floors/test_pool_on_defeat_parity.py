"""The defeat-share parity file against the oracle's own curve (RFC 0015 A3).

``contract/fixtures/pool_on_defeat/01_vectors.json`` carries the two named
pairs ``floors.curves`` defines and the boss floor interval, plus a row per
checked floor. The game's offline mirror (``game/floors/local_floor_generator.gd``)
asserts the same file in ``game/tests/test_local_floor_pool_on_defeat.gd``. A
retune that forgets either side, or the file, fails on one of the three.
"""

from __future__ import annotations

import json
from typing import Any

from isekai_oracle.contract import validate
from isekai_oracle.floors import curves

POOL_DIR = validate.FIXTURE_DIR / "pool_on_defeat"
VECTORS_FILE = "01_vectors.json"
RETUNE = (
    "RETUNE: edit contract/fixtures/pool_on_defeat/01_vectors.json, "
    "oracle/isekai_oracle/floors/curves.py and "
    "game/floors/local_floor_generator.gd in the same change"
)
VECTOR_FLOORS = (*range(11), 15, 20)


def _vectors() -> dict[str, Any]:
    loaded: dict[str, Any] = json.loads((POOL_DIR / VECTORS_FILE).read_text(encoding="utf-8"))
    return loaded


def _expected() -> dict[str, Any]:
    """What the file must hold, from the oracle's constants: the regeneration source."""
    return {
        "non_boss": {"body": curves.POOL_ON_DEFEAT_NON_BOSS[0], "mana": curves.POOL_ON_DEFEAT_NON_BOSS[1]},
        "boss": {"body": curves.POOL_ON_DEFEAT_BOSS[0], "mana": curves.POOL_ON_DEFEAT_BOSS[1]},
        "boss_floor_interval": curves.BOSS_FLOOR_INTERVAL,
        "vectors": [
            {"floor": floor, "body": curves.pool_on_defeat(floor)[0], "mana": curves.pool_on_defeat(floor)[1]}
            for floor in VECTOR_FLOORS
        ],
    }


def _mismatch(key: str) -> str:
    return f"{key} drifted from the oracle; {RETUNE}. Expected:\n{json.dumps(_expected(), indent=2)}"


class TestTheParityFile:
    def test_directory_holds_exactly_the_one_file(self) -> None:
        assert sorted(path.name for path in POOL_DIR.iterdir()) == [VECTORS_FILE], RETUNE

    def test_the_file_carries_a_reason(self) -> None:
        reason = _vectors().get("_reason")
        assert isinstance(reason, str), RETUNE
        assert reason, RETUNE

    def test_the_file_holds_exactly_the_oracles_keys(self) -> None:
        keys = set(_vectors()) - {"_reason"}
        assert keys == set(_expected()), _mismatch("the key set")

    def test_the_pairs_and_interval_equal_the_oracles(self) -> None:
        for key in ("non_boss", "boss", "boss_floor_interval"):
            assert _vectors()[key] == _expected()[key], _mismatch(key)

    def test_each_vector_row_equals_the_oracles(self) -> None:
        assert _vectors()["vectors"] == _expected()["vectors"], _mismatch("vectors")

    def test_the_boss_pair_is_strictly_lower_than_the_non_boss_pair(self) -> None:
        vectors = _vectors()
        assert vectors["boss"]["body"] < vectors["non_boss"]["body"], RETUNE
        assert vectors["boss"]["mana"] < vectors["non_boss"]["mana"], RETUNE
