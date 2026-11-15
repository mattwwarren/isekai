"""A persona's disposition is keyed on the persona, not on the floor's stream.

Disposition is the one genuinely random per-persona field, so it is the one
that could have been drawn from ``generate_personas``'s shared ``rng``. Drawing
it there would shift every later draw on any floor with two or more personas,
rerolling personas a player may already have spoken to. These tests pin the
independence rather than the values.
"""

from __future__ import annotations

import pytest

from isekai_oracle.contract.common import DamageType, RumorAbout
from isekai_oracle.contract.floor import AttributeBlock, Persona, Spawn
from isekai_oracle.floors import curves, layout, rumors, stat_block
from isekai_oracle.floors import personas as personas_module
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.floors.persona_source import PersonaFlavor, RecordedPersonaSource
from isekai_oracle.tests.helpers.persona_allotment import fixed_persona_count
from isekai_oracle.tests.helpers.run_records import make_previous_run, rich_facts
from isekai_oracle.tests.helpers.stat_blocks import expected_attributes
from isekai_oracle.tests.unit.floors.conftest import _persona

pytestmark = pytest.mark.usefixtures("two_personas_per_floor")

ADMITTED = personas_module.PersonaDraw(admitted=True)
"""An admitted draw with no kin: the forced count applies (#1094)."""

_REAL_PERSONA_COUNT = curves.persona_count
"""The shipped curve, captured at import before ``two_personas_per_floor`` replaces it (#1094)."""

SEED = 20260906
FLOOR = 7


WARDEN_DISPOSITION = -0.4
PILGRIM_DISPOSITION = 0.3
VARIANCE = 0.2


@pytest.mark.parametrize(
    ("archetype", "expected"),
    [("warden", WARDEN_DISPOSITION), ("hermit", 0.0), ("pilgrim", PILGRIM_DISPOSITION)],
)
def test_an_anchored_archetype_always_gets_its_documented_disposition(archetype: str, expected: float) -> None:
    assert personas_module.persona_disposition(SEED, FLOOR, "persona:x", archetype) == expected


def test_an_unanchored_archetype_stays_inside_the_documented_variance() -> None:
    value = personas_module.persona_disposition(SEED, FLOOR, "persona:x", "lamplighter")

    assert -VARIANCE <= value <= VARIANCE


def test_an_unanchored_archetype_is_deterministic_for_the_same_key() -> None:
    first = personas_module.persona_disposition(SEED, FLOOR, "persona:x", "lamplighter")
    second = personas_module.persona_disposition(SEED, FLOOR, "persona:x", "lamplighter")

    assert first == second


def test_two_personas_on_one_floor_do_not_share_a_disposition() -> None:
    """Otherwise the field would be a floor-level constant wearing a per-persona name."""
    first = personas_module.persona_disposition(SEED, FLOOR, "persona:7:0", "lamplighter")
    second = personas_module.persona_disposition(SEED, FLOOR, "persona:7:1", "lamplighter")

    assert first != second


@pytest.mark.parametrize("count", [1, 3, 5])
def test_disposition_does_not_depend_on_how_many_other_personas_the_floor_has(
    monkeypatch: pytest.MonkeyPatch, count: int
) -> None:
    """The direct regression test for drawing from the shared stream.

    Changing ``persona_count`` moves every draw in ``generate_personas``'s
    shared stream, so a persona's room and archetype legitimately differ
    between these builds. Disposition must not: it has to stay exactly what
    the public keyed function returns for that persona's own identity, which
    is only true if the draw never touched the shared stream. This is also the
    equality ``floors.fill.fill_missing_fields`` relies on to fill a stored
    document without rebuilding it.
    """
    fixed_persona_count(monkeypatch, count)
    source = RecordedPersonaSource()
    graph = layout.generate_layout(FLOOR, SEED)
    pool = rumors.generate_rumor_pool(FLOOR, SEED, "the-warden", graph.rooms)

    people, _ = personas_module.generate_personas(
        personas_module.MintContext(FLOOR, SEED, 0),
        graph.rooms,
        source,
        pool,
        ADMITTED,
    )

    assert len(people) == count
    for persona in people:
        expected = personas_module.persona_disposition(SEED, FLOOR, persona.id, persona.archetype)
        assert persona.disposition == expected


def test_generated_personas_carry_the_floors_stat_curves() -> None:
    source = RecordedPersonaSource()
    graph = layout.generate_layout(FLOOR, SEED)
    pool = rumors.generate_rumor_pool(FLOOR, SEED, "the-warden", graph.rooms)

    people, _ = personas_module.generate_personas(
        personas_module.MintContext(FLOOR, SEED, 0),
        graph.rooms,
        source,
        pool,
        ADMITTED,
    )

    assert people
    assert all(persona.will_max == curves.persona_will_max(FLOOR) for persona in people)
    assert all(persona.hp_max == curves.persona_hp_max(FLOOR) for persona in people)


def test_a_floor_with_no_allotted_persona_mints_no_base_personas(monkeypatch: pytest.MonkeyPatch) -> None:
    fixed_persona_count(monkeypatch, 0)
    graph = layout.generate_layout(FLOOR, SEED)
    pool = rumors.generate_rumor_pool(FLOOR, SEED, "the-warden", graph.rooms)

    people, spawns = personas_module.generate_personas(
        personas_module.MintContext(FLOOR, SEED, 0),
        graph.rooms,
        RecordedPersonaSource(),
        pool,
        ADMITTED,
    )

    assert people == []
    assert spawns == []


def test_a_zero_count_floor_still_takes_a_lineage_persona_at_index_zero(monkeypatch: pytest.MonkeyPatch) -> None:
    """add_standing can place kin on a floor whose allotment is empty (RFC 0010 A5)."""
    fixed_persona_count(monkeypatch, 0)
    graph = layout.generate_layout(FLOOR, SEED)
    pool = rumors.generate_rumor_pool(FLOOR, SEED, "the-warden", graph.rooms)

    people, _ = personas_module.generate_personas(
        personas_module.MintContext(FLOOR, SEED, 0),
        graph.rooms,
        RecordedPersonaSource(),
        pool,
        personas_module.PersonaDraw(admitted=True, lineages=("Oreni",)),
    )

    [kin] = people
    assert kin.id == "persona:7:0"  # rotation 0 ids carry no rotation segment
    assert kin.lineage == "Oreni"


def test_the_allotment_is_asked_for_the_contexts_seed_and_rotation(monkeypatch: pytest.MonkeyPatch) -> None:
    """The count is the rotation's own draw, never the world's current rotation."""
    asked: list[tuple[int, int, int, bool]] = []

    def recorder(seed: int, rotation: int, floor: int, *, admitted: bool) -> int:
        asked.append((seed, rotation, floor, admitted))
        return 0

    monkeypatch.setattr(curves, "persona_count", recorder)
    graph = layout.generate_layout(FLOOR, SEED)
    pool = rumors.generate_rumor_pool(FLOOR, SEED, "the-warden", graph.rooms)

    personas_module.generate_personas(
        personas_module.MintContext(FLOOR, SEED, 1),
        graph.rooms,
        RecordedPersonaSource(),
        pool,
        ADMITTED,
    )

    assert asked == [(SEED, 1, FLOOR, True)]


def test_a_rotation_that_is_not_admitted_mints_no_base_persona(monkeypatch: pytest.MonkeyPatch) -> None:
    """On the real curve, with no forced count: floor 7 is rotation one's draw, held only when admitted."""
    monkeypatch.setattr(curves, "persona_count", _REAL_PERSONA_COUNT)
    graph = layout.generate_layout(FLOOR, SEED)
    pool = rumors.generate_rumor_pool(FLOOR, SEED, "the-warden", graph.rooms)
    context = personas_module.MintContext(FLOOR, SEED, 1)

    shut, shut_spawns = personas_module.generate_personas(
        context, graph.rooms, RecordedPersonaSource(), pool, personas_module.PersonaDraw(admitted=False)
    )
    admitted, _ = personas_module.generate_personas(
        context, graph.rooms, RecordedPersonaSource(), pool, personas_module.PersonaDraw(admitted=True)
    )

    assert FLOOR in curves.persona_floors(SEED, 1, curves.decade_of(FLOOR))
    assert shut == []
    assert shut_spawns == []
    assert len(admitted) == 1


def test_next_persona_id_skips_a_taken_index_even_when_the_taken_set_is_not_dense() -> None:
    """``len(taken)`` seeds the scan, but a retired gap means that index can already be taken."""
    existing = [_persona("persona:7:0"), _persona("persona:7:2")]

    assert personas_module.next_persona_id(FLOOR, existing, 0) == "persona:7:3"


def test_unused_persona_name_falls_back_to_the_shuffled_pools_first_entry_when_every_name_is_taken() -> None:
    """A floor with more personas than names has nothing free left to pick."""
    persona_id = "persona:7:99"
    existing = [_persona(f"persona:7:{i}", name=name) for i, name in enumerate(rumors.NAMES)]

    expected_pool = list(rumors.NAMES)
    keyed_random(SEED, FLOOR, "backfill-name", persona_id).shuffle(expected_pool)

    assert personas_module.unused_persona_name(SEED, FLOOR, persona_id, existing) == expected_pool[0]


def _blocked_personas(lineages: tuple[str, ...] = ()) -> tuple[list[Persona], list[Spawn]]:
    graph = layout.generate_layout(FLOOR, SEED)
    pool = rumors.generate_rumor_pool(FLOOR, SEED, "the-warden", graph.rooms)
    return personas_module.generate_personas(
        personas_module.MintContext(FLOOR, SEED, 0, stat_blocks=True),
        graph.rooms,
        RecordedPersonaSource(),
        pool,
        personas_module.PersonaDraw(admitted=True, lineages=lineages),
    )


def _expected_block(persona: Persona) -> AttributeBlock:
    return expected_attributes(stat_block.PERSONA_KIND, SEED, FLOOR, persona.id, persona.archetype)


class TestStatBlocks:
    """RFC 0012 A2: with the producer gate on, a persona's block is keyed on her own id."""

    def test_each_persona_carries_the_block_her_own_id_draws_and_no_resist(self) -> None:
        people, _ = _blocked_personas()

        assert people
        for persona in people:
            assert persona.attributes == _expected_block(persona)
            assert persona.resist is None
            assert "resist" not in persona.model_dump(mode="json")

    @pytest.mark.parametrize("count", [1, 3, 5])
    def test_a_block_does_not_depend_on_how_many_other_personas_the_floor_has(
        self, monkeypatch: pytest.MonkeyPatch, count: int
    ) -> None:
        fixed_persona_count(monkeypatch, count)

        people, _ = _blocked_personas()

        assert len(people) == count
        for persona in people:
            assert persona.attributes == _expected_block(persona)

    def test_a_lineage_leaves_the_base_personas_blocks_and_carries_its_own(self) -> None:
        base, _ = _blocked_personas()
        with_kin, _ = _blocked_personas(lineages=("Mara",))

        assert [persona.attributes for persona in with_kin[: len(base)]] == [persona.attributes for persona in base]
        kin = with_kin[-1]
        assert kin.lineage == "Mara"
        assert kin.attributes == _expected_block(kin)

    def test_her_spawn_carries_her_values(self) -> None:
        people, spawns = _blocked_personas()

        by_persona = {spawn.persona_id: spawn for spawn in spawns}
        for persona in people:
            spawn = by_persona[persona.id]
            assert spawn.attributes == persona.attributes
            assert spawn.resist == persona.resist

    def test_a_spawn_copies_a_resist_she_holds_and_shares_no_dict_with_her(self) -> None:
        persona = _persona("persona:7:0").model_copy(update={"resist": {DamageType.HEAT: 0.5}})

        spawn = personas_module.spawn_for(persona)

        assert spawn.resist == {DamageType.HEAT: 0.5}
        assert spawn.resist is not persona.resist

    def test_a_blockless_personas_spawn_carries_neither_key(self) -> None:
        """The explicit-``None`` trap: an absent block is omitted on the spawn, never passed as null."""
        dump = personas_module.spawn_for(_persona("persona:7:0")).model_dump(mode="json")

        assert "attributes" not in dump
        assert "resist" not in dump

    def test_the_default_context_derives_no_block(self) -> None:
        graph = layout.generate_layout(FLOOR, SEED)
        pool = rumors.generate_rumor_pool(FLOOR, SEED, "the-warden", graph.rooms)

        people, spawns = personas_module.generate_personas(
            personas_module.MintContext(FLOOR, SEED, 0),
            graph.rooms,
            RecordedPersonaSource(),
            pool,
            ADMITTED,
        )

        for body in [*people, *spawns]:
            dump = body.model_dump(mode="json")
            assert "attributes" not in dump
            assert "resist" not in dump

    def test_a_gate_on_backfill_carries_the_block_its_new_id_draws(self) -> None:
        existing = [_persona("persona:7:0")]

        replacement = personas_module.backfill_persona(
            personas_module.MintContext(FLOOR, SEED, 0, stat_blocks=True),
            room="room-a",
            text="a voice",
            existing=existing,
        )

        assert replacement.id == "persona:7:1"
        assert replacement.attributes == _expected_block(replacement)
        assert replacement.resist is None

    def test_a_gate_off_backfill_carries_none_and_is_todays(self) -> None:
        existing = [_persona("persona:7:0")]
        blocked = personas_module.backfill_persona(
            personas_module.MintContext(FLOOR, SEED, 0, stat_blocks=True),
            room="room-a",
            text="a voice",
            existing=existing,
        )

        plain = personas_module.backfill_persona(
            personas_module.MintContext(FLOOR, SEED, 0), room="room-a", text="a voice", existing=existing
        )

        assert "attributes" not in plain.model_dump(mode="json")
        assert plain == blocked.model_copy(update={"attributes": None})

    def test_a_blocked_persona_survives_the_dump_and_revalidate_round_trip(self) -> None:
        """The backfill and persona-text jobs revalidate ``model_dump() | {"text": ...}``; a block rides it."""
        people, _ = _blocked_personas()
        persona = people[0]

        revalidated = Persona.model_validate(persona.model_dump() | {"text": "a new line"})

        assert revalidated.attributes == persona.attributes
        assert revalidated.text == "a new line"


class TestWanderers:
    """RFC 0019 A3, D-WANDER as proposed: a wanderer is a persona that carries a ``kind``."""

    def test_the_stamp_is_the_adventurer_kind(self) -> None:
        assert personas_module.adventurer_kind_fields() == {"kind": "adventurer"}

    def test_a_persona_is_a_wanderer_exactly_when_it_carries_a_kind(self) -> None:
        assert not personas_module.is_wanderer(_persona("persona:7:0"))
        assert personas_module.is_wanderer(_persona("persona:7:0").model_copy(update={"kind": "adventurer"}))
        assert personas_module.is_wanderer(_persona("persona:7:0").model_copy(update={"kind": "lost"}))

    @pytest.mark.parametrize(
        ("persona_id", "floor"),
        [("persona:0:0", 0), ("persona:7:12", 7), ("persona:r1:7:0", 7), ("persona:r23:30:1", 30)],
    )
    def test_the_home_floor_is_read_off_the_id(self, persona_id: str, floor: int) -> None:
        assert personas_module.persona_floor(persona_id) == floor

    @pytest.mark.parametrize("rotation", [0, 1, 9])
    @pytest.mark.parametrize("floor", [0, 7, 30])
    def test_persona_floor_round_trips_with_persona_id(self, rotation: int, floor: int) -> None:
        minted = personas_module.persona_id(rotation, floor, 3)

        assert personas_module.persona_floor(minted) == floor
        assert personas_module.persona_rotation(minted) == rotation

    @pytest.mark.parametrize(
        "persona_id", ["", "persona:x:0", "persona:r0:7:0", "player:abc", "persona:7", "persona:7:0:1"]
    )
    def test_an_unrecognised_id_has_no_home_floor(self, persona_id: str) -> None:
        assert personas_module.persona_floor(persona_id) is None

    def test_generated_base_personas_carry_the_adventurer_kind(self) -> None:
        graph = layout.generate_layout(FLOOR, SEED)
        pool = rumors.generate_rumor_pool(FLOOR, SEED, "the-warden", graph.rooms)

        people, _ = personas_module.generate_personas(
            personas_module.MintContext(FLOOR, SEED, 0),
            graph.rooms,
            RecordedPersonaSource(),
            pool,
            personas_module.PersonaDraw(admitted=True, lineages=("Ashgate",)),
        )

        assert len(people) == 3
        assert {persona.kind for persona in people} == {"adventurer"}
        assert all(personas_module.is_wanderer(persona) for persona in people)

    def test_a_backfill_replacement_is_not_a_wanderer(self) -> None:
        replacement = personas_module.backfill_persona(
            personas_module.MintContext(FLOOR, SEED, 0),
            room="room-a",
            text="a voice",
            existing=[_persona("persona:7:0")],
        )

        assert replacement.kind is None
        assert not personas_module.is_wanderer(replacement)

    def test_an_adventurers_hints_exclude_player_rumors(self) -> None:
        graph = layout.generate_layout(FLOOR, SEED)
        base = rumors.generate_rumor_pool(FLOOR, SEED, "the-warden", graph.rooms)
        pool = rumors.mint_record_rumors(
            base, FLOOR, SEED, make_previous_run(rich_facts(FLOOR), deepest_floor=FLOOR), 2
        )
        seen: list[tuple[str, ...]] = []

        class _Spy(RecordedPersonaSource):
            def personas(self, seed: int, count: int, flavor: PersonaFlavor) -> list[str]:
                seen.append(tuple(flavor.rumor_hints))
                return super().personas(seed, count, flavor)

        personas_module.generate_personas(
            personas_module.MintContext(FLOOR, SEED, 1), graph.rooms, _Spy(), pool, ADMITTED
        )

        player_texts = {rumor.text for rumor in pool if rumor.about is RumorAbout.PLAYER}
        assert player_texts
        assert seen
        assert all(not player_texts & set(hints) for hints in seen)
        assert all(set(hints) == {rumor.text for rumor in base} for hints in seen)
