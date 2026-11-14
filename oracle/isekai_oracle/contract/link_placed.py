"""The placed attribute layer and the ``placement`` frame (RFC 0017 S3, proposal D-PLACED).

A body's attributes grow from use (``attributes`` on a ``refresh``, D-ATTR).
The placed layer is the points the player spends on attributes from a
level-up's allotment. ``Placed`` is that layer alone, reported beside
``attributes`` and never summed with it on the wire (the sum is A3's, on the
oracle side). ``PlacementPayload`` is the game-to-oracle frame that spends the
points; the oracle applies it from A3 (``services/placed_service.py``).

``PLACED_CEILING`` is an E1 placeholder (E1, #989, sets the real value), not a
product ruling. It mirrors the schema's ``placed_points`` and placement
``points`` maxima, and ``ContractAttributeChecks.PLACED_CEILING`` on the game
side; a retune edits all of them together.

Each frame here refuses only what its own payload can show. The cumulative
per-attribute total and the unspent balance need oracle state and are judged
by A3 (``domain/placed.py``); ordinals are not checked for ordering.
"""

from __future__ import annotations

from typing import Annotated, Literal

from pydantic import Field, field_validator

from isekai_oracle.contract.common import ContractModel, NonEmptyStr

PLACED_CEILING = 20
"""The per-attribute placed ceiling, an E1 placeholder (#989), not a product ruling."""

PlacedAttribute = Literal["dex", "str", "wis", "cha", "con", "lck"]
"""Any of the six attributes, ``common.ATTRIBUTES`` as a type; a test holds the two equal."""


class Placed(ContractModel):
    """The placed points on each of the six attributes, all six named together.

    Absent on a ``refresh`` means the refresh carries no placed layer, not that
    every attribute is zero, so the six keys are all required (the rule
    ``Attributes`` follows). Each is a whole number from 0 to ``PLACED_CEILING``.
    """

    dex: Annotated[int, Field(ge=0, le=PLACED_CEILING)]
    str: Annotated[int, Field(ge=0, le=PLACED_CEILING)]
    wis: Annotated[int, Field(ge=0, le=PLACED_CEILING)]
    cha: Annotated[int, Field(ge=0, le=PLACED_CEILING)]
    con: Annotated[int, Field(ge=0, le=PLACED_CEILING)]
    lck: Annotated[int, Field(ge=0, le=PLACED_CEILING)]


class PlacementPayload(ContractModel):
    """The game spending points from one level-up on one attribute (game-to-oracle).

    ``actor`` names the body, as every link frame does. ``level_up_ordinal``
    counts the body's level-ups from 1, as ``downing_ordinal`` counts downings;
    it restarts with every life and is not checked for ordering (A3).

    ``epoch`` is optional: the sending game process's own link epoch (#335),
    as ``death`` and ``panel_resolved`` carry it, because the game's ``seq``
    restarts at 1 with its process. It rides the frame, not the ``hello``, so
    a resend carries the same value on whichever connection it lands, and
    ``placed_service`` folds it into the placement's replay key. Absent means a
    game from before the field; it is never null.
    """

    actor: NonEmptyStr
    attribute: PlacedAttribute
    points: Annotated[int, Field(ge=1, le=PLACED_CEILING)]
    level_up_ordinal: Annotated[int, Field(ge=1)]
    epoch: NonEmptyStr | None = None

    @field_validator("epoch", mode="before")
    @classmethod
    def _epoch_is_absent_not_null(cls, value: object) -> object:
        """The schema has no null branch; ``DeathPayload.epoch``'s reason, and its fix."""
        if value is None:
            msg = "epoch must be omitted, not null: absent means a game from before the field"
            raise ValueError(msg)
        return value
