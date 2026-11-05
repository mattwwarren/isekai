"""The attribute block and resistance a generated body carries (RFC 0012 A2).

``floors.stat_block`` derives both per entity, from the entity's own keyed
stream, so these tests pin three things: the values sit on the contract's
scales, a block depends on nothing but its own key, and the floor-zero roster is
calibrated against a neutral body. Expected blocks are recomputed here from
``keyed_random`` and the module's tables rather than captured, so the tests do
not pin the implementation to itself.
"""

from __future__ import annotations

import collections

import pytest

from isekai_oracle.balance.gap import gap
from isekai_oracle.balance.stats import NEUTRAL_ATTRIBUTE_VALUE
from isekai_oracle.contract.common import ATTRIBUTES, DamageType
from isekai_oracle.contract.floor import (
    ATTRIBUTE_SCALE_MAX,
    ATTRIBUTE_SCALE_MIN,
    BLOW_TYPE_FIELD,
    RESIST_MAX,
    RESIST_MIN,
    AttributeBlock,
)
from isekai_oracle.domain.vitals import full_attribute_profile
from isekai_oracle.floors import curves, layout, roster, stat_block
from isekai_oracle.floors.personas import PERSONA_ARCHETYPES
from isekai_oracle.floors.roster import BOSS_ARCHETYPES, HOSTILE_ARCHETYPES
from isekai_oracle.tests.helpers.stat_blocks import expected_attributes
from isekai_oracle.tests.unit.floors.conftest import SEED

FLOORS = list(range(31))
SEEDS = (SEED, 7, 424242)
CLAMPED_FLOOR = 200
"""Deep enough that every base, less the largest bias and jitter, is past the scale's top."""
DERIVED_RESIST_TYPES = {DamageType.HEAT, DamageType.CHILL, DamageType.SHOCK}
CALIBRATION_SEEDS = range(200)
GAP_BAND = (0.40, 0.60)
MEAN_TOLERANCE = 1.0
MEAN_GAP_TOLERANCE = 0.02
ROOM = "room:3"


def _values(block: AttributeBlock) -> list[int]:
    return [getattr(block, attribute) for attribute in ATTRIBUTES]


def _all_fields(seed: int, floor: int) -> list[stat_block.StatBlockFields]:
    return [
        *(stat_block.hostile_fields(seed, floor, ROOM, archetype) for archetype in HOSTILE_ARCHETYPES),
        *(stat_block.boss_fields(seed, floor, ROOM, archetype) for archetype in BOSS_ARCHETYPES),
        *(stat_block.persona_fields(seed, floor, "persona:3:0", archetype) for archetype in PERSONA_ARCHETYPES),
    ]


class TestShapeAndRange:
    @pytest.mark.parametrize("seed", SEEDS)
    @pytest.mark.parametrize("floor", FLOORS)
    def test_every_block_is_six_whole_numbers_on_the_scale(self, floor: int, seed: int) -> None:
        for fields in _all_fields(seed, floor):
            block = fields["attributes"]
            assert isinstance(block, AttributeBlock)
            for value in _values(block):
                assert type(value) is int
                assert ATTRIBUTE_SCALE_MIN <= value <= ATTRIBUTE_SCALE_MAX
            for resist in fields.get("resist", {}).values():
                assert RESIST_MIN <= resist <= RESIST_MAX

    def test_a_floor_deep_enough_clamps_every_value_at_the_top_of_the_scale(self) -> None:
        assert curves.attribute_base(CLAMPED_FLOOR) - stat_block.ATTRIBUTE_BIAS_MAX - stat_block.ATTRIBUTE_JITTER > (
            ATTRIBUTE_SCALE_MAX
        )
        for fields in _all_fields(SEED, CLAMPED_FLOOR):
            assert _values(fields["attributes"]) == [ATTRIBUTE_SCALE_MAX] * len(ATTRIBUTES)

    @pytest.mark.parametrize("archetype", HOSTILE_ARCHETYPES)
    def test_a_hostile_block_is_its_keyed_draws_over_the_floor_base(self, archetype: str) -> None:
        fields = stat_block.hostile_fields(SEED, 7, ROOM, archetype)

        assert fields["attributes"] == expected_attributes(stat_block.HOSTILE_KIND, SEED, 7, ROOM, archetype)

    @pytest.mark.parametrize("archetype", BOSS_ARCHETYPES)
    def test_a_boss_block_is_its_keyed_draws_over_the_boss_base(self, archetype: str) -> None:
        fields = stat_block.boss_fields(SEED, 10, ROOM, archetype)

        assert fields["attributes"] == expected_attributes(stat_block.BOSS_KIND, SEED, 10, ROOM, archetype)

    @pytest.mark.parametrize("archetype", PERSONA_ARCHETYPES)
    def test_a_persona_block_is_its_keyed_draws_over_the_floor_base(self, archetype: str) -> None:
        fields = stat_block.persona_fields(SEED, 7, "persona:7:1", archetype)

        assert fields["attributes"] == expected_attributes(stat_block.PERSONA_KIND, SEED, 7, "persona:7:1", archetype)


class TestResistVocabulary:
    """Operator comment 1: ``dark`` and ``light`` are reserved and never derived."""

    def test_no_table_entry_names_dark_or_light(self) -> None:
        for resist in stat_block.RESIST_BY_ARCHETYPE.values():
            assert DamageType.DARK not in resist
            assert DamageType.LIGHT not in resist
            assert set(resist) <= DERIVED_RESIST_TYPES

    @pytest.mark.parametrize("seed", SEEDS)
    @pytest.mark.parametrize("floor", [0, 4, 10, 30])
    def test_every_derived_resist_is_keyed_on_heat_chill_or_shock(self, floor: int, seed: int) -> None:
        for fields in _all_fields(seed, floor):
            assert set(fields.get("resist", {})) <= DERIVED_RESIST_TYPES

    def test_every_table_value_is_in_range_and_never_zero(self) -> None:
        """A zero would be a key that says nothing; the contract reads a left-out type as zero."""
        for resist in stat_block.RESIST_BY_ARCHETYPE.values():
            assert resist
            for value in resist.values():
                assert RESIST_MIN <= value <= RESIST_MAX
                assert value != 0


class TestAbsentNotEmpty:
    @pytest.mark.parametrize("archetype", PERSONA_ARCHETYPES)
    def test_a_persona_has_no_resist(self, archetype: str) -> None:
        assert archetype not in stat_block.RESIST_BY_ARCHETYPE
        assert "resist" not in stat_block.persona_fields(SEED, 7, "persona:7:0", archetype)

    @pytest.mark.parametrize(
        "archetype", [name for name in HOSTILE_ARCHETYPES if name not in stat_block.RESIST_BY_ARCHETYPE]
    )
    def test_a_hostile_with_no_table_entry_gets_no_resist_key(self, archetype: str) -> None:
        assert "resist" not in stat_block.hostile_fields(SEED, 7, ROOM, archetype)

    def test_husk_and_pikeman_resist_nothing(self) -> None:
        assert "husk" not in stat_block.RESIST_BY_ARCHETYPE
        assert "pikeman" not in stat_block.RESIST_BY_ARCHETYPE

    @pytest.mark.parametrize("archetype", sorted(stat_block.RESIST_BY_ARCHETYPE))
    def test_a_tabled_archetype_carries_its_table_resist(self, archetype: str) -> None:
        fields = stat_block.hostile_fields(SEED, 7, ROOM, archetype)

        assert fields["resist"] == stat_block.RESIST_BY_ARCHETYPE[archetype]

    def test_a_derived_resist_is_a_copy_not_the_table(self) -> None:
        fields = stat_block.hostile_fields(SEED, 7, ROOM, "censer-bearer")

        assert fields["resist"] is not stat_block.RESIST_BY_ARCHETYPE["censer-bearer"]


class TestBlowType:
    """RFC 0014 A2: a hostile archetype's blow type is a static lookup, absent for an untabled name."""

    def test_censer_bearer_blows_heat(self) -> None:
        assert stat_block.blow_type_for("censer-bearer") is DamageType.HEAT

    def test_stitched_choir_blows_shock(self) -> None:
        assert stat_block.blow_type_for("stitched-choir") is DamageType.SHOCK

    @pytest.mark.parametrize(
        "archetype",
        [
            "husk",
            "pikeman",
            "kennel-hound",
            "lamp-thief",
            *BOSS_ARCHETYPES,
            "npc",
            "an-unknown-archetype",
        ],
    )
    def test_an_untabled_name_has_no_blow_type(self, archetype: str) -> None:
        assert stat_block.blow_type_for(archetype) is None

    def test_the_lookup_is_the_table(self) -> None:
        assert {name: stat_block.blow_type_for(name) for name in stat_block.BLOW_TYPE_BY_ARCHETYPE} == (
            stat_block.BLOW_TYPE_BY_ARCHETYPE
        )

    @pytest.mark.parametrize("archetype", [*HOSTILE_ARCHETYPES, *BOSS_ARCHETYPES, *PERSONA_ARCHETYPES])
    def test_a_field_function_never_carries_a_blow_type(self, archetype: str) -> None:
        for fields in (
            stat_block.hostile_fields(SEED, 7, ROOM, archetype),
            stat_block.boss_fields(SEED, 7, ROOM, archetype),
            stat_block.persona_fields(SEED, 7, "persona:3:0", archetype),
        ):
            assert BLOW_TYPE_FIELD not in fields


class TestBiasTable:
    @pytest.mark.parametrize("archetype", sorted(stat_block.ATTRIBUTE_BIAS_BY_ARCHETYPE))
    def test_each_archetypes_biases_sum_to_zero_within_the_cap(self, archetype: str) -> None:
        bias = stat_block.ATTRIBUTE_BIAS_BY_ARCHETYPE[archetype]

        assert sum(bias.values()) == 0
        assert max(abs(value) for value in bias.values()) <= stat_block.ATTRIBUTE_BIAS_MAX
        assert set(bias) <= set(ATTRIBUTES)

    def test_the_bias_cap_is_three(self) -> None:
        """R9: a single attribute sits at most 3 off base before its jitter, so within 7 of base after."""
        assert stat_block.ATTRIBUTE_BIAS_MAX == 3
        assert stat_block.ATTRIBUTE_JITTER == 4


class TestDeterminismAndKeys:
    @pytest.mark.parametrize("floor", [0, 7, 10])
    def test_the_same_key_derives_the_same_block_twice(self, floor: int) -> None:
        assert _all_fields(SEED, floor) == _all_fields(SEED, floor)

    def test_a_block_does_not_depend_on_what_was_derived_before_it(self) -> None:
        first = stat_block.hostile_fields(SEED, 7, ROOM, "husk")
        for other in ("room:1", "room:2", "room:9"):
            stat_block.hostile_fields(SEED, 7, other, "pikeman")
            stat_block.persona_fields(SEED, 7, other, "lamplighter")

        assert stat_block.hostile_fields(SEED, 7, ROOM, "husk") == first

    def test_two_rooms_on_one_floor_do_not_share_a_block(self) -> None:
        """Otherwise the block would be a floor constant wearing a per-room name."""
        assert stat_block.hostile_fields(SEED, 7, "room:1", "husk") != stat_block.hostile_fields(
            SEED, 7, "room:2", "husk"
        )

    def test_the_three_kinds_are_three_namespaces(self) -> None:
        """The same id string under each kind draws from a stream of its own, and none is ``boss`` or ``persona``."""
        kinds = {stat_block.HOSTILE_KIND, stat_block.BOSS_KIND, stat_block.PERSONA_KIND}
        assert len(kinds) == 3
        assert not kinds & {"boss", "persona", "backfill-name", "backfill-archetype"}

        hostile = stat_block.hostile_fields(SEED, 7, "x", "husk")["attributes"]
        persona = stat_block.persona_fields(SEED, 7, "x", "husk")["attributes"]
        boss = stat_block.boss_fields(SEED, 7, "x", "husk")["attributes"]
        lift = curves.BOSS_ATTRIBUTE_LIFT
        assert hostile != persona
        assert [value - lift for value in _values(boss)] != _values(hostile)


class TestTheGate:
    @pytest.mark.usefixtures("spawn_attributes_off")
    def test_the_field_functions_derive_with_the_gate_off(self) -> None:
        """The gate is the callers' decision; the derivation itself never reads it."""
        assert stat_block.derivation_enabled() is False
        assert "attributes" in stat_block.hostile_fields(SEED, 0, ROOM, "husk")
        assert "attributes" in stat_block.boss_fields(SEED, 10, ROOM, "the-warden")
        assert "attributes" in stat_block.persona_fields(SEED, 0, "persona:0:0", "lamplighter")

    @pytest.mark.usefixtures("spawn_attributes_on")
    def test_the_gate_reader_follows_the_setting(self) -> None:
        assert stat_block.derivation_enabled() is True


def _floor_zero_band_spawns() -> dict[str, list[list[int]]]:
    """Every hostile spawn's six values on floors 0 to 4 over the calibration seeds, by archetype."""
    by_archetype: dict[str, list[list[int]]] = collections.defaultdict(list)
    for seed in CALIBRATION_SEEDS:
        for floor in range(curves.FODDER_FLOOR_MAX + 1):
            spawns, _ = roster.generate_roster(floor, seed, layout.generate_layout(floor, seed), stat_blocks=True)
            for spawn in spawns:
                assert spawn.attributes is not None
                by_archetype[spawn.archetype].append(_values(spawn.attributes))
    return by_archetype


class TestCalibration:
    """R9: on floors 0 to 4 an ordinary hostile is a neutral body give or take, never a wall."""

    def test_floor_zero_band_hostiles_sit_inside_the_gap_band_against_a_neutral_body(self) -> None:
        by_archetype = _floor_zero_band_spawns()

        assert set(by_archetype) == set(HOSTILE_ARCHETYPES)
        low, high = GAP_BAND
        for archetype, spawns in by_archetype.items():
            values = [value for spawn in spawns for value in spawn]
            assert all(low <= gap(NEUTRAL_ATTRIBUTE_VALUE, value) <= high for value in values), archetype
            # An aggregate over every spawn of the archetype in the sweep, all six attributes each.
            assert abs(sum(values) / len(values) - curves.ATTRIBUTE_BASE) <= MEAN_TOLERANCE, archetype

    def test_the_floor_zero_mean_gap_is_even(self) -> None:
        gaps = [
            gap(NEUTRAL_ATTRIBUTE_VALUE, value)
            for seed in CALIBRATION_SEEDS
            for spawn in roster.generate_roster(0, seed, layout.generate_layout(0, seed), stat_blocks=True)[0]
            if spawn.attributes is not None
            for value in _values(spawn.attributes)
        ]

        assert gaps
        assert abs(sum(gaps) / len(gaps) - 0.5) <= MEAN_GAP_TOLERANCE


class TestTheFreshBody:
    """R2: a body with no credit at all, read from ``full_attribute_profile``, never restated.

    D-FODDER says ordinary hostiles start weaker than the player, and the
    calibration above holds their blocks even with a neutral 50 body. A fresh
    body -- a player who has used no verb yet -- used to report its raw
    proficiency (~1.7), which put every opening hostile far AHEAD of it. The
    profile now restates proficiency on the neutral scale
    (``vitals.attribute_on_neutral_scale``), so a fresh body *is* the neutral
    body the calibration is written against.
    """

    def test_a_fresh_body_is_six_equal_values_on_the_neutral_attribute(self) -> None:
        fresh = full_attribute_profile({}, None, None)

        assert set(fresh) == set(ATTRIBUTES)
        assert all(value == pytest.approx(NEUTRAL_ATTRIBUTE_VALUE) for value in fresh.values())
        assert all(value == pytest.approx(curves.ATTRIBUTE_BASE) for value in fresh.values())

    def test_a_fresh_body_is_even_with_floor_zero_hostiles_on_average(self) -> None:
        fresh = full_attribute_profile({}, None, None)
        gaps = [
            gap(fresh[attribute], getattr(spawn.attributes, attribute))
            for seed in CALIBRATION_SEEDS
            for spawn in roster.generate_roster(0, seed, layout.generate_layout(0, seed), stat_blocks=True)[0]
            if spawn.attributes is not None
            for attribute in ATTRIBUTES
        ]

        assert gaps
        assert abs(sum(gaps) / len(gaps) - 0.5) <= MEAN_GAP_TOLERANCE
