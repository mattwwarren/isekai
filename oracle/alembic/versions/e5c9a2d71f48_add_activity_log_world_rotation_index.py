"""add activity_log world_rotation index

RFC 0010 D-MEMORY (proposed; ARCHITECTURE.md entry pending #538), #596.
``floors.turn.previous_run`` finds the run that turned a world's wheel to a
rotation from that turn's ``world_rotation`` audit row in ``activity_log``, a
table every other audited write shares. Until now only
``ix_activity_log_created_at`` could serve it, so the lookup walked the table
newest-first and a world with no matching row read all of it. This revision
adds one partial expression index,
``ix_activity_log_world_rotation`` on ``((details ->> 'world'),
(details ->> 'rotation'), created_at DESC, id) WHERE resource_type =
'world_rotation'``, whose column order is the lookup's ``ORDER BY``.

The query and this index must stay textually identical, or the planner
silently falls back to the ``created_at`` walk: both build their expressions
through ``details_text`` in ``isekai_oracle/models/activity_log.py``. It uses
``->>``, not ``jsonb_extract_path_text``, because Postgres reflects the
function form as ``VARIADIC ARRAY[...]`` and alembic's autogenerate then reports
the model's index as schema drift.

No data step and no deploy order: the index is built from the rows already
there, and code from this revision on reads the same rows with or without it.

Lock mode: a plain transactional ``CREATE INDEX`` takes a SHARE lock on
``activity_log`` for the build. INSERT, UPDATE and DELETE (every audit write,
which commits with its caller's primary write) wait for the build; reads are
unaffected. It is deliberately not ``CONCURRENTLY``: this tree has no
``autocommit_block``, and a failed concurrent build leaves an INVALID index.

Build bound: one sequential scan of ``activity_log`` plus a sort of the
matching rows only; the index is partial, so only ``world_rotation`` rows enter
it. The table is cold in v0.1.0 (a single world per instance), so this is
short.

Wait bound: ``SET LOCAL lock_timeout = '5s'`` bounds the time spent waiting for
the lock, not the scan, so a stuck writer fails the deploy loudly instead of
queueing every insert behind it. ``SET LOCAL`` lasts for the enclosing upgrade
transaction, so a revision stacked on this one in the same ``alembic upgrade``
also runs under that wait bound. The downgrade, a catalog-only ``DROP INDEX``,
has no wait bound.

Revision ID: e5c9a2d71f48
Revises: b7d2e4f19a83
Create Date: 2026-10-12

"""

from collections.abc import Sequence

import sqlalchemy as sa
from alembic import op

revision = "e5c9a2d71f48"
down_revision = "b7d2e4f19a83"
branch_labels: str | Sequence[str] | None = None
depends_on: str | Sequence[str] | None = None

ACTIVITY_LOG_WORLD_ROTATION_INDEX = "ix_activity_log_world_rotation"


def upgrade() -> None:
    op.execute("SET LOCAL lock_timeout = '5s'")
    op.create_index(
        ACTIVITY_LOG_WORLD_ROTATION_INDEX,
        "activity_log",
        [
            sa.text("(details ->> 'world')"),
            sa.text("(details ->> 'rotation')"),
            sa.text("created_at DESC"),
            "id",
        ],
        unique=False,
        postgresql_where=sa.text("resource_type = 'world_rotation'"),
    )


def downgrade() -> None:
    op.drop_index(
        ACTIVITY_LOG_WORLD_ROTATION_INDEX,
        table_name="activity_log",
        postgresql_where=sa.text("resource_type = 'world_rotation'"),
    )
