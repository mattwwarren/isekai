"""The point pool parity file against the oracle's own constants (RFC 0021 A1, B3).

``contract/fixtures/point_pool/01_tables.json`` carries the constants
``floors.encounters`` spends a floor's pool with, plus worked per-floor rows.
The game's offline generator re-types them in ``game/floors/local_encounters.gd``,
held to the same file by ``game/tests/test_local_encounters.gd``. The draws are
not bit-portable between the two runtimes, so no stream or draw is in it.
"""

from __future__ import annotations

import json
from typing import Any

import pytest

from isekai_oracle.balance import fight, stats
from isekai_oracle.contract import validate
from isekai_oracle.contract.floor import ATTRIBUTE_NEUTRAL, ATTRIBUTE_SCALE_MAX, RANK_POINTS, SPEND_CAPS, Rank
from isekai_oracle.floors import curves, encounters

POINT_POOL_DIR = validate.FIXTURE_DIR / "point_pool"
TABLES_FILE = "01_tables.json"
RETUNE = (
    "RETUNE: edit contract/fixtures/point_pool/01_tables.json, isekai_oracle/floors/encounters.py "
    "and game/floors/local_encounters.gd in the same change"
)
ROW_FLOORS = (0, 1, 2, 3, 4, 5, 8, 9, 10, 15, 20, 30, 31, 37, 53, 54, 55, 100)
"""The shallow expected-strike bands' edges, the deep grunt exceptions, and the scale's saturation at 54."""
VECTORS_KEY = "ceiling_vectors"
"""Authored by hand, so there is no oracle value to regenerate it from."""
KEYS = (
    "pool_base",
    "pool_per_floor",
    "encounter_caps",
    "encounter_cap_deep",
    "chip_min_points",
    "chip_pressure",
    "chip_opposing_con",
    "rare_grunts_min",
    "rare_grunts_max",
    "non_grunt_cap_base",
    "rare_cap_base",
    "rare_cap_floors",
    "bias_weight",
    "unique_chance",
    "plain_strike",
    "rank_points",
    "rank_strikes",
    "hp_margin",
    "spend_order",
    "spend_caps",
    "might_str",
    "might_strike_power",
    "speed_base",
    "speed_step",
    "guard_con",
    "grunt_con_margin",
    "neutral_attribute",
    "by_floor",
)


def _tables() -> dict[str, Any]:
    loaded: dict[str, Any] = json.loads((POINT_POOL_DIR / TABLES_FILE).read_text(encoding="utf-8"))
    return loaded


def _expected() -> dict[str, Any]:
    """What the file must hold, from the oracle's constants: the regeneration source."""
    return {
        "pool_base": encounters.POOL_BASE,
        "pool_per_floor": encounters.POOL_PER_FLOOR,
        "encounter_caps": [{"last_floor": last, "cap": cap} for last, cap in encounters.ENCOUNTER_CAPS],
        "encounter_cap_deep": encounters.ENCOUNTER_CAP_DEEP,
        "chip_min_points": encounters.CHIP_MIN_POINTS,
        "chip_pressure": encounters.CHIP_PRESSURE,
        "chip_opposing_con": ATTRIBUTE_NEUTRAL,
        "rare_grunts_min": encounters.RARE_GRUNTS_MIN,
        "rare_grunts_max": encounters.RARE_GRUNTS_MAX,
        "non_grunt_cap_base": encounters.NON_GRUNT_CAP_BASE,
        "rare_cap_base": encounters.RARE_CAP_BASE,
        "rare_cap_floors": encounters.RARE_CAP_FLOORS,
        "bias_weight": encounters.BIAS_WEIGHT,
        "unique_chance": encounters.UNIQUE_CHANCE,
        "plain_strike": {
            "str": ATTRIBUTE_NEUTRAL,
            "power": stats.PLAYER_STATS[stats.STRIKE_POWER],
            "factor": fight.STRIKE_OPPOSITION_FACTOR,
        },
        "rank_points": dict(RANK_POINTS),
        "rank_strikes": dict(encounters.RANK_STRIKES),
        "hp_margin": list(encounters.HP_MARGIN),
        "spend_order": list(encounters.SPEND_ORDER),
        "spend_caps": dict(SPEND_CAPS),
        "might_str": encounters.MIGHT_STR,
        "might_strike_power": encounters.MIGHT_STRIKE_POWER,
        "speed_base": encounters.SPEED_BASE,
        "speed_step": encounters.SPEED_STEP,
        "guard_con": encounters.GUARD_CON,
        "grunt_con_margin": encounters.GRUNT_CON_MARGIN,
        "neutral_attribute": ATTRIBUTE_NEUTRAL,
        "by_floor": [
            {
                "floor": floor,
                "pool": encounters.floor_pool(floor),
                "cap": encounters.encounter_cap(floor),
                "non_grunt_cap": encounters.non_grunt_cap(floor),
                "rare_cap": encounters.rare_cap(floor),
                "strike_power": curves.hostile_strike_power(floor),
                "con_base": min(ATTRIBUTE_SCALE_MAX, curves.attribute_base(floor)),
                "expected_strike": encounters.expected_strike(floor),
                "hp_max": {rank: encounters.rank_hp_max(floor, rank) for rank in RANK_POINTS},
            }
            for floor in ROW_FLOORS
        ],
    }


def _mismatch(key: str) -> str:
    return f"{key} drifted from the oracle; {RETUNE}. Expected:\n{json.dumps(_expected(), indent=2)}"


class TestTheParityFile:
    def test_directory_holds_exactly_the_one_file(self) -> None:
        assert sorted(path.name for path in POINT_POOL_DIR.iterdir()) == [TABLES_FILE], RETUNE

    def test_the_file_carries_a_reason(self) -> None:
        reason = _tables().get("_reason")
        assert isinstance(reason, str), RETUNE
        assert reason, RETUNE

    def test_the_file_holds_exactly_the_oracles_keys(self) -> None:
        assert set(_tables()) - {"_reason", VECTORS_KEY} == set(_expected()), _mismatch("the key set")
        assert set(KEYS) == set(_expected()), "KEYS must name every entry, or one goes unchecked"

    @pytest.mark.parametrize("key", KEYS)
    def test_each_entry_equals_the_oracles(self, key: str) -> None:
        assert _tables()[key] == _expected()[key], _mismatch(key)


def _vectors() -> list[dict[str, Any]]:
    vectors: list[dict[str, Any]] = _tables()[VECTORS_KEY]
    return vectors


class TestTheCeilings:
    @pytest.mark.parametrize(
        ("floor", "limits"), [(0, (2, 1)), (1, (3, 1)), (2, (4, 2)), (3, (5, 2)), (4, (6, 3)), (9, (11, 5))]
    )
    def test_the_limits_climb_with_depth(self, floor: int, limits: tuple[int, int]) -> None:
        assert (encounters.non_grunt_cap(floor), encounters.rare_cap(floor)) == limits

    @pytest.mark.parametrize("vector", _vectors(), ids=lambda vector: vector["name"])
    def test_an_authored_floor_keeps_the_members_the_file_names(self, vector: dict[str, Any]) -> None:
        ranks: list[list[Rank]] = vector["ranks"]

        members = encounters.capped_members(ranks, vector["floor"])

        assert members == vector["members"], RETUNE
        # A member past the drawn count is a grunt, and no encounter's points move.
        for drawn, held in zip(ranks, members, strict=True):
            final: list[Rank] = [drawn[member] if member < len(drawn) else "grunt" for member in held]
            assert sum(RANK_POINTS[rank] for rank in final) == sum(RANK_POINTS[rank] for rank in drawn)
