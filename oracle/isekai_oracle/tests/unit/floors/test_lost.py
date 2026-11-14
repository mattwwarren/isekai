"""The lost persona's descriptor, minted from the run that turned the wheel (RFC 0019 A2).

``floors.lost.mint`` is pure: admission is ``personas.admits`` and nothing
else, the floor is ``PreviousRun.deepest``, the fact count is
``curves.lost_fact_count``, and the name is a keyed catalog name plus an
epithet that claims only what the record states (R2, R3). The wording is the
operator's decision, so every template is asserted as a literal. No database,
no model.
"""

from __future__ import annotations

import random
import re

import pytest
from pydantic import ValidationError

from isekai_oracle.contract.floor import PERSONA_NAME_MAX_LEN
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import Fact, PreviousRun
from isekai_oracle.floors import curves, lost, personas, rumors
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.tests.helpers.run_records import (
    RITE,
    RITE_MOTIF,
    RITE_SKILL,
    bravest,
    death,
    make_previous_run,
    reached,
    rite,
)

KILL_AND_DEATH_CLAIMS = (
    "kill",
    "killed",
    "slew",
    "slain",
    "slay",
    "fell",
    "fallen",
    "felled",
    "died",
    "dies",
    "death",
    "dead",
    "perished",
    "murdered",
    "defeated",
    "struck",
)
"""Words an epithet may never use: the record proves no kill and no place of death (R3)."""

SWEEP = range(200)


def _claims(text: str) -> list[str]:
    words = set(re.findall(r"[a-z]+", text.lower()))
    return [word for word in KILL_AND_DEATH_CLAIMS if word in words]


def _minted(previous: PreviousRun | None, rotation: int = 1) -> lost.StoredLost:
    minted = lost.mint(previous, rotation)
    assert minted is not None
    return minted


def _split(name: str) -> tuple[str, str]:
    head, _, tail = name.partition(lost.EPITHET_SEPARATOR)
    return head, tail


def _sweep_names(facts: list[Fact], deepest_floor: int) -> list[str]:
    return [
        _minted(make_previous_run(facts, deepest_floor=deepest_floor, run_id=f"run:{index}")).name for index in SWEEP
    ]


class TestAdmission:
    @pytest.mark.parametrize(
        "previous",
        [
            None,
            make_previous_run(deepest_floor=3),
            make_previous_run(deepest_floor=10),
            make_previous_run(deepest_floor=11),
            make_previous_run(reached(12), deepest_floor=3),
            make_previous_run(deepest_floor=25),
        ],
        ids=["none", "deepest-3", "deepest-10", "deepest-11", "column-3-record-12", "deepest-25"],
    )
    def test_the_mint_is_admitted_exactly_when_personas_admits(self, previous: PreviousRun | None) -> None:
        assert (lost.mint(previous, 1) is not None) == personas.admits(previous)


class TestTheFields:
    def test_the_descriptor_names_the_rotation_the_floor_and_the_fact_count(self) -> None:
        minted = _minted(make_previous_run(deepest_floor=21), rotation=3)

        assert minted.rotation == 3
        assert minted.floor == 21
        assert minted.facts == curves.lost_fact_count(21)
        assert len(minted.name) <= PERSONA_NAME_MAX_LEN

    def test_the_floor_is_the_deeper_of_the_column_and_the_record(self) -> None:
        assert _minted(make_previous_run(reached(14), deepest_floor=12)).floor == 14

    def test_the_mint_is_deterministic(self) -> None:
        previous = make_previous_run(reached(17), deepest_floor=17)

        assert lost.mint(previous, 2) == lost.mint(previous, 2)

    def test_the_name_varies_with_the_run_and_the_rotation(self) -> None:
        by_run = {_minted(make_previous_run(deepest_floor=12, run_id=f"run:{index}")).name for index in range(50)}
        by_rotation = {
            _minted(make_previous_run(deepest_floor=12), rotation=rotation).name for rotation in range(1, 51)
        }

        assert len(by_run) > 1
        assert len(by_rotation) > 1


class TestTheWording:
    def test_the_epithet_templates_are_these_strings(self) -> None:
        assert lost.EPITHETS_REACHED == (
            "who reached floor {n}",
            "who got as far as floor {n}",
            "who went as deep as floor {n}",
        )
        assert lost.EPITHETS_BOSS == ("who got past the boss of floor {boss}", "who cleared floor {boss}")
        assert lost.EPITHETS_BESTED == ("in whose run {bravest} was bested", "whose run had {bravest} bested")
        assert lost.EPITHET_SEPARATOR == ", "

    def test_no_template_claims_a_kill_or_a_place_of_death(self) -> None:
        for template in (*lost.EPITHETS_REACHED, *lost.EPITHETS_BOSS, *lost.EPITHETS_BESTED):
            assert _claims(template) == [], template
        for name in _sweep_names([*reached(25), bravest(run_record.PATH_KILL, floor=24, name="Quill")], 25):
            assert _claims(name) == [], name

    @pytest.mark.parametrize(
        ("deepest", "boss"), [(11, 10), (20, 10), (21, 20), (30, 20), (31, 30), (100, 90), (101, 100)]
    )
    def test_the_boss_tier_names_the_last_boss_floor_below_the_deepest(self, deepest: int, boss: int) -> None:
        options = lost.name_options("Nim", deepest, None)

        assert f"Nim, who cleared floor {boss}" in options
        assert f"Nim, who got past the boss of floor {boss}" in options

    @pytest.mark.parametrize("deepest", [0, 5, 10])
    def test_below_the_gate_there_is_no_boss_tier(self, deepest: int) -> None:
        assert not [
            option for option in lost.name_options("Nim", deepest, None) if "boss" in option or "cleared" in option
        ]


class TestNameOptions:
    def test_a_seven_character_name_at_twelve_drops_got_past(self) -> None:
        assert lost.name_options("Halbrec", 12, None) == (
            "Halbrec, who reached floor 12",
            "Halbrec, who got as far as floor 12",
            "Halbrec, who went as deep as floor 12",
            "Halbrec, who cleared floor 10",
        )

    def test_a_five_character_name_at_one_hundred_keeps_all_five(self) -> None:
        options = lost.name_options("Oreni", 100, None)

        assert len(options) == 5
        assert "Oreni, who got past the boss of floor 90" in options
        assert len("Oreni, who got past the boss of floor 90") == PERSONA_NAME_MAX_LEN

    def test_a_three_digit_boss_drops_got_past_for_a_five_character_name(self) -> None:
        options = lost.name_options("Oreni", 101, None)

        assert len(options) == 4
        assert not [option for option in options if "got past" in option]

    def test_the_deep_boundary(self) -> None:
        assert lost.name_options("Halbrec", 100000, None) == (
            "Halbrec, who reached floor 100000",
            "Halbrec, who got as far as floor 100000",
            "Halbrec, who cleared floor 99990",
        )
        options = lost.name_options("Halbrec", 99999, None)
        assert len(options) == 4
        assert "Halbrec, who went as deep as floor 99999" in options
        assert len("Halbrec, who went as deep as floor 99999") == PERSONA_NAME_MAX_LEN

    @pytest.mark.parametrize("name", rumors.NAMES)
    def test_every_catalog_name_at_twelve(self, name: str) -> None:
        options = lost.name_options(name, 12, None)
        boss = {option for option in options if "floor 10" in option}

        expected = {f"{name}, who got past the boss of floor 10", f"{name}, who cleared floor 10"}
        assert boss == (expected if len(name) <= 5 else {f"{name}, who cleared floor 10"})
        assert all(len(option) <= PERSONA_NAME_MAX_LEN for option in options)

    def test_nothing_fits_at_an_absurd_depth_and_the_name_falls_back_bare(self) -> None:
        assert lost.name_options("Nim", 10**20, None) == ()
        minted = _minted(make_previous_run(deepest_floor=10**20))
        assert minted.name in rumors.NAMES
        assert lost.EPITHET_SEPARATOR not in minted.name

    def test_the_bested_tier(self) -> None:
        options = lost.name_options("Halbrec", 12, "Ashgate")

        assert options[-2:] == ("Halbrec, in whose run Ashgate was bested", "Halbrec, whose run had Ashgate bested")
        assert len(options[-2]) == PERSONA_NAME_MAX_LEN
        assert not [option for option in lost.name_options("Halbrec", 12, "B" * 40) if "bested" in option]


class TestTheName:
    @pytest.mark.parametrize("deepest", [12, 21, 25, 31])
    def test_an_empty_record_still_gets_a_drawn_name_and_an_epithet(self, deepest: int) -> None:
        boss = (deepest - 1) // curves.BOSS_FLOOR_INTERVAL * curves.BOSS_FLOOR_INTERVAL
        tails = {
            f"who reached floor {deepest}",
            f"who got as far as floor {deepest}",
            f"who went as deep as floor {deepest}",
            f"who got past the boss of floor {boss}",
            f"who cleared floor {boss}",
        }
        previous = make_previous_run(deepest_floor=deepest)

        name = _minted(previous).name
        head, tail = _split(name)

        assert head in rumors.NAMES
        assert tail in tails
        assert name in lost.name_options(head, deepest, None)

    @pytest.mark.parametrize("path", [run_record.PATH_KILL, "yield"])
    def test_a_bested_bravest_is_reachable_and_never_her_head(self, path: str) -> None:
        facts: list[Fact] = [bravest(path, floor=11, name="Quill")]
        names = _sweep_names(facts, 11)
        tails = {_split(name)[1] for name in names}

        assert "in whose run Quill was bested" in tails
        assert "whose run had Quill bested" in tails
        assert tails & {"who reached floor 11", "who got as far as floor 11", "who went as deep as floor 11"}
        assert tails & {"who got past the boss of floor 10", "who cleared floor 10"}
        assert all(_split(name)[0] != "Quill" for name in names)
        for name in names:
            head, _ = _split(name)
            assert name in lost.name_options(head, 11, "Quill")

    def test_the_deepest_bested_bravest_is_named(self) -> None:
        facts: list[Fact] = [
            bravest(run_record.PATH_KILL, floor=11, name="Quill"),
            bravest("follow", floor=14, name="Sowder"),
        ]
        tails = {_split(name)[1] for name in _sweep_names(facts, 14)}

        assert {"in whose run Sowder was bested", "whose run had Sowder bested"} <= tails
        assert not [tail for tail in tails if "Quill" in tail]

    def test_on_one_floor_the_smaller_name_is_named(self) -> None:
        facts: list[Fact] = [
            bravest(run_record.PATH_KILL, floor=12, name="Tallow", event_id="event:12:0"),
            bravest("yield", floor=12, name="Marrow", event_id="event:12:1"),
        ]
        tails = {_split(name)[1] for name in _sweep_names(facts, 12)}

        assert "whose run had Marrow bested" in tails
        assert not [tail for tail in tails if "Tallow" in tail]

    @pytest.mark.parametrize(("path", "name"), [("flee", "Quill"), (run_record.PATH_KILL, None)])
    def test_an_unbested_or_unnamed_bravest_is_never_named(self, path: str, name: str | None) -> None:
        facts: list[Fact] = [bravest(path, floor=11, name=name)]

        assert not [entry for entry in _sweep_names(facts, 11) if "bested" in entry]

    def test_no_rite_reaches_her_name(self) -> None:
        for name in _sweep_names([*reached(12), rite()], 12):
            assert RITE not in name
            assert RITE_SKILL not in name
            assert RITE_MOTIF not in name


class TestRecordNames:
    def test_victims_persona_killers_and_bravest_are_named(self) -> None:
        record = make_previous_run(
            [
                *death("Ashgate", "Tallow", floor=12),
                *death("  Nim  ", run_record.KILLER_ENEMY, floor=12, persona_id="persona:12:1"),
                *death(None, run_record.KILLER_PLAYER, floor=12, persona_id="persona:12:2"),
                bravest("yield", floor=12, name="Quill"),
                rite(name="Oreni"),
            ],
            deepest_floor=12,
        ).record

        assert lost.record_names(record) == frozenset({"Ashgate", "Tallow", "Nim", "Quill"})

    def test_a_previous_lost_full_name_also_excludes_her_bare_name(self) -> None:
        record = make_previous_run(death("Vess, who reached floor 14", "Petrel", floor=12), deepest_floor=12).record

        assert {"Vess, who reached floor 14", "Vess", "Petrel"} <= lost.record_names(record)

    def test_the_drawn_head_is_never_a_name_the_record_carries(self) -> None:
        victims = rumors.NAMES[:6]
        facts: list[Fact] = [
            fact
            for index, victim in enumerate(victims)
            for fact in death(victim, run_record.KILLER_ENEMY, floor=12, persona_id=f"persona:12:{index}")
        ]
        for name in _sweep_names(facts, 12):
            assert _split(name)[0] not in victims

    def test_a_record_with_no_names_still_yields_a_catalog_name(self) -> None:
        assert _split(_minted(make_previous_run(reached(12), deepest_floor=12)).name)[0] in rumors.NAMES

    def test_a_wholly_excluded_catalog_falls_back_to_the_first_keyed_pick(self) -> None:
        facts: list[Fact] = [
            fact
            for index, victim in enumerate(rumors.NAMES)
            for fact in death(victim, run_record.KILLER_ENEMY, floor=12, persona_id=f"persona:12:{index}")
        ]
        previous = make_previous_run(facts, deepest_floor=12, run_id="run:all-taken")
        pool = list(rumors.NAMES)
        rng: random.Random = keyed_random(1, previous.deepest, lost.LOST_NAME_KIND, previous.run_id)
        rng.shuffle(pool)

        assert _split(_minted(previous).name)[0] == pool[0]


class TestTheCodec:
    def test_it_round_trips(self) -> None:
        stored = lost.StoredLost(rotation=2, floor=14, name="Vess, who reached floor 14", facts=1)

        assert lost.load_lost(lost.dump_lost(stored)) == stored

    @pytest.mark.parametrize(
        "raw",
        [
            '{"rotation": 1, "floor": 12, "name": "Vess", "facts": 1, "extra": true}',
            '{"rotation": 1, "floor": 12, "name": "' + "V" * (PERSONA_NAME_MAX_LEN + 1) + '", "facts": 1}',
            '{"rotation": 1, "floor": 12, "name": "Vess", "facts": 5}',
            '{"rotation": 1, "floor": -1, "name": "Vess", "facts": 1}',
            "not json",
        ],
        ids=["extra", "long-name", "too-many-facts", "negative-floor", "garbage"],
    )
    def test_it_refuses_what_it_did_not_write(self, raw: str) -> None:
        with pytest.raises(ValidationError):
            lost.load_lost(raw)
