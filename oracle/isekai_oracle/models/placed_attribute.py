"""One attribute of a body's placed layer (RFC 0017 A3, proposal D-PLACED, not yet in ARCHITECTURE.md).

The placed layer is the points a player spends on attributes from its
level-ups, summed onto the use-derived attributes on the neutral scale
(``domain/placed.add_placed``, D-ATTR). It is per body: ``(actor,
body_ordinal)`` names a ``body`` row, and every reader joins the open body
on those two columns, so a closed body's rows stay as history nothing reads
again. The first accepted placement creates all six rows at zero, so a row's
existence means "this body has a placed layer", and a death's decay keeps a
row at zero rather than deleting it.

``points`` is the layer, which decays at every death (D-DEATH, R3).
``life_spent`` and ``life_ordinal`` are the accounting for the body's unspent
balance in the current life (the sum of ``life_spent`` and the highest
``life_ordinal`` over the six rows); a death zeroes both on every row (R2).

No ceiling CHECK, so a retune of ``contract.link_placed.PLACED_CEILING`` (an
E1 placeholder) never needs a migration; the oracle holds the cap. No foreign
key and no timestamps, after ``SkillPairCount``: the composite key is the only
identity a row has. Never pruned (see the retention clause in
``oracle/CLAUDE.md``). Rank 2a in ``db/LOCK_ORDER.md``.
"""

from __future__ import annotations

import sqlalchemy as sa
from sqlmodel import Field, SQLModel


class PlacedAttribute(SQLModel, table=True):
    __tablename__ = "placed_attribute"

    actor: str = Field(primary_key=True)
    body_ordinal: int = Field(primary_key=True)
    attribute: str = Field(primary_key=True)
    points: int = Field(default=0, nullable=False, sa_column_kwargs={"server_default": "0"})
    life_spent: int = Field(default=0, nullable=False, sa_column_kwargs={"server_default": "0"})
    life_ordinal: int = Field(default=0, nullable=False, sa_column_kwargs={"server_default": "0"})

    __table_args__ = (
        sa.CheckConstraint("body_ordinal >= 0", name="ck_placed_attribute_body_ordinal_non_negative"),
        sa.CheckConstraint("points >= 0", name="ck_placed_attribute_points_non_negative"),
        sa.CheckConstraint("life_spent >= 0", name="ck_placed_attribute_life_spent_non_negative"),
        sa.CheckConstraint("life_ordinal >= 0", name="ck_placed_attribute_life_ordinal_non_negative"),
    )
