"""How often two held skills have been paired by an event, for the fuse offer (RFC 0015 A5, proposal D-FUSE).

One row per unordered pair of one actor's skills, stored in canonical order:
``elder_id`` is the skill granted earlier (``granted_at``, a tie broken by id),
``younger_id`` the other, so ``(a, b)`` and ``(b, a)`` are one row. The count is
incremented once per credited event that pairs them (``domain/skill_pairs.py``)
and the offer lists a pair at ``skill_progress.FUSE_PAIR_COUNT``.

No foreign key to ``skills``, matching ``invention_job.parent_skill_id``: a
skill's death or its fusion deletes its pair rows in the same transaction
(``skill_pair_service.delete_pairs_for``), and the counting step reads the held
skills without a ``skills`` lock, so a row can briefly name a skill that has
just gone. That orphan is tolerated and never listed: skill ids are never
reused and the read drops a pair with a skill that is not held.

Deliberately not a ``TimestampedTable``, for ``ActorEventWindow``'s reason: the
composite key is the only identity a row has.
"""

from __future__ import annotations

from sqlmodel import Field, SQLModel


class SkillPairCount(SQLModel, table=True):
    __tablename__ = "skill_pair_count"

    actor: str = Field(primary_key=True)
    elder_id: str = Field(primary_key=True)
    younger_id: str = Field(primary_key=True)
    count: int = Field(default=0, nullable=False)
