"""Per-actor vital credit: the persisted side of RFC 0004 A2 (#185), widened since.

One row per ``(actor, kind)``, the direct structural sibling of
``verb_proficiency``. A separate table rather than two more members on
``Verb``: D-VERBS fixes the verbs at thirteen and the whole engine reads that
enum as closed, so smuggling two non-verbs into that column would quietly widen
a contract the game validates against.

``actor`` is the opaque contract-side id, not an ``app_user`` foreign key, for
``verb_proficiency``'s reason: players and NPCs share one namespace and neither
has a row to reference. Crediting is symmetric across actor kinds (D-MANA), so
a hostile earns these rows exactly as a player does; how long an ephemeral
hostile's rows are kept is ``services/retention_service.py``'s rule (#210).
"""

from __future__ import annotations

import enum

import sqlalchemy as sa
from sqlmodel import Field, SQLModel

from isekai_oracle.domain.credit import proficiency_from_use_count
from isekai_oracle.models.base import TimestampedTable


class VitalKind(enum.StrEnum):
    """What credit grows directly on a body.

    ``LUCK`` is the odd one out: not a pool the body spends, but the tally of
    red rolls it has survived, which D-ATTR reads as the ``lck`` attribute.
    It lives here rather than in a table of its own because it is credited on
    the same events, decayed by the same death (D-DEATH), and read back by the
    same gate -- three behaviours it would otherwise have to restate.

    ``CALM`` is here for LUCK's reason and grows on nothing else's trigger: it
    is credited by a ``meditate`` frame rather than by a pool movement, and it
    feeds no pool and no attribute -- it sets how deep a meditation reaches
    (D-CALM) and nothing more. What it does share is the decay and the read-back
    gate, which is what earns it a row in this table.

    ``BODY`` is the grown body pool, credited by dex-governing verbs (dodge,
    jump, sneak, parry); ``MANA`` is the grown mana pool, credited by mana spent
    in combat and survived (RFC 0015 A2). Both are floored at the untrained
    baseline by a death's decay (``domain.vitals.UNTRAINED_PROFICIENCY``).
    """

    VITALITY = "vitality"
    RESOLVE = "resolve"
    LUCK = "luck"
    CALM = "calm"
    BODY = "body"
    MANA = "mana"


class VitalCreditBase(SQLModel):
    """Cumulative weighted pool movement, and the proficiency it maps to."""

    actor: str = Field(nullable=False)
    kind: VitalKind = Field(
        sa_column=sa.Column(
            # Adding a member to VitalKind needs no migration while this stays
            # a non-native enum: native_enum=False renders the column as
            # VARCHAR, and create_constraint has defaulted to False since
            # SQLAlchemy 1.4, so no CHECK pins the value set and a revision
            # widening it would have nothing to run. Switching to a native
            # enum, or turning create_constraint back on, is what would make
            # the next member a schema change. The rendered VARCHAR is sized by
            # the longest value the type was created with ("vitality", 8), so a
            # member longer than that is the other thing that would need one --
            # "luck", "calm", "body" and "mana" all fit.
            #
            # values_callable, for the reason VerbProficiency.verb uses it: a
            # row read raw out of Postgres should speak the contract's own
            # lowercase vocabulary, not SQLAlchemy's default of member names.
            sa.Enum(
                VitalKind,
                name="vital_kind",
                native_enum=False,
                values_callable=lambda enum_cls: [member.value for member in enum_cls],
            ),
            nullable=False,
        )
    )
    use_count: float = Field(default=0.0, nullable=False)
    proficiency: float = Field(default_factory=lambda: proficiency_from_use_count(0.0), nullable=False)


class VitalCredit(TimestampedTable, VitalCreditBase, table=True):
    __tablename__ = "vital_credit"

    __table_args__ = (
        sa.UniqueConstraint("actor", "kind", name="uq_vital_credit_actor_kind"),
        sa.Index("ix_vital_credit_actor", "actor"),
    )


class VitalCreditDelta(VitalCreditBase):
    """One credited event's effect on a vital row, mirroring ``ProficiencyDelta``.

    ``use_count`` and ``proficiency`` are the row's values *after* the update;
    ``credit`` is what this single event contributed. ``event_id`` names the
    event it was credited for, so a caller can tell a fresh credit from a
    replayed one without re-deriving the ledger's verdict.
    """

    event_id: str
    credit: float
