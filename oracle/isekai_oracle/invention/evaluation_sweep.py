"""The sweep's case matrix, its seeded ranking, and the run and offer loops (#659).

``build_matrix`` crosses N repeats with a motif list (default: every shipped
motif, read at runtime so a new motif is swept by shipping it).
``build_offer_batches`` reproduces the shape of a level-up offer batch without
its database: ``TOP_K_MOTIFS`` distinct motifs per batch, each a
``MotifCrossing`` at ``MIN_BALANCE_TIER``, run concurrently through a fresh
``PrioritySemaphore`` of ``MAX_INVENTION_JOBS_IN_FLIGHT`` slots at
``SlotPriority.OFFER``. Tracker selection, the retire and demote rules and
the link are not exercised; the report says so.

The seed fixes the matrix only, through one ranking: the first K labels in
ascending ``(sha256(f"{seed}:{label}:{index}"), label)`` order. It depends on
neither ``random`` nor ``PYTHONHASHSEED``, and it is never sent to the model:
the production request carries no seed, and adding one would change what is
measured. Each row records its seed and the request's temperature.

Nothing here builds a model client; the loops drive whichever ``ModelClient``
the dated driver hands them. Each call goes through ``evaluation.run_case``,
so each has its own usage collector even when calls overlap.
"""

from __future__ import annotations

import asyncio
import dataclasses
import hashlib
import json
import time
from collections.abc import Mapping, Sequence
from pathlib import Path
from typing import Any

from isekai_oracle.contract.skill import Skill
from isekai_oracle.contract.validate import iter_fixtures, strip_underscore_keys
from isekai_oracle.domain.vitals import full_attribute_profile
from isekai_oracle.invention.client import ModelClient, prompt_key
from isekai_oracle.invention.evaluation import (
    CONSECUTIVE_TIMEOUT_LIMIT,
    DIFFICULTY_TIER,
    CaseSpec,
    Scrubber,
    Usage,
    append_row,
    progress,
    read_rows,
    run_case,
    trailing_timeouts,
)
from isekai_oracle.invention.evaluation_report import BATCH_DEADLINE_S
from isekai_oracle.invention.model_slots import PrioritySemaphore, SlotPriority
from isekai_oracle.invention.prompt import PromptInput, build_prompt
from isekai_oracle.invention.service import MAX_INVENTION_JOBS_IN_FLIGHT, MIN_BALANCE_TIER
from isekai_oracle.motifs.compiler import AnyMotif
from isekai_oracle.motifs.loader import load_shipped_motifs
from isekai_oracle.motifs.tracker import MotifCrossing
from isekai_oracle.services.offer_service import TOP_K_MOTIFS

CAPTURE_PHASE = "capture"
RUN_MODE = "run"
OFFER_MODE = "offer"
SWEEP_ACTOR = "sweep"
"""The actor every reproduced offer crossing names: deliberately no ``player:``-shaped id (R23)."""
OFFER_SLOT = "offer"
STOPPED_ON_TIMEOUTS = 3


@dataclasses.dataclass(frozen=True)
class SweepCase:
    """One call in the matrix: its motif, seed, repeat, the prompt it sends and the fixtures that prompt names."""

    name: str
    mode: str
    motif_id: str
    seed: int
    repeat: int
    prompt: str
    existing_stems: tuple[str, ...] = ()
    difficulty_tier: int = DIFFICULTY_TIER
    extra: Mapping[str, object] = dataclasses.field(default_factory=dict)

    def spec(self, session: SweepSession) -> CaseSpec:
        """The case as ``run_case`` takes it, carrying the session's request facts onto its row."""
        return CaseSpec(
            name=self.name,
            motif_id=self.motif_id,
            prompt=self.prompt,
            difficulty_tier=self.difficulty_tier,
            options=dict(session.options),
            model=session.model,
            timeout_s=session.timeout_s,
            temperature=session.temperature,
            meta={
                "phase": CAPTURE_PHASE,
                "mode": self.mode,
                "seed": self.seed,
                "repeat": self.repeat,
                "max_tokens": session.options.get("max_tokens"),
                "existing_stems": list(self.existing_stems),
                **self.extra,
            },
        )


@dataclasses.dataclass(frozen=True)
class OfferBatch:
    """One reproduced level-up offer: ``TOP_K_MOTIFS`` candidates under one minted offer key."""

    offer_key: str
    batch: int
    seed: int
    candidates: tuple[SweepCase, ...]

    @property
    def crossings(self) -> list[MotifCrossing]:
        """The crossings production would have built, ``offer_service._candidate_crossings``'s shape."""
        return [
            MotifCrossing(
                actor=SWEEP_ACTOR,
                motif_id=case.motif_id,
                score=0.0,
                difficulty_tier=case.difficulty_tier,
                event_ids=(f"offer:{self.offer_key}",),
                offer_id=self.offer_key,
            )
            for case in self.candidates
        ]


@dataclasses.dataclass
class SweepSession:
    """The run-wide collaborators: where rows go, how they are scrubbed, and the request facts each row records.

    A plain dataclass, like ``capture.py``'s ``Session``: it holds the live
    ``usage`` handler and the ``scrub``.
    """

    base_url: str | None
    model: str
    timeout_s: float
    temperature: float | None
    options: Mapping[str, object]
    rows_path: Path
    progress_path: Path
    scrub: Scrubber
    usage: Usage
    max_calls: int | None = None


def ranking_key(seed: int, label: str, index: int) -> str:
    return hashlib.sha256(f"{seed}:{label}:{index}".encode()).hexdigest()


def rank_labels(labels: Sequence[str], k: int, *, seed: int, index: int) -> list[str]:
    """The first ``k`` distinct labels in ascending ``(ranking_key, label)`` order; input order is irrelevant."""
    distinct = sorted(set(labels))
    if k > len(distinct):
        msg = f"cannot rank {k} of {len(distinct)} label(s)"
        raise ValueError(msg)
    return sorted(distinct, key=lambda label: (ranking_key(seed, label, index), label))[:k]


def fixture_stems() -> list[str]:
    """The golden skills a prompt may name as already held: ``contract/fixtures/skill/valid``, by stem."""
    return sorted(path.stem for path in iter_fixtures("skill", "valid"))


def _fixture_skills(stems: Sequence[str]) -> list[Skill]:
    paths = {path.stem: path for path in iter_fixtures("skill", "valid")}
    return [
        Skill.model_validate(strip_underscore_keys(json.loads(paths[stem].read_text(encoding="utf-8"))))
        for stem in stems
    ]


def select_existing(k: int, *, seed: int, index: int) -> tuple[str, ...]:
    return tuple(rank_labels(fixture_stems(), k, seed=seed, index=index)) if k else ()


def _shipped() -> dict[str, AnyMotif]:
    return {compiled.motif.id: compiled.motif for compiled in load_shipped_motifs()}


def _motif_ids(motifs: Sequence[str] | None, catalog: Mapping[str, AnyMotif]) -> list[str]:
    chosen = list(motifs) if motifs else list(catalog)
    unknown = [motif_id for motif_id in chosen if motif_id not in catalog]
    if unknown:
        msg = f"not shipped motif(s): {', '.join(unknown)}"
        raise LookupError(msg)
    return chosen


def _prompt(motif: AnyMotif, stems: Sequence[str], world_flavor: str) -> str:
    """The production prompt for an untrained actor holding the named fixture skills."""
    return build_prompt(
        PromptInput(
            motif=motif,
            existing_skills=_fixture_skills(stems),
            attribute_profile=full_attribute_profile({}, None, None),
            world_flavor=world_flavor,
        )
    )


def build_matrix(
    motifs: Sequence[str] | None, *, n: int, seed: int, existing: int, world_flavor: str
) -> list[SweepCase]:
    """``n`` repeats of each motif, round-robin by repeat so motifs share the same stretch of server load.

    ``existing`` fixture skills are ranked per case, keyed by the case's
    ordinal in the matrix.
    """
    catalog = _shipped()
    ids = _motif_ids(motifs, catalog)
    cases: list[SweepCase] = []
    for repeat in range(1, n + 1):
        for motif_id in ids:
            stems = select_existing(existing, seed=seed, index=len(cases))
            cases.append(
                SweepCase(
                    name=f"{RUN_MODE}-{motif_id}-s{seed}-{repeat:03d}",
                    mode=RUN_MODE,
                    motif_id=motif_id,
                    seed=seed,
                    repeat=repeat,
                    prompt=_prompt(catalog[motif_id], stems, world_flavor),
                    existing_stems=stems,
                )
            )
    return cases


def build_offer_batches(
    motifs: Sequence[str] | None, *, batches: int, seed: int, existing: int, world_flavor: str
) -> list[OfferBatch]:
    """``batches`` reproduced offers; batch ``b`` is ``rank_labels(motifs, TOP_K_MOTIFS, seed, index=b)``.

    The existing-skill selection is made once per batch, so every candidate of
    one offer names the same current skills, as production's do.
    """
    catalog = _shipped()
    ids = _motif_ids(motifs, catalog)
    if len(ids) < TOP_K_MOTIFS:
        msg = f"an offer batch needs {TOP_K_MOTIFS} distinct motifs; {len(ids)} given"
        raise ValueError(msg)
    built: list[OfferBatch] = []
    for batch in range(batches):
        offer_key = f"offer:{SWEEP_ACTOR}:{seed}:{batch:03d}"
        stems = select_existing(existing, seed=seed, index=batch)
        candidates = tuple(
            SweepCase(
                name=f"{OFFER_MODE}-{motif_id}-s{seed}-b{batch:03d}",
                mode=OFFER_MODE,
                motif_id=motif_id,
                seed=seed,
                repeat=batch,
                prompt=_prompt(catalog[motif_id], stems, world_flavor),
                existing_stems=stems,
                difficulty_tier=MIN_BALANCE_TIER,
                extra={"offer_key": offer_key, "batch": batch, "slot_priority": OFFER_SLOT},
            )
            for motif_id in rank_labels(ids, TOP_K_MOTIFS, seed=seed, index=batch)
        )
        built.append(OfferBatch(offer_key=offer_key, batch=batch, seed=seed, candidates=candidates))
    return built


def dry_run_lines(cases: Sequence[SweepCase]) -> list[str]:
    """One JSON line per case: what would be sent, and nothing is."""
    return [
        json.dumps(
            {
                "case": case.name,
                "mode": case.mode,
                "motif_id": case.motif_id,
                "seed": case.seed,
                "repeat": case.repeat,
                "existing": len(case.existing_stems),
                "existing_stems": list(case.existing_stems),
                "prompt_key": prompt_key(case.prompt),
                "prompt_chars": len(case.prompt),
                **{key: value for key, value in case.extra.items() if key == "offer_key"},
            },
            ensure_ascii=False,
        )
        for case in cases
    ]


def todo(rows_path: Path) -> set[str]:
    """The resume key: every case name already captured in ``rows_path``."""
    return {str(row["case"]) for row in read_rows(rows_path) if row.get("phase") == CAPTURE_PHASE and row.get("case")}


async def run_cases(client: ModelClient, cases: Sequence[SweepCase], session: SweepSession) -> int:
    """Sequential calls, resumable; stops after two consecutive timeouts (status 3) or ``max_calls``."""
    done = todo(session.rows_path)
    pending = [case for case in cases if case.name not in done]
    consecutive = trailing_timeouts(read_rows(session.rows_path))
    made = 0
    for case in pending:
        if consecutive >= CONSECUTIVE_TIMEOUT_LIMIT:
            progress(session.progress_path, f"stopping: {consecutive} consecutive timeouts", session.scrub)
            return STOPPED_ON_TIMEOUTS
        if session.max_calls is not None and made >= session.max_calls:
            break
        progress(session.progress_path, f"start {case.name}", session.scrub)
        row = await run_case(client, case.spec(session), usage=session.usage, scrub=session.scrub)
        append_row(session.rows_path, row, session.scrub, progress_path=session.progress_path)
        made += 1
        consecutive = consecutive + 1 if row.get("timed_out") else 0
    progress(session.progress_path, f"made {made} call(s); {len(pending) - made} remaining", session.scrub)
    return 0


async def _run_batch(
    client: ModelClient, pending: Sequence[SweepCase], session: SweepSession, slots: PrioritySemaphore
) -> tuple[list[dict[str, Any]], float]:
    """The pending candidates at once, each through an offer-priority slot; the rows and the batch's wall time."""

    async def one(case: SweepCase) -> dict[str, Any]:
        async with slots.slot(SlotPriority.OFFER, key=case.name):
            return await run_case(client, case.spec(session), usage=session.usage, scrub=session.scrub)

    started = time.monotonic()
    rows = await asyncio.gather(*(one(case) for case in pending))
    return list(rows), round(time.monotonic() - started, 3)


async def _offer_batch(
    client: ModelClient, batch: OfferBatch, pending: Sequence[SweepCase], session: SweepSession
) -> None:
    resumed = len(pending) < len(batch.candidates)
    progress(session.progress_path, f"start {batch.offer_key} ({len(pending)} candidate(s))", session.scrub)
    # Offer-only traffic: no reserve (#916), so a window-lapsed candidate is not held back as restricted.
    slots = PrioritySemaphore(MAX_INVENTION_JOBS_IN_FLIGHT, reserved_for_offers=0)
    rows, wall = await _run_batch(client, pending, session, slots)
    for row in rows:
        row["batch_wall_s"] = wall
        row[BATCH_DEADLINE_S] = slots.offer_window_s
        row["batch_resumed"] = resumed
        append_row(session.rows_path, row, session.scrub, progress_path=session.progress_path)


async def run_offer_batches(client: ModelClient, batches: Sequence[OfferBatch], session: SweepSession) -> int:
    """Each batch's candidates concurrently; a finished batch is skipped, a partial one completed and flagged.

    ``batch_resumed`` marks rows of a batch completed after an earlier partial
    run, whose wall time is not the batch's and is left out of the timing.
    ``batch_deadline_s`` is the offer window the batch's slots ran under
    (``ORACLE_OFFER_DEADLINE_S`` in this process), stamped on every row,
    resumed or not, so a report run from another shell reads the window off
    the rows rather than from its own setting.
    """
    done = todo(session.rows_path)
    made = 0
    for batch in batches:
        pending = [case for case in batch.candidates if case.name not in done]
        if not pending:
            continue
        consecutive = trailing_timeouts(read_rows(session.rows_path))
        if consecutive >= CONSECUTIVE_TIMEOUT_LIMIT:
            progress(session.progress_path, f"stopping: {consecutive} consecutive timeouts", session.scrub)
            return STOPPED_ON_TIMEOUTS
        if session.max_calls is not None and made + len(pending) > session.max_calls:
            break
        await _offer_batch(client, batch, pending, session)
        made += len(pending)
    progress(session.progress_path, f"made {made} call(s)", session.scrub)
    return 0
