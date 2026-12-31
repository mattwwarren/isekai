"""How a floor spends its point pool on encounters (RFC 0021 A1), over real layouts.

The rooms are the ones the document builder hands over: every chamber a
miniboss event has not claimed. Most assertions sweep ``SEEDS`` on one floor,
through ``_sweep``, which builds each floor once per worker.
"""

from __future__ import annotations

import hashlib
import json
import random
from collections import Counter
from collections.abc import Sequence
from dataclasses import dataclass
from functools import cache

import pytest

from isekai_oracle.balance import fight, gap, stats
from isekai_oracle.contract.common import ActorKind, DamageType, RoomKind
from isekai_oracle.contract.floor import (
    ATTRIBUTE_NEUTRAL,
    ATTRIBUTE_SCALE_MAX,
    RANK_POINTS,
    SPEND_CAPS,
    AttributeBlock,
    Rank,
    Spawn,
    Spend,
)
from isekai_oracle.contract.rotation import Answer
from isekai_oracle.floors import curves, encounters, layout, roster, rumors, stat_block
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.floors.rotation_moves import FloorMoves
from isekai_oracle.tests.helpers.point_pool import eligible_rooms, encounter_groups, member_ordinals
from isekai_oracle.tests.helpers.stat_blocks import expected_attributes

SEEDS = range(200)
OVERFLOW_FLOOR = 201
FLOORS = tuple(floor for floor in (*range(16), 31, OVERFLOW_FLOOR) if not curves.is_boss_floor(floor))
PLACEMENT_FLOORS = (0, 5, 9, 31)
PLACEMENT_DIGEST = "61b6c0eef70f18fd2f311c5eaf8ed8700b0710d3be265d4725c3c0e6579f6253"
"""sha256 of every spawn on ``PLACEMENT_FLOORS`` less its ``hp_max``.

Recaptured by #1330, whose ceilings turn a body past them into grunts. It was
``5ee0a52c8891b436b3b8de03f72c64028ae41a24ff945e35ac52bd264c3fde17`` from before
#1320 until then, and is again with the ceilings raised out of reach.
"""
CON_ANSWER = Answer.model_validate(
    {"op": "answer", "verb": "strike", "attribute": "con", "strength": 3, "damage_type": "heat"}
)
NEUTRAL_BLOCK = AttributeBlock(
    dex=ATTRIBUTE_NEUTRAL,
    str=ATTRIBUTE_NEUTRAL,
    wis=ATTRIBUTE_NEUTRAL,
    cha=ATTRIBUTE_NEUTRAL,
    con=ATTRIBUTE_NEUTRAL,
    lck=ATTRIBUTE_NEUTRAL,
)


@dataclass(frozen=True, slots=True)
class _Case:
    seed: int
    rooms: tuple[str, ...]
    spawns: tuple[Spawn, ...]


@cache
def _sweep(floor: int, stat_blocks: bool = False) -> tuple[_Case, ...]:
    return tuple(
        _Case(
            seed,
            eligible_rooms(floor, seed),
            tuple(encounters.generate_encounters(floor, seed, eligible_rooms(floor, seed), stat_blocks=stat_blocks)),
        )
        for seed in SEEDS
    )


def _points(spawns: Sequence[Spawn]) -> int:
    return sum(RANK_POINTS[_rank(spawn)] * spawn.count for spawn in spawns)


def _rank(spawn: Spawn) -> Rank:
    assert spawn.rank is not None
    return spawn.rank


def _spends(spawn: Spawn) -> list[Spend]:
    assert spawn.spends is not None
    return spawn.spends


def _block(spawn: Spawn) -> AttributeBlock:
    assert spawn.attributes is not None
    return spawn.attributes


def _mix(group: Sequence[Spawn]) -> encounters.Mix:
    ranks = {_rank(spawn) for spawn in group}
    if ranks & {"rare", "unique"}:
        return "rare"
    return "heavies" if "heavy" in ranks else "grunts"


def _pressure(group: Sequence[Spawn], strs: Sequence[int]) -> float:
    """The chip pressure against a neutral ``con``, from the points and the gap curve, not the module's own sum."""
    return sum(
        RANK_POINTS[_rank(spawn)] * gap.gap(value, ATTRIBUTE_NEUTRAL) for spawn, value in zip(group, strs, strict=True)
    )


def _expected_block(case: _Case, floor: int, key: str, spawn: Spawn, stat_blocks: bool) -> AttributeBlock:
    if not stat_blocks:
        return NEUTRAL_BLOCK
    return expected_attributes(stat_block.HOSTILE_KIND, case.seed, floor, key, spawn.archetype)


def _plain_strike(strength: int, con: int) -> float:
    """What the game's plain strike deals: its power, times the opposition factor and gap.

    Never ``encounters.expected_strike``, which already holds the factor and a gap.
    """
    return stats.PLAYER_STATS[stats.STRIKE_POWER] * fight.STRIKE_OPPOSITION_FACTOR * gap.gap(strength, con)


def _one_strike(floor: int, con: int) -> float:
    """The plain strike at equal footing: a player whose ``str`` has kept up with the floor's attribute base."""
    return _plain_strike(curves.attribute_base(floor), con)


def _places_the_whole_pool_up_to_the_rooms_capacity(floor: int, stat_blocks: bool) -> None:
    cap = encounters.encounter_cap(floor)
    for case in _sweep(floor, stat_blocks):
        expected = min(encounters.floor_pool(floor), cap * len(case.rooms))
        assert _points(case.spawns) == expected
        assert encounters.point_total(case.spawns) == expected
        assert all(_points(group) <= cap for group in encounter_groups(case.spawns).values())


def _gives_each_encounter_a_room_to_itself(floor: int, stat_blocks: bool) -> None:
    for case in _sweep(floor, stat_blocks):
        groups = encounter_groups(case.spawns)
        rooms = [{spawn.room for spawn in group} for group in groups.values()]
        assert all(len(stood_in) == 1 for stood_in in rooms)
        assert len(set().union(*rooms)) == len(groups)
        assert set().union(*rooms) <= set(case.rooms)
        assert set(groups) == {f"encounter:{floor}:{n}" for n in range(len(groups))}
        assert all(spawn.count == 1 for spawn in case.spawns)


def _comes_out_in_room_order(floor: int, stat_blocks: bool) -> None:
    for case in _sweep(floor, stat_blocks):
        order = [case.rooms.index(spawn.room) for spawn in case.spawns]
        assert order == sorted(order)


def _draws_every_mix_and_every_bias(floor: int, stat_blocks: bool) -> None:
    mixes = {_mix(group) for case in _sweep(floor, stat_blocks) for group in encounter_groups(case.spawns).values()}

    assert mixes == set(encounters.MIXES)
    assert {encounters.floor_bias(seed, floor) for seed in SEEDS} == set(encounters.MIXES)


def _composes_each_mix_as_it_is_named(floor: int, stat_blocks: bool) -> None:
    for case in _sweep(floor, stat_blocks):
        for group in encounter_groups(case.spawns).values():
            ranks = Counter(_rank(spawn) for spawn in group)
            if _mix(group) == "rare":
                assert ranks["rare"] + ranks["unique"] == 1
                assert 1 <= ranks["grunt"] <= 4
                assert ranks["heavy"] == 0


def _chips_with_its_first_encounter(floor: int, stat_blocks: bool) -> None:
    for case in _sweep(floor, stat_blocks):
        chip = encounter_groups(case.spawns)[f"encounter:{floor}:0"]
        strs = [_block(spawn).str for spawn in chip]
        assert _points(chip) >= 4
        assert _mix(chip) != "grunts"
        assert _pressure(chip, strs) >= 2.0
        assert encounters.encounter_pressure(chip) == pytest.approx(_pressure(chip, strs))


def _raises_only_the_top_body_and_only_as_far_as_needed(floor: int, stat_blocks: bool) -> None:
    for case in _sweep(floor, stat_blocks):
        ordinals = member_ordinals(floor, case.seed, case.rooms)
        for name, group in encounter_groups(case.spawns).items():
            drawn = [
                min(
                    ATTRIBUTE_SCALE_MAX,
                    _expected_block(case, floor, f"{name}:{m}", spawn, stat_blocks).str
                    + 8 * _spends(spawn).count("might"),
                )
                for m, spawn in zip(ordinals[name], group, strict=True)
            ]
            strs = [_block(spawn).str for spawn in group]
            if strs == drawn:
                continue
            assert name == f"encounter:{floor}:0"
            points = [RANK_POINTS[_rank(spawn)] for spawn in group]
            top = points.index(max(points))
            assert [m for m, value in enumerate(strs) if value != drawn[m]] == [top]
            assert strs[top] > drawn[top]
            one_less = [value - (m == top) for m, value in enumerate(strs)]
            assert _pressure(group, one_less) < 2.0


def _spends_every_point_within_the_caps(floor: int, stat_blocks: bool) -> None:
    bought: set[Spend] = set()
    for case in _sweep(floor, stat_blocks):
        for spawn in case.spawns:
            spends = _spends(spawn)
            bought.update(spends)
            assert len(spends) == RANK_POINTS[_rank(spawn)]
            assert all(spends.count(spend) <= cap for spend, cap in SPEND_CAPS.items())

    assert bought == {"might", "speed", "guard", "big_blow"}


def _carries_what_its_spends_bought_once(floor: int, stat_blocks: bool) -> None:
    for case in _sweep(floor, stat_blocks):
        ordinals = member_ordinals(floor, case.seed, case.rooms)
        for name, group in encounter_groups(case.spawns).items():
            for m, spawn in zip(ordinals[name], group, strict=True):
                spends, rank = _spends(spawn), _rank(spawn)
                assert spawn.speed == 1.0 + 0.5 * spends.count("speed")
                assert spawn.strike_power == curves.hostile_strike_power(floor) + 3 * spends.count("might")
                assert spawn.hp_max == encounters.rank_hp_max(floor, rank)
                assert spawn.telegraph_tier == curves.hostile_telegraph_tier(floor)
                assert spawn.actor_kind is ActorKind.HOSTILE
                base = _expected_block(case, floor, f"{name}:{m}", spawn, stat_blocks)
                expected = encounters.resolve_build(floor, rank, base, spends).attributes.model_dump()
                carried = _block(spawn).model_dump()
                # The chip raise is _raises_only_the_top_body_and_only_as_far_as_needed's to judge.
                del expected["str"], carried["str"]
                assert carried == expected


def _drops_every_grunt_in_one_strike(floor: int, stat_blocks: bool) -> None:
    for case in _sweep(floor, stat_blocks):
        for spawn in case.spawns:
            if spawn.rank == "grunt":
                assert _one_strike(floor, _block(spawn).con) >= spawn.hp_max


class TestEveryGeneratedFloor:
    """The rules every floor holds, each checked over ``SEEDS``; together, so a floor's sweep is built once a gate."""

    @pytest.mark.parametrize("stat_blocks", [False, True])
    @pytest.mark.parametrize("floor", FLOORS)
    def test_a_generated_floor(self, floor: int, stat_blocks: bool) -> None:
        _places_the_whole_pool_up_to_the_rooms_capacity(floor, stat_blocks)
        _gives_each_encounter_a_room_to_itself(floor, stat_blocks)
        _comes_out_in_room_order(floor, stat_blocks)
        _draws_every_mix_and_every_bias(floor, stat_blocks)
        _composes_each_mix_as_it_is_named(floor, stat_blocks)
        _chips_with_its_first_encounter(floor, stat_blocks)
        _raises_only_the_top_body_and_only_as_far_as_needed(floor, stat_blocks)
        _spends_every_point_within_the_caps(floor, stat_blocks)
        _carries_what_its_spends_bought_once(floor, stat_blocks)
        _drops_every_grunt_in_one_strike(floor, stat_blocks)


class TestTables:
    @pytest.mark.parametrize(("floor", "pool"), [(0, 20), (1, 22), (5, 30), (9, 38), (15, 50), (201, 422)])
    def test_the_pool_is_twenty_plus_two_a_floor(self, floor: int, pool: int) -> None:
        assert encounters.floor_pool(floor) == pool

    @pytest.mark.parametrize(
        ("floor", "shift", "pool"),
        [
            (3, 0.0, 26),
            (3, 0.25, 33),
            (3, -0.25, 20),
            (3, 0.2, 31),
            (0, 0.25, 25),
            (0, -0.25, 15),
            (1, 0.25, 28),
            (1, -0.25, 17),
        ],
    )
    def test_a_shift_scales_the_pool_and_a_half_rounds_up(self, floor: int, shift: float, pool: int) -> None:
        """Floor 3 up (32.5) and floor 1 down (16.5) land on a half, which Python's ``round`` takes down to even."""
        assert encounters.floor_pool(floor, shift) == pool

    @pytest.mark.parametrize(
        ("floor", "cap"), [(0, 4), (1, 4), (2, 6), (3, 6), (4, 6), (5, 7), (15, 7), (OVERFLOW_FLOOR, 7)]
    )
    def test_the_cap_climbs_by_band(self, floor: int, cap: int) -> None:
        assert encounters.encounter_cap(floor) == cap

    @pytest.mark.parametrize(
        ("floor", "strike"),
        [(0, 12), (4, 12), (5, 11), (8, 11), (9, 10), (10, 10), (31, 6), (53, 2), (54, 2), (OVERFLOW_FLOOR, 2)],
    )
    def test_the_expected_strike_falls_with_the_floors_con_and_stops_at_the_scale(
        self, floor: int, strike: int
    ) -> None:
        assert encounters.expected_strike(floor) == strike

    @pytest.mark.parametrize(
        ("floor", "hp_maxes"),
        [
            (0, (10, 20, 30, 30)),
            (4, (10, 20, 30, 30)),
            (5, (9, 18, 27, 27)),
            (8, (9, 18, 27, 27)),
            (9, (8, 16, 25, 25)),
            (10, (8, 16, 25, 25)),
            (31, (5, 10, 15, 15)),
            (54, (1, 3, 5, 5)),
        ],
    )
    def test_a_ranks_hp_is_five_sixths_of_its_strikes(self, floor: int, hp_maxes: tuple[int, ...]) -> None:
        ranks: tuple[Rank, ...] = ("grunt", "heavy", "rare", "unique")
        assert tuple(encounters.rank_hp_max(floor, rank) for rank in ranks) == hp_maxes

    @pytest.mark.parametrize("rank", ["rare", "unique"])
    def test_a_rare_or_unique_falls_to_the_third_clean_strike(self, rank: Rank) -> None:
        for floor in range(101):
            strike = encounters.expected_strike(floor)
            assert 2 * strike < encounters.rank_hp_max(floor, rank) <= 3 * strike, floor

    def test_the_point_total_counts_ranked_bodies_only(self) -> None:
        (spawn, *_) = _sweep(3)[0].spawns
        heavies = spawn.model_copy(update={"rank": "heavy", "count": 3})
        unranked = spawn.model_copy(update={"rank": None, "encounter": None, "spends": None})

        assert encounters.point_total([heavies, unranked]) == 6
        assert encounters.encounter_pressure([heavies, unranked]) == encounters.encounter_pressure([heavies])


@cache
def _shifted(floor: int, shift: float) -> tuple[_Case, ...]:
    """``_sweep`` under a ``roster_mix`` of ``shift`` beside ``CON_ANSWER``, stat blocks on."""
    moves = FloorMoves(shift=shift, answer=CON_ANSWER)
    return tuple(
        _Case(
            seed,
            eligible_rooms(floor, seed),
            tuple(
                encounters.generate_encounters(floor, seed, eligible_rooms(floor, seed), stat_blocks=True, moves=moves)
            ),
        )
        for seed in SEEDS
    )


@pytest.mark.parametrize("shift", [0.25, -0.25])
@pytest.mark.parametrize("floor", [0, 1, 3, 5, 31, 61])
class TestAShiftedPool:
    """RFC 0021 A2: a shift moves how much is spent, and every rule of an unshifted floor still holds."""

    def test_it_places_the_shifted_pool_up_to_the_rooms_capacity(self, floor: int, shift: float) -> None:
        cap = encounters.encounter_cap(floor)
        for case in _shifted(floor, shift):
            assert _points(case.spawns) == min(encounters.floor_pool(floor, shift), cap * len(case.rooms))

    def test_caps_rooms_and_counts_are_not_scaled(self, floor: int, shift: float) -> None:
        for case in _shifted(floor, shift):
            groups = encounter_groups(case.spawns)
            stood_in = [{spawn.room for spawn in group} for group in groups.values()]
            assert all(_points(group) <= encounters.encounter_cap(floor) for group in groups.values())
            assert all(len(rooms) == 1 for rooms in stood_in)
            assert len(set().union(*stood_in)) == len(groups)
            assert set().union(*stood_in) <= set(case.rooms)
            assert all(spawn.count == 1 for spawn in case.spawns)

    def test_the_first_encounter_still_chips(self, floor: int, shift: float) -> None:
        for case in _shifted(floor, shift):
            chip = encounter_groups(case.spawns)[f"encounter:{floor}:0"]
            assert _points(chip) >= 4
            assert _mix(chip) != "grunts"
            assert _pressure(chip, [_block(spawn).str for spawn in chip]) >= 2.0

    def test_the_answer_applies_and_a_grunt_still_falls_to_one_strike(self, floor: int, shift: float) -> None:
        weights = roster.archetype_weights(CON_ANSWER)
        ceiling = curves.attribute_base(floor) + 8
        for case in _shifted(floor, shift):
            ordinals = member_ordinals(floor, case.seed, case.rooms, shift)
            for name, group in encounter_groups(case.spawns).items():
                for m, spawn in zip(ordinals[name], group, strict=True):
                    key = f"{name}:{m}"
                    rng = keyed_random(case.seed, floor, encounters.ARCHETYPE_KIND, key)
                    assert spawn.archetype == roster.draw_archetype(rng, weights)
                    drawn = expected_attributes(stat_block.HOSTILE_KIND, case.seed, floor, key, spawn.archetype).con
                    con = min(ATTRIBUTE_SCALE_MAX, drawn + 9 + 8 * _spends(spawn).count("guard"))
                    if spawn.rank == "grunt":
                        con = min(con, ceiling)
                        assert _one_strike(floor, con) >= spawn.hp_max
                    assert _block(spawn).con == con

    def test_equal_inputs_give_equal_encounters(self, floor: int, shift: float) -> None:
        moves = FloorMoves(shift=shift, answer=CON_ANSWER)
        for case in _shifted(floor, shift):
            rebuilt = encounters.generate_encounters(floor, case.seed, case.rooms, stat_blocks=True, moves=moves)
            assert rebuilt == list(case.spawns)


class TestDeterminism:
    @pytest.mark.parametrize("floor", [0, 3, 5, 15, OVERFLOW_FLOOR])
    def test_equal_inputs_give_equal_encounters(self, floor: int) -> None:
        cases = _sweep(floor, True)
        random.seed(1)
        keyed_random(7, floor, encounters.MIX_KIND, "encounter:other").random()

        for case in cases:
            rebuilt = encounters.generate_encounters(floor, case.seed, case.rooms, stat_blocks=True)
            assert rebuilt == list(case.spawns)

    @pytest.mark.parametrize("floor", [5, 15])
    def test_the_rebuilt_miniboss_floors_close_rooms(self, floor: int) -> None:
        chambers = {
            seed: sum(room.kind is RoomKind.CHAMBER for room in layout.generate_layout(floor, seed).rooms)
            for seed in SEEDS
        }

        assert any(len(eligible_rooms(floor, seed)) < count for seed, count in chambers.items())

    def test_all_but_the_hp_of_every_body_is_as_recorded(self) -> None:
        """A strike retune moves ``hp_max`` and nothing else: the draws, ranks, spends and points stay put."""
        lines = [
            json.dumps(spawn.model_dump(mode="json", exclude={"hp_max"}), sort_keys=True)
            for floor in PLACEMENT_FLOORS
            for stat_blocks in (False, True)
            for seed in SEEDS[:50]
            for spawn in encounters.generate_encounters(
                floor, seed, eligible_rooms(floor, seed), stat_blocks=stat_blocks
            )
        ]

        assert hashlib.sha256("\n".join(lines).encode()).hexdigest() == PLACEMENT_DIGEST

    def test_the_seed_moves_the_encounters(self) -> None:
        rooms = eligible_rooms(3, 7)

        assert encounters.generate_encounters(3, 7, rooms) != encounters.generate_encounters(3, 8, rooms)


class TestPlacement:
    def test_the_chip_encounter_is_not_tied_to_the_first_room(self) -> None:
        """The rooms fill in a keyed shuffle, so where the reserved encounter stands varies by seed."""
        stood_in = {
            case.rooms.index(spawn.room)
            for case in _sweep(3)
            for spawn in case.spawns
            if spawn.encounter == "encounter:3:0"
        }

        assert len(stood_in) > 1

    def test_a_deep_floor_fills_every_room_to_the_cap(self) -> None:
        for case in _sweep(OVERFLOW_FLOOR):
            groups = encounter_groups(case.spawns)
            assert len(case.rooms) == 24
            assert _points(case.spawns) == 168
            assert len(groups) == 24
            assert {_points(group) for group in groups.values()} == {7}

    def test_no_rooms_places_nothing(self) -> None:
        assert encounters.generate_encounters(3, 7, []) == []

    @pytest.mark.parametrize("floor", [10, 20])
    def test_a_boss_floor_places_nothing(self, floor: int) -> None:
        assert encounters.generate_encounters(floor, 7, ["room:1", "room:2"]) == []


class TestMixes:
    def test_a_bias_leans_without_shutting_a_mix_out(self) -> None:
        """The chip encounter is left out: it is never drawn from all three mixes."""
        drawn: dict[encounters.Mix, Counter[encounters.Mix]] = {bias: Counter() for bias in encounters.MIXES}
        for floor in (3, 5, 7):
            for case in _sweep(floor):
                bias = encounters.floor_bias(case.seed, floor)
                drawn[bias].update(
                    _mix(group)
                    for name, group in encounter_groups(case.spawns).items()
                    if name != f"encounter:{floor}:0"
                )

        for bias, counts in drawn.items():
            assert set(counts) == set(encounters.MIXES)
            own = counts[bias] / counts.total()
            others = [drawn[other][bias] / drawn[other].total() for other in encounters.MIXES if other != bias]
            assert own > 1.3 * max(others)


class TestChip:
    def test_a_raise_does_happen(self) -> None:
        """Without this the minimality test could pass by never seeing a raise."""
        raised = 0
        for case in _sweep(3, stat_blocks=True):
            chip = encounter_groups(case.spawns)["encounter:3:0"]
            ordinals = member_ordinals(3, case.seed, case.rooms)["encounter:3:0"]
            drawn = [
                _expected_block(case, 3, f"encounter:3:0:{m}", spawn, stat_blocks=True).str
                + 8 * _spends(spawn).count("might")
                for m, spawn in zip(ordinals, chip, strict=True)
            ]
            raised += [_block(spawn).str for spawn in chip] != drawn

        assert raised > 0

    def test_a_raise_stops_at_the_top_of_the_scale(self) -> None:
        """No reserved encounter is this weak; a lone grunt shows the raise ends rather than leaving the scale."""
        grunt = _sweep(3)[0].spawns[0].model_copy(update={"rank": "grunt", "spends": []})

        (raised,) = encounters._reach_chip([grunt])

        assert _block(raised).str == ATTRIBUTE_SCALE_MAX

    def test_the_first_of_the_highest_ranked_is_the_one_raised(self) -> None:
        """Generation lists the strongest first; the raise reads the ranks, not that order."""
        body = _sweep(3)[0].spawns[0].model_copy(update={"spends": [], "attributes": NEUTRAL_BLOCK})
        grunt, heavy = (body.model_copy(update={"rank": rank}) for rank in ("grunt", "heavy"))

        raised = encounters._reach_chip([grunt, heavy])

        assert [_block(spawn).str > ATTRIBUTE_NEUTRAL for spawn in raised] == [False, True]

    def test_a_pool_too_small_to_chip_is_spent_without_a_reservation(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setattr(encounters, "POOL_BASE", 3)
        monkeypatch.setattr(encounters, "POOL_PER_FLOOR", 0)

        built = [encounters.generate_encounters(3, seed, eligible_rooms(3, seed), stat_blocks=True) for seed in SEEDS]

        assert all(_points(spawns) == 3 for spawns in built)
        chips = [encounter_groups(spawns)["encounter:3:0"] for spawns in built]
        assert "grunts" in {_mix(chip) for chip in chips}
        assert min(encounters.encounter_pressure(chip) for chip in chips) < 2.0


class TestSpends:
    @pytest.mark.parametrize("floor", [0, 31])
    def test_nothing_bought_on_no_block_is_a_neutral_body(self, floor: int) -> None:
        build = encounters.resolve_build(floor, "heavy", None, [])

        assert build.attributes == NEUTRAL_BLOCK
        assert build.speed == 1.0
        assert build.strike_power == curves.hostile_strike_power(floor)

    def test_the_raises_stop_at_the_scale(self) -> None:
        strong = NEUTRAL_BLOCK.model_copy(update={"str": 95, "con": 95})

        build = encounters.resolve_build(3, "heavy", strong, ["might", "guard"])

        assert (build.attributes.str, build.attributes.con) == (100, 100)

    def test_only_a_grunts_guard_is_held_near_the_floors_base(self) -> None:
        spends: list[Spend] = ["guard", "guard"]

        assert encounters.resolve_build(3, "heavy", None, spends).attributes.con == 66
        assert encounters.resolve_build(3, "grunt", None, spends).attributes.con == 58


class TestAGruntFallsToOneStrike:
    @pytest.mark.parametrize("floor", [*range(31), 100])
    def test_at_every_archetype_jitter_guard_and_answer(self, floor: int) -> None:
        base = curves.attribute_base(floor)
        jitters = range(-stat_block.ATTRIBUTE_JITTER, stat_block.ATTRIBUTE_JITTER + 1)
        for archetype in roster.HOSTILE_ARCHETYPES:
            bias = stat_block.ATTRIBUTE_BIAS_BY_ARCHETYPE.get(archetype, {}).get("con", 0)
            for jitter in jitters:
                for strength in range(4):
                    drawn = min(100, base + bias + jitter + strength * stat_block.ANSWER_ATTRIBUTE_STEP)
                    block = NEUTRAL_BLOCK.model_copy(update={"con": drawn})
                    for guards in (0, 1):
                        spends: list[Spend] = ["guard"] * guards
                        con = encounters.resolve_build(floor, "grunt", block, spends).attributes.con
                        assert con <= base + 8
                        assert _one_strike(floor, con) >= encounters.rank_hp_max(floor, "grunt")

    def test_an_untrained_player_leaves_one_standing_on_three_deep_floors_only(self) -> None:
        """T2's neutral scenario: ``str`` 50 against the toughest grunt. E1 owns the three exceptions."""
        survivors = {
            floor
            for floor in range(101)
            if _plain_strike(ATTRIBUTE_NEUTRAL, min(ATTRIBUTE_SCALE_MAX, curves.attribute_base(floor) + 8))
            < encounters.rank_hp_max(floor, "grunt")
        }

        assert survivors == {30, 31, 37}


class TestStatBlocksAndTheAnswer:
    def test_resist_and_blow_type_ride_only_with_stat_blocks(self) -> None:
        for case in _sweep(3):
            assert all(spawn.resist is None and spawn.blow_type is None for spawn in case.spawns)
        for case in _sweep(3, stat_blocks=True):
            for spawn in case.spawns:
                assert spawn.resist == stat_block.RESIST_BY_ARCHETYPE.get(spawn.archetype)
                assert spawn.blow_type == stat_block.BLOW_TYPE_BY_ARCHETYPE.get(spawn.archetype)

    def test_without_stat_blocks_the_answer_is_ignored(self) -> None:
        for case in _sweep(3)[:20]:
            answered = encounters.generate_encounters(3, case.seed, case.rooms, moves=FloorMoves(answer=CON_ANSWER))
            assert tuple(answered) == case.spawns

    def test_without_stat_blocks_a_shift_applies_and_the_answer_beside_it_does_not(self) -> None:
        for case in _sweep(3)[:20]:
            both = FloorMoves(shift=0.25, answer=CON_ANSWER)
            shifted = encounters.generate_encounters(3, case.seed, case.rooms, moves=FloorMoves(shift=0.25))
            assert encounters.generate_encounters(3, case.seed, case.rooms, moves=both) == shifted
            assert _points(shifted) == 33

    @pytest.mark.parametrize("answer", [None, CON_ANSWER])
    def test_each_body_draws_its_own_archetype_under_the_answers_weights(self, answer: Answer | None) -> None:
        weights = None if answer is None else roster.archetype_weights(answer)
        for seed in SEEDS:
            moves = FloorMoves(answer=answer)
            spawns = encounters.generate_encounters(3, seed, eligible_rooms(3, seed), stat_blocks=True, moves=moves)
            ordinals = member_ordinals(3, seed, eligible_rooms(3, seed))
            for name, group in encounter_groups(spawns).items():
                for m, spawn in zip(ordinals[name], group, strict=True):
                    rng = keyed_random(seed, 3, encounters.ARCHETYPE_KIND, f"{name}:{m}")
                    assert spawn.archetype == roster.draw_archetype(rng, weights)

    def test_the_answer_raises_a_body_and_its_resistance(self) -> None:
        """A heavy or rare keeps the whole ``con`` raise; a grunt's is held by its cap."""
        moves = FloorMoves(answer=CON_ANSWER)
        spawns = encounters.generate_encounters(3, 7, eligible_rooms(3, 7), stat_blocks=True, moves=moves)

        ordinals = member_ordinals(3, 7, eligible_rooms(3, 7))
        for name, group in encounter_groups(spawns).items():
            for m, spawn in zip(ordinals[name], group, strict=True):
                drawn = expected_attributes(stat_block.HOSTILE_KIND, 7, 3, f"{name}:{m}", spawn.archetype)
                raised = drawn.con + 9 + 8 * _spends(spawn).count("guard")
                held = min(raised, curves.attribute_base(3) + 8) if spawn.rank == "grunt" else raised
                assert _block(spawn).con == held
                own = stat_block.RESIST_BY_ARCHETYPE.get(spawn.archetype, {}).get(DamageType.HEAT, 0.0)
                assert spawn.resist is not None
                assert spawn.resist[DamageType.HEAT] == own + 0.375

    def test_two_bodies_of_one_encounter_are_two_draws(self) -> None:
        grunts = [
            [_block(spawn) for spawn in group if spawn.rank == "grunt"]
            for case in _sweep(3, stat_blocks=True)[:20]
            for group in encounter_groups(case.spawns).values()
        ]
        packs = [pack for pack in grunts if len(pack) > 1]

        assert packs
        assert any(pack[0] != pack[1] for pack in packs)


class TestUniques:
    @staticmethod
    def _with_uniques(floor: int = 5) -> list[_Case]:
        return [case for case in _sweep(floor) if any(spawn.rank == "unique" for spawn in case.spawns)]

    def test_some_rares_are_unique_and_most_are_not(self) -> None:
        ranks = Counter(_rank(spawn) for floor in (3, 5, 7) for case in _sweep(floor) for spawn in case.spawns)

        assert 0.05 < ranks["unique"] / (ranks["unique"] + ranks["rare"]) < 0.15

    def test_only_a_unique_is_named_and_nothing_else_moves(self) -> None:
        for case in self._with_uniques():
            named = encounters.name_uniques(case.spawns, case.seed, 5, ())
            assert encounters.name_uniques(case.spawns, case.seed, 5, ()) == named
            assert [spawn.model_copy(update={"name": None}) for spawn in named] == list(case.spawns)
            assert all((spawn.name is not None) == (spawn.rank == "unique") for spawn in named)

    def test_a_name_already_on_the_floor_is_avoided(self) -> None:
        (case, *_) = self._with_uniques()
        free = rumors.NAMES[-1]

        named = encounters.name_uniques(case.spawns, case.seed, 5, set(rumors.NAMES) - {free})

        assert next(spawn.name for spawn in named if spawn.rank == "unique") == free

    def test_the_uniques_of_one_floor_share_no_name_while_the_pool_lasts(self) -> None:
        bodies = [
            case.spawns[0].model_copy(update={"rank": "unique", "encounter": f"e:{n}"})
            for n, case in enumerate(_sweep(5)[: len(rumors.NAMES)])
        ]

        names = {spawn.name for spawn in encounters.name_uniques(bodies, 7, 5, ())}

        assert names == set(rumors.NAMES)

    def test_each_unique_draws_from_its_own_entry(self) -> None:
        """Two uniques of one encounter are entries 0 and 1, so with every name taken their fallbacks differ."""
        spawn = _sweep(5)[0].spawns[0].model_copy(update={"rank": "unique", "encounter": "e"})
        fallbacks = {
            tuple(body.name for body in encounters.name_uniques([spawn, spawn], seed, 5, rumors.NAMES))
            for seed in range(10)
        }

        assert all(name in rumors.NAMES for pair in fallbacks for name in pair)
        assert any(first != second for first, second in fallbacks)

    def test_a_spawn_of_no_encounter_passes_through(self) -> None:
        neutral = _sweep(5)[0].spawns[0].model_copy(update={"rank": None, "encounter": None, "spends": None})

        assert encounters.name_uniques([neutral], 7, 5, ()) == [neutral]
