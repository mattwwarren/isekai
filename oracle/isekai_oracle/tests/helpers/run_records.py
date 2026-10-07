"""Run records folded from facts, and the previous run a rotation reads, for tests.

One fold builder rather than a private copy per module: a test that hand-writes
a record's JSON, or folds it its own way, could quietly describe a record the
real fold never produces. Every record here goes through ``run_record.apply``.
"""

from __future__ import annotations

from collections.abc import Iterable

from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import Fact, RunRecord


def fold_facts(facts: Iterable[Fact]) -> RunRecord:
    """An empty record with every fact in ``facts`` folded into it, in order."""
    record = run_record.empty_record()
    for fact in facts:
        run_record.apply(record, fact)
    return record


def make_previous_run(
    facts: Iterable[Fact] = (), *, deepest_floor: int = 0, run_id: str = "run:previous"
) -> run_record.PreviousRun:
    """The previous run a rotation would read: ``facts`` folded, beside the run's ``deepest_floor`` column."""
    return run_record.PreviousRun(run_id=run_id, deepest_floor=deepest_floor, record=fold_facts(facts))
