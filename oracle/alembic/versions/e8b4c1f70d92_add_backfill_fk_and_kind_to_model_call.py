"""add model_call.kind and the backfill job FK

The backfill pipeline (RFC 0001 C4) calls the model and, until now, recorded
nothing -- D-LLM requires the opposite. This adds the column that lets it, plus
the discriminator that makes an existing row say which pipeline produced it:
``job_id`` is shared by invention, teaching and evolution, so the FK alone
cannot answer that.

``kind`` lands in three steps rather than one because the table is already
populated. Added nullable, derived for every existing row, and only then made
``NOT NULL`` -- the alternative, a server default, would silently label the
whole history as whichever value was chosen.

Revision ID: e8b4c1f70d92
Revises: a7c3e91d5f28
Create Date: 2026-09-07

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision = "e8b4c1f70d92"
down_revision = "a7c3e91d5f28"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

_KIND = sa.Enum(
    "invention",
    "teaching",
    "evolution",
    "backfill",
    "mining",
    name="model_call_kind",
    native_enum=False,
)

_DERIVE_INVENTION_KINDS = sa.text(
    """
    UPDATE model_call
       SET kind = CASE
                    WHEN invention_job.parent_skill_id IS NOT NULL THEN 'evolution'
                    WHEN invention_job.teacher_persona_id IS NOT NULL THEN 'teaching'
                    ELSE 'invention'
                  END
      FROM invention_job
     WHERE model_call.job_id = invention_job.id
    """
)
"""Same precedence ``invention.service._job_kind`` applies: an evolution that was
also taught is an evolution, because the lineage is the stronger claim about
where the skill came from."""


def upgrade() -> None:
    op.add_column("model_call", sa.Column("kind", _KIND, nullable=True))
    op.execute(_DERIVE_INVENTION_KINDS)
    # No join needed: before this revision, a null job_id could only be a mining
    # call, since mining_job_id was the only other reference that existed.
    op.execute(sa.text("UPDATE model_call SET kind = 'mining' WHERE job_id IS NULL"))
    op.alter_column("model_call", "kind", existing_type=_KIND, nullable=False)

    op.add_column("model_call", sa.Column("backfill_job_id", sa.UUID(), nullable=True))
    op.create_foreign_key(
        "fk_model_call_backfill_job_id",
        "model_call",
        "backfill_job",
        ["backfill_job_id"],
        ["id"],
        ondelete="CASCADE",
    )
    op.create_index("ix_model_call_backfill_job_id", "model_call", ["backfill_job_id"], unique=False)
    op.create_check_constraint(
        "ck_model_call_exactly_one_job_ref",
        "model_call",
        "num_nonnulls(job_id, mining_job_id, backfill_job_id) = 1",
    )


def downgrade() -> None:
    op.drop_constraint("ck_model_call_exactly_one_job_ref", "model_call", type_="check")
    # Backfill rows survive as orphans (job_id=NULL, mining_job_id=NULL) once
    # backfill_job_id and kind are dropped below. The prior revision has no
    # CHECK requiring either to be non-null -- both are nullable there with no
    # constraint -- so this is an ordinary column drop, not a data hazard.
    op.drop_index("ix_model_call_backfill_job_id", table_name="model_call")
    op.drop_constraint("fk_model_call_backfill_job_id", "model_call", type_="foreignkey")
    op.drop_column("model_call", "backfill_job_id")
    op.drop_column("model_call", "kind")
