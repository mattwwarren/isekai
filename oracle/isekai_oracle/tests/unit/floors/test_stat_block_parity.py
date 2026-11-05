"""The stat block parity file against the oracle's own tables (RFC 0012 B3).

``contract/fixtures/stat_block/01_tables.json`` carries the constants and the
three archetype tables ``floors.stat_block`` and ``floors.curves`` derive from
(bias, resist and, since RFC 0014 A2, blow type), plus a few worked base rows.
The game's offline mirror (``game/floors/local_floor_generator.gd``) asserts
the same file in ``game/tests/test_local_floor_stat_block.gd``; the draws are
not bit-portable between the two runtimes, so only the tables and constants are
shared, and a retune that forgets either side fails on one of the two. The
game half of the blow type table arrives with B5; until then this file is its
only twin, and ``TestBlowTypeTable`` is the A2 parity test.

Only file-versus-constants parity lives here. The range, vocabulary,
absent-not-empty and calibration checks are ``test_stat_block.py``'s
(``TestShapeAndRange``, ``TestResistVocabulary``, ``TestAbsentNotEmpty``,
``TestCalibration``) and are not repeated.
"""

from __future__ import annotations

import json
from typing import Any

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.common import ATTRIBUTES, DamageType
from isekai_oracle.contract.floor import ATTRIBUTE_SCALE_MAX, ATTRIBUTE_SCALE_MIN
from isekai_oracle.floors import curves, personas, roster, stat_block
from isekai_oracle.tests.helpers.stat_blocks import attribute_envelope, expected_attributes
from isekai_oracle.tests.unit.floors.conftest import SEED

STAT_BLOCK_DIR = validate.FIXTURE_DIR / "stat_block"
TABLES_FILE = "01_tables.json"
RETUNE = (
    "RETUNE: edit contract/fixtures/stat_block/01_tables.json and "
    "game/floors/local_floor_generator.gd in the same change"
)
BASE_ROW_FLOORS = (0, 3, 4, 5, 9, 10, 15, 20)
SEEDS = (SEED, 7, 424242)
ROOM_KEYS = ("room:1", "room:4", "room:9")


def _tables() -> dict[str, Any]:
    loaded: dict[str, Any] = json.loads((STAT_BLOCK_DIR / TABLES_FILE).read_text(encoding="utf-8"))
    return loaded


def _expected() -> dict[str, Any]:
    """What the file must hold, from the oracle's constants: the regeneration source."""
    return {
        "attribute_order": list(ATTRIBUTES),
        "base": curves.ATTRIBUTE_BASE,
        "per_floor": curves.ATTRIBUTE_PER_FLOOR,
        "fodder_floor_max": curves.FODDER_FLOOR_MAX,
        "boss_lift": curves.BOSS_ATTRIBUTE_LIFT,
        "jitter": stat_block.ATTRIBUTE_JITTER,
        "bias_max": stat_block.ATTRIBUTE_BIAS_MAX,
        "scale_min": ATTRIBUTE_SCALE_MIN,
        "scale_max": ATTRIBUTE_SCALE_MAX,
        "bias_by_archetype": {name: dict(bias) for name, bias in stat_block.ATTRIBUTE_BIAS_BY_ARCHETYPE.items()},
        "resist_by_archetype": {
            name: {str(damage_type): value for damage_type, value in resist.items()}
            for name, resist in stat_block.RESIST_BY_ARCHETYPE.items()
        },
        "blow_type_by_archetype": {
            name: str(damage_type) for name, damage_type in stat_block.BLOW_TYPE_BY_ARCHETYPE.items()
        },
        "base_by_floor": [
            {
                "floor": floor,
                "hostile_base": curves.attribute_base(floor),
                "boss_base": curves.boss_attribute_base(floor),
            }
            for floor in BASE_ROW_FLOORS
        ],
    }


def _mismatch(key: str) -> str:
    return f"{key} drifted from the oracle; {RETUNE}. Expected:\n{json.dumps(_expected(), indent=2)}"


class TestTheParityFile:
    def test_directory_holds_exactly_the_one_file(self) -> None:
        assert sorted(path.name for path in STAT_BLOCK_DIR.iterdir()) == [TABLES_FILE], RETUNE

    def test_the_file_carries_a_reason(self) -> None:
        reason = _tables().get("_reason")
        assert isinstance(reason, str), RETUNE
        assert reason, RETUNE

    def test_the_file_holds_exactly_the_oracles_keys(self) -> None:
        keys = set(_tables()) - {"_reason"}
        assert keys == set(_expected()), _mismatch("the key set")

    @pytest.mark.parametrize(
        "key",
        [
            "attribute_order",
            "base",
            "per_floor",
            "fodder_floor_max",
            "boss_lift",
            "jitter",
            "bias_max",
            "scale_min",
            "scale_max",
            "bias_by_archetype",
            "resist_by_archetype",
            "blow_type_by_archetype",
            "base_by_floor",
        ],
    )
    def test_each_entry_equals_the_oracles(self, key: str) -> None:
        assert _tables()[key] == _expected()[key], _mismatch(key)


class TestBlowTypeTable:
    """RFC 0014 A2: the blow type table the file carries is the oracle's, and names only hostile archetypes."""

    def test_the_file_names_the_oracles_archetypes(self) -> None:
        assert set(_tables()["blow_type_by_archetype"]) == set(stat_block.BLOW_TYPE_BY_ARCHETYPE), RETUNE

    def test_every_key_is_a_hostile_archetype(self) -> None:
        assert set(stat_block.BLOW_TYPE_BY_ARCHETYPE) <= set(roster.HOSTILE_ARCHETYPES)

    def test_no_key_is_a_boss_or_a_persona_archetype(self) -> None:
        keys = set(stat_block.BLOW_TYPE_BY_ARCHETYPE)
        assert not keys & set(roster.BOSS_ARCHETYPES)
        assert not keys & set(personas.PERSONA_ARCHETYPES)
        assert personas.NPC_ARCHETYPE not in keys

    def test_every_value_is_a_damage_type(self) -> None:
        assert all(isinstance(value, DamageType) for value in stat_block.BLOW_TYPE_BY_ARCHETYPE.values())

    def test_the_files_values_are_damage_type_names(self) -> None:
        valid = {str(damage_type) for damage_type in DamageType}
        assert set(_tables()["blow_type_by_archetype"].values()) <= valid, RETUNE


class TestTheEnvelope:
    """A sampled block lies inside the envelope the FILE alone describes."""

    @pytest.mark.parametrize("floor", BASE_ROW_FLOORS)
    def test_every_hostile_archetype_samples_inside_the_files_envelope(self, floor: int) -> None:
        tables = _tables()
        for archetype in tables["bias_by_archetype"]:
            envelope = attribute_envelope(tables, floor, stat_block.HOSTILE_KIND, archetype)
            for seed in SEEDS:
                for room in ROOM_KEYS:
                    block = expected_attributes(stat_block.HOSTILE_KIND, seed, floor, room, archetype)
                    _assert_inside(block.model_dump(), envelope, f"{archetype} floor {floor} seed {seed} {room}")

    @pytest.mark.parametrize("floor", BASE_ROW_FLOORS)
    def test_every_boss_archetype_samples_inside_the_files_boss_envelope(self, floor: int) -> None:
        tables = _tables()
        for archetype in tables["bias_by_archetype"]:
            envelope = attribute_envelope(tables, floor, stat_block.BOSS_KIND, archetype)
            for seed in SEEDS:
                block = expected_attributes(stat_block.BOSS_KIND, seed, floor, "room:9", archetype)
                _assert_inside(block.model_dump(), envelope, f"boss {archetype} floor {floor} seed {seed}")

    def test_each_base_row_is_the_envelopes_centre(self) -> None:
        tables = _tables()
        for row in tables["base_by_floor"]:
            floor = int(row["floor"])
            centre = attribute_envelope(tables, floor, stat_block.HOSTILE_KIND, "an-untabled-archetype")
            boss_centre = attribute_envelope(tables, floor, stat_block.BOSS_KIND, "an-untabled-archetype")
            jitter = int(tables["jitter"])
            for attribute in tables["attribute_order"]:
                assert centre[attribute][0] + jitter == row["hostile_base"], _mismatch("base_by_floor")
                assert boss_centre[attribute][0] + jitter == row["boss_base"], _mismatch("base_by_floor")


def _assert_inside(block: dict[str, Any], envelope: dict[str, tuple[int, int]], where: str) -> None:
    assert list(block) == list(envelope), f"{where}: attribute order; {RETUNE}"
    for attribute, value in block.items():
        low, high = envelope[attribute]
        assert low <= value <= high, f"{where}: {attribute}={value} outside [{low}, {high}]; {RETUNE}"
