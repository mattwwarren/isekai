"""Run records folded from facts, and the previous run a rotation reads, for tests.

One fold builder rather than a private copy per module: a test that hand-writes
a record's JSON, or folds it its own way, could quietly describe a record the
real fold never produces. Every record here goes through ``run_record.apply``.

The fact builders (``reached``, ``rite``, ``death``, ``bravest``) are shared by
the rumor suite and the lost persona's suites (RFC 0019 A2), so no suite keeps a
private copy of another's.
"""

from __future__ import annotations

from collections.abc import Iterable

from isekai_oracle.contract.common import Verb
from isekai_oracle.domain import run_record
from isekai_oracle.domain.run_record import (
    BravestBested,
    CellsShaped,
    Fact,
    PersonaKilled,
    RiteGranted,
    RunRecord,
    VerbUsed,
    WeightedKill,
)
from isekai_oracle.floors import rumors

RITE = "Answering Step"
RITE_SKILL = "skill:answering-step"
RITE_MOTIF = "dodge_then_strike"
DEATH_FLOOR = 4
BRAVEST_FLOOR = 5


def fold_facts(facts: Iterable[Fact]) -> RunRecord:
    """An empty record with every fact in ``facts`` folded into it, in order."""
    record = run_record.empty_record()
    for fact in facts:
        run_record.apply(record, fact)
    return record


def shaped(floor: int, damage_type: str = "heat", times: int = 1) -> list[Fact]:
    """``times`` shapings of ``damage_type`` on ``floor``: what that many counted ``world_shaped`` frames add."""
    return [CellsShaped(floor=floor, damage_type=damage_type) for _ in range(times)]


def weighted_kill(
    floor: int, verb: Verb = Verb.STRIKE, damage_type: str | None = None, overkill: float = 1.0, times: int = 1
) -> list[Fact]:
    """``times`` player kills on ``floor`` by ``verb``: what that many counted ``death`` frames add (RFC 0013 A3)."""
    return [WeightedKill(floor=floor, verb=verb, damage_type=damage_type, overkill=overkill) for _ in range(times)]


def reached(depth: int) -> list[Fact]:
    """One ``persuade`` on every floor from 0 to ``depth``: a run that entered each of them."""
    return [VerbUsed(floor=floor, verb=Verb.PERSUADE, break_state=None) for floor in range(depth + 1)]


def rite(name: str = RITE, skill_id: str = RITE_SKILL) -> RiteGranted:
    """A Rite granted: ``name`` is what the ones below call it, ``skill_id`` and ``RITE_MOTIF`` never reach a rumor."""
    return RiteGranted(skill_id=skill_id, name=name, motif=RITE_MOTIF)


def death(victim: str | None, *killers: str, floor: int = DEATH_FLOOR, persona_id: str = "persona:4:0") -> list[Fact]:
    """``victim`` killed on ``floor``, once per killer."""
    return [PersonaKilled(floor=floor, persona_id=persona_id, name=victim, killer=killer) for killer in killers]


def bravest(
    path: str, *, floor: int = BRAVEST_FLOOR, name: str | None = "Bram", event_id: str | None = None
) -> BravestBested:
    """``floor``'s bravest gone down by ``path``. ``event_id`` defaults to ``event:{floor}:0``.

    The fold merges two bravest that share an event id, so a same-floor pair needs two ids.
    """
    return BravestBested(floor=floor, event_id=event_id or f"event:{floor}:0", name=name, path=path)


def rich_facts(floor: int, victims: int = 4) -> list[Fact]:
    """A run that reached ``floor`` and saw ``victims`` catalog-named personas killed by an enemy there.

    ``floor``'s pool then holds the most record rumors it can (the first death,
    the depth, then the remaining deaths), so a lost persona standing there can
    carry ``curves.LOST_FACTS_MAX`` facts.
    """
    return [
        *reached(floor),
        *(
            fact
            for index, name in enumerate(rumors.NAMES[:victims])
            for fact in death(name, run_record.KILLER_ENEMY, floor=floor, persona_id=f"persona:{floor}:{index}")
        ),
    ]


CORE_FACTS: list[Fact] = [
    *weighted_kill(1, Verb.STRIKE, "shock", overkill=2.5),
    *weighted_kill(1, Verb.BLOCK, overkill=1.5),
]
CORE = fold_facts(CORE_FACTS)
"""Strike 2.5 of 4.0 (share 0.625, strength 2), typed shock 2.5 of 4.0 (0.625, typed): ``strike / con / 2 / shock``."""


def make_previous_run(
    facts: Iterable[Fact] = (), *, deepest_floor: int = 0, run_id: str = "run:previous"
) -> run_record.PreviousRun:
    """The previous run a rotation would read: ``facts`` folded, beside the run's ``deepest_floor`` column."""
    return run_record.PreviousRun(run_id=run_id, deepest_floor=deepest_floor, record=fold_facts(facts))
