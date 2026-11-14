"""A rotation's seed and the ids it mints (AC6 and the unit rules of the wheel).

RFC 0010 D-WHEEL. A rotation's
seed is the world seed turned by keyed RNG, the identity at rotation zero. From
rotation one a persona id carries its rotation (``persona:r{rotation}:{floor}:
{index}``), so nothing keyed on a persona crosses a turn; event ids and the
floor id never carry one. The rotation in a minted id is always the rotation
of the document being built or backfilled, which is why every mint site takes
it with no default.
"""

from __future__ import annotations

import inspect
import re

import pytest

from isekai_oracle.contract import validate
from isekai_oracle.contract.floor import Persona
from isekai_oracle.floors import curves
from isekai_oracle.floors import personas as personas_module
from isekai_oracle.floors.document import build_floor_document
from isekai_oracle.floors.keyed_rng import keyed_random
from isekai_oracle.floors.persona_source import RecordedPersonaSource
from isekai_oracle.floors.service import SEED_MASK, seed_for_rotation, seed_for_world
from isekai_oracle.tests.helpers.stat_blocks import expected_attributes
from isekai_oracle.tests.unit.floors.conftest import SEED, WORLD, _build, _persona

BACKFILL_FLOOR = 3


class TestSeedForRotation:
    def test_rotation_zero_is_the_identity(self) -> None:
        assert seed_for_rotation(SEED, 0) == SEED

    def test_it_is_deterministic_distinct_per_rotation_and_in_range(self) -> None:
        seeds = [seed_for_rotation(SEED, rotation) for rotation in range(6)]

        assert seeds == [seed_for_rotation(SEED, rotation) for rotation in range(6)]
        assert len(set(seeds)) == len(seeds)
        assert all(0 <= seed <= SEED_MASK for seed in seeds)

    def test_seed_for_world_at_rotation_zero_is_the_world_seed(self) -> None:
        assert seed_for_world(WORLD, 0) == seed_for_world(WORLD)
        assert seed_for_world(WORLD, 1) == seed_for_rotation(seed_for_world(WORLD), 1)


class TestPersonaIds:
    @pytest.mark.parametrize(
        ("persona_id", "rotation"),
        [
            ("persona:3:0", 0),
            ("persona:r1:3:0", 1),
            ("persona:r12:3:0", 12),
            ("persona:r0:3:0", 0),
            ("persona:x", 0),
            ("persona:r:3:0", 0),
            ("persona:0", 0),
        ],
    )
    def test_a_persona_ids_rotation(self, persona_id: str, rotation: int) -> None:
        assert personas_module.persona_rotation(persona_id) == rotation

    def test_rotation_zero_mints_todays_id(self) -> None:
        assert personas_module.persona_id(0, 3, 4) == "persona:3:4"
        assert personas_module.persona_id(2, 3, 4) == "persona:r2:3:4"

    @pytest.mark.parametrize("rotation", range(6))
    def test_the_rotation_round_trips(self, rotation: int) -> None:
        assert personas_module.persona_rotation(personas_module.persona_id(rotation, 3, 1)) == rotation

    def test_next_persona_id_mints_the_documents_rotation_and_skips_taken_indices(self) -> None:
        existing = [_persona("persona:r1:3:0"), _persona("persona:r1:3:2")]

        assert personas_module.next_persona_id(BACKFILL_FLOOR, existing, 1) == "persona:r1:3:3"


def _expected_backfill(
    context: personas_module.MintContext, persona_id: str, existing: list[Persona], *, stat_blocks: bool = False
) -> Persona:
    """The replacement as the keyed draws define it, independent of ``backfill_persona``'s own code.

    With ``stat_blocks`` the block is recomputed from the replacement's own
    ``persona-attributes`` stream over the floor's attribute base (RFC 0012 A2).
    """
    archetype = keyed_random(context.seed, context.floor, "backfill-archetype", persona_id).choice(
        list(personas_module.PERSONA_ARCHETYPES)
    )
    persona = Persona(
        id=persona_id,
        name=personas_module.unused_persona_name(context.seed, context.floor, persona_id, existing),
        room="room-a",
        archetype=archetype,
        text="a voice",
        rumors=[],
        disposition=personas_module.persona_disposition(context.seed, context.floor, persona_id, archetype),
        will_max=curves.persona_will_max(context.floor),
        hp_max=curves.persona_hp_max(context.floor),
    )
    if not stat_blocks:
        return persona
    block = expected_attributes("persona-attributes", context.seed, context.floor, persona_id, archetype)
    return Persona.model_validate(persona.model_dump() | {"attributes": block.model_dump()})


class TestBackfillPersona:
    def test_a_rotation_one_backfill_mints_an_r1_id(self) -> None:
        existing = [_persona("persona:r1:3:0")]
        context = personas_module.MintContext(BACKFILL_FLOOR, SEED, 1)

        replacement = personas_module.backfill_persona(context, room="room-a", text="a voice", existing=existing)

        assert replacement == _expected_backfill(context, "persona:r1:3:1", existing)

    def test_a_rotation_zero_backfill_is_todays(self) -> None:
        existing = [_persona("persona:3:0")]
        context = personas_module.MintContext(BACKFILL_FLOOR, SEED, 0)

        replacement = personas_module.backfill_persona(context, room="room-a", text="a voice", existing=existing)

        assert replacement == _expected_backfill(context, "persona:3:1", existing)

    @pytest.mark.parametrize("rotation", [0, 1])
    def test_a_gate_on_backfill_carries_the_block_its_new_id_draws(self, rotation: int) -> None:
        """RFC 0012 A2: the replacement's block is keyed on the id it is minted with, in its document's rotation."""
        existing = [_persona(personas_module.persona_id(rotation, BACKFILL_FLOOR, 0))]
        context = personas_module.MintContext(BACKFILL_FLOOR, SEED, rotation, stat_blocks=True)

        replacement = personas_module.backfill_persona(context, room="room-a", text="a voice", existing=existing)

        expected_id = personas_module.persona_id(rotation, BACKFILL_FLOOR, 1)
        assert replacement == _expected_backfill(context, expected_id, existing, stat_blocks=True)
        assert replacement.attributes is not None


class TestTheRotationIsRequiredWhereverAnIdIsMinted:
    """O8: a forgotten rotation must fail loudly, never mint a rotation-zero id on a rotation-N document."""

    def test_mint_context_has_no_default_rotation(self) -> None:
        rotation = inspect.signature(personas_module.MintContext).parameters["rotation"]
        assert rotation.default is inspect.Parameter.empty

    def test_next_persona_id_has_no_default_rotation(self) -> None:
        rotation = inspect.signature(personas_module.next_persona_id).parameters["rotation"]
        assert rotation.default is inspect.Parameter.empty

    def test_build_floor_document_has_no_default_rotation(self) -> None:
        rotation = inspect.signature(build_floor_document).parameters["rotation"]
        assert rotation.default is inspect.Parameter.empty


class TestARotationOneFloor:
    @pytest.mark.parametrize("floor", [5, 7])
    @pytest.mark.usefixtures("two_personas_per_floor")
    def test_it_carries_its_rotation_and_r1_personas_and_keeps_the_event_ids(self, floor: int) -> None:
        source = RecordedPersonaSource()
        rotation_zero = _build(floor, source)
        rotation_one = _build(floor, source, seed=seed_for_rotation(SEED, 1), rotation=1)

        dump = rotation_one.model_dump(mode="json")
        assert rotation_one.rotation == 1
        assert dump["rotation"] == 1
        assert rotation_one.id == rotation_zero.id
        assert rotation_one.personas
        assert all(re.fullmatch(rf"persona:r1:{floor}:\d+", persona.id) for persona in rotation_one.personas)
        assert [event.id for event in rotation_one.events] == [event.id for event in rotation_zero.events]
        check = validate.check_document("floor", dump)
        assert check.schema_valid, check.detail
        assert check.pydantic_valid, check.detail

    def test_rotation_zero_omits_the_key(self) -> None:
        assert "rotation" not in _build(7, RecordedPersonaSource()).model_dump(mode="json")

    def test_the_turned_seed_builds_a_different_room_graph(self) -> None:
        source = RecordedPersonaSource()
        rotation_zero = _build(7, source)
        rotation_one = _build(7, source, seed=seed_for_rotation(SEED, 1), rotation=1)

        assert (rotation_one.rooms, rotation_one.edges) != (rotation_zero.rooms, rotation_zero.edges)

    @pytest.mark.usefixtures("two_personas_per_floor")
    def test_its_personas_hold_rumors_of_their_own_pool(self) -> None:
        rotation_one = _build(7, RecordedPersonaSource(), seed=seed_for_rotation(SEED, 1), rotation=1)

        pool = {rumor.id for rumor in rotation_one.rumors}
        assert all(set(persona.rumors) <= pool for persona in rotation_one.personas)
