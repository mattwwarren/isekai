"""A world's place on the wheel (RFC 0010 D-WHEEL).

One row per world, created lazily by the first turn or reset and never by a
read or a generation: a world with no row reads as rotation 0, which is every
world until its first wipe. ``world`` is the natural key, the way ``run_id`` is
``Run``'s, so no surrogate id and no timestamps (``TimestampedTable`` wants a
UUID key this row has no use for).

``rotation`` is the ordinal a ``death`` close raises by one
(``floors/turn.py``); ``floor_record`` is keyed on ``(world, rotation, floor)``
so a turn never edits a stored floor. ``turning`` is set and cleared inside the
turn's single transaction, so no writer exposes it: A4 (#532) enqueues its
account job inside that transaction and leaves the flag as A1 does.

``account`` is the account from above (RFC 0010 A4), stored as the contract's
``Account`` serialized to JSON (``{"rotation": N, "text": ...}``) and written
only by ``floors.turn.apply_account`` when an account job lands, or cleared to
``NULL`` by ``reset_world``. Its inner ``rotation`` is the turn it was written
at, which trails this row's ``rotation`` while the job for the newest turn is
still pending; ``NULL`` is the shipped paragraph (``floors.turn.served_account``).

``moves`` is the rotation grammar's moves (RFC 0010 A5), stored as JSON
``{"rotation": N, "moves": [...]}`` (``floors.rotation_moves.dump_moves``) and
written only by ``floors.turn.apply_moves`` when a rotation job lands, or by a
``death`` close's turn storing the world's answer for the new rotation
(``floors.turn._settle_answer``, RFC 0013 A4), each with the same
compare-and-set on the rotation the account uses, or cleared to ``NULL`` by
``reset_world``. ``apply_moves`` keeps a stored answer for its rotation beside
the model's moves. Its inner ``rotation`` tags the turn the moves are for, so
moves for an earlier turn are never read for a later one; ``NULL`` means none.
Storage only, not wire contract: the moves inside it are the contract's
``RotationMove``, and the envelope is this row's.

``lost`` is the lost persona's descriptor for the world's newest turn (RFC
0019 A2), stored as JSON ``{"rotation": N, "floor": F, "name": ..., "facts":
K}`` (``floors.lost.dump_lost``), written only by a ``death`` close's turn
(``floors.turn._settle_lost``) with the same compare-and-set on the rotation,
and cleared to ``NULL`` by ``reset_world``. Generation reads it back for the
one floor it names (``floors.turn.stored_lost``). Storage only, not wire
contract; ``NULL`` means none.

``world_record`` is rank 8 in ``db/LOCK_ORDER.md``, taken after ``run``.
"""

from __future__ import annotations

import sqlalchemy as sa
from sqlmodel import Field, SQLModel


class WorldRecord(SQLModel, table=True):
    __tablename__ = "world_record"

    world: str = Field(primary_key=True)
    rotation: int = Field(default=0, nullable=False, sa_column_kwargs={"server_default": "0"})
    turning: bool = Field(default=False, nullable=False, sa_column_kwargs={"server_default": sa.false()})
    account: str | None = Field(default=None, sa_type=sa.Text, nullable=True)
    moves: str | None = Field(default=None, sa_type=sa.Text, nullable=True)
    lost: str | None = Field(default=None, sa_type=sa.Text, nullable=True)
