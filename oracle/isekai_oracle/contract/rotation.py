"""The rotation grammar -- the only vocabulary a turn of the wheel may use to grow the stair (RFC 0010).

This extends D-GEN and D-BACKLASH a third time: verbs are fixed, effects are a
grammar, backlashes are a grammar, and world moves are a grammar. A reply is
``{"moves": [...]}``, and anything outside the grammar refuses the whole reply.
Three ops ship, ``roster_mix``, ``add_standing`` and ``lean`` (RFC 0012
proposal D-LEAN, not yet in ARCHITECTURE.md). Extra rooms, a changed respawn
timer, a new floor event, a second stair and a named boss lineage are refused
until a later RFC adds them. How many moves one rotation may carry is a
budget, not part of this shape.

``shift``, the move ``floor`` and a lean's ``intensity`` and ``resilience`` are
typed strictly. ``ContractModel`` only forbids extra keys, and
``validate.check_document`` validates in lax mode, so a plain ``float`` would
take the string ``"0.1"`` that the schema and the game's
``ContractChecks.number`` both refuse; strict typing keeps the three verdicts
one. Strict ``int`` also refuses an integral float such as ``1.0`` that the
schema's ``integer`` accepts -- no fixture carries one, and the oracle's own
writers emit ints.
"""

from __future__ import annotations

from typing import Annotated, Literal, Self

from pydantic import Field, field_validator, model_validator

from isekai_oracle.contract.common import ContractModel, DamageType
from isekai_oracle.contract.floor import PersonaName

ROSTER_SHIFT_LIMIT = 0.25
"""The clamp on ``roster_mix.shift``, inclusive at both ends."""

LEAN_INTENSITY_MIN = 1
"""A lean's lowest ambient intensity, inclusive (RFC 0012 proposal D-LEAN, not yet in ARCHITECTURE.md).

Tuning, and a strict subset of S4's ambient bound (``common.WORLD_INTENSITY_MIN``
to ``WORLD_SCALE_MAX``, 1 to 100). Written in four places: ``rotation.json``'s
``lean_ambient``, this module, ``contract_rotation_checks.gd`` and the
rotation prompt, which formats it from here.
"""
LEAN_INTENSITY_MAX = 40
"""A lean's highest ambient intensity, inclusive: tuning, written where ``LEAN_INTENSITY_MIN`` is."""
LEAN_RESILIENCE_MIN = 0
"""A lean's lowest resilience, inclusive: tuning, a strict subset of S4's 0 to 100, written where the intensity is.

``0`` is present, not absent: a lean that sets it says the floor gives way at once.
"""
LEAN_RESILIENCE_MAX = 70
"""A lean's highest resilience, inclusive: tuning, written where ``LEAN_RESILIENCE_MIN`` is."""

MoveFloor = Annotated[int, Field(strict=True, ge=0)]


class RosterMix(ContractModel):
    """Shift one floor's hostile-to-standing ratio within the clamp.

    Positive shifts the floor's roster toward hostile; negative toward
    standing. The unit is a fraction of the roster. Applied by the floor
    generator when the rotation's floors are built, never to a stored floor.
    """

    op: Literal["roster_mix"]
    floor: MoveFloor
    shift: Annotated[float, Field(strict=True, ge=-ROSTER_SHIFT_LIMIT, le=ROSTER_SHIFT_LIMIT)]


class AddStanding(ContractModel):
    """Add one persona on one floor, kin to a persona who died there in the previous rotation.

    ``lineage`` is bounded the way a persona's own name is; whether it names
    anyone in the record is checked against the record, not here.
    """

    op: Literal["add_standing"]
    floor: MoveFloor
    lineage: PersonaName


class LeanAmbient(ContractModel):
    """A floor's standing type and intensity as a lean sets them.

    RFC 0012 proposal D-LEAN, not yet in ARCHITECTURE.md:
    ``floor.Ambient`` with the intensity narrowed to the lean's clamp. Both
    keys together. ``damage_type`` is any of the contract's five; which of them
    a reply may carry is ``floors.rotation_moves``', not the contract's.
    """

    damage_type: DamageType
    intensity: Annotated[int, Field(strict=True, ge=LEAN_INTENSITY_MIN, le=LEAN_INTENSITY_MAX)]


class Lean(ContractModel):
    """Set a later floor's standing ambient and its resilience (RFC 0012 proposal D-LEAN, not yet in ARCHITECTURE.md).

    Applied by the floor generator when the rotation's floors are built, never
    to a stored floor. At least one of ``ambient`` and ``resilience`` is
    present, and neither is ever null: absent means the lean leaves it unset.
    That the floor is one the previous run shaped is checked against the
    record, not here.
    """

    op: Literal["lean"]
    floor: MoveFloor
    ambient: LeanAmbient | None = None
    resilience: Annotated[int, Field(strict=True, ge=LEAN_RESILIENCE_MIN, le=LEAN_RESILIENCE_MAX)] | None = None

    @field_validator("ambient", "resilience", mode="before")
    @classmethod
    def _lean_half_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch for either: ``Floor._world_block_is_absent_not_null``'s reason and fix."""
        if value is None:
            msg = "ambient and resilience must be omitted, not null: absent means the lean leaves it unset"
            raise ValueError(msg)
        return value

    @model_validator(mode="after")
    def _says_something(self) -> Self:
        if self.ambient is None and self.resilience is None:
            msg = "a lean needs ambient or resilience"
            raise ValueError(msg)
        return self


RotationMove = Annotated[RosterMix | AddStanding | Lean, Field(discriminator="op")]


class Rotation(ContractModel):
    """One turn of the wheel's reply: the moves it makes, possibly none."""

    moves: list[RotationMove]
