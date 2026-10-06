"""The rotation grammar -- the only vocabulary a turn of the wheel may use to grow the stair (RFC 0010 (proposed)).

This extends D-GEN and D-BACKLASH a third time: verbs are fixed, effects are a
grammar, backlashes are a grammar, and world moves are a grammar. A reply is
``{"moves": [...]}``, and anything outside the grammar refuses the whole reply.
Two ops ship, ``roster_mix`` and ``add_standing``. Extra rooms, a changed
respawn timer, a new floor event, a second stair and a named boss lineage are
refused until a later RFC adds them. How many moves one rotation may carry is a
budget, not part of this shape.

``shift`` and the move ``floor`` are typed strictly. ``ContractModel`` only
forbids extra keys, and ``validate.check_document`` validates in lax mode, so a
plain ``float`` would take the string ``"0.1"`` that the schema and the game's
``ContractChecks.number`` both refuse; strict typing keeps the three verdicts
one. Strict ``int`` also refuses an integral float such as ``1.0`` that the
schema's ``integer`` accepts -- no fixture carries one, and the oracle's own
writers emit ints.
"""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import Field

from isekai_oracle.contract.common import ContractModel
from isekai_oracle.contract.floor import PersonaName

ROSTER_SHIFT_LIMIT = 0.25
"""The clamp on ``roster_mix.shift``, inclusive at both ends."""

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


RotationMove = Annotated[RosterMix | AddStanding, Field(discriminator="op")]


class Rotation(ContractModel):
    """One turn of the wheel's reply: the moves it makes, possibly none."""

    moves: list[RotationMove]
