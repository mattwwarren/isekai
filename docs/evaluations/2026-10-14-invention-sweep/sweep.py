"""Invention sweep: N skill inventions per shipped motif, or reproduced offer batches, scored by layer (#659).

The thin live driver. Judging, scrubbing, row IO, the case matrix, the offer
runner and the aggregate all live in ``isekai_oracle.invention.evaluation``,
``evaluation_sweep`` and ``evaluation_report``, under ruff, ``mypy --strict``
and pytest; this script parses flags, checks the endpoint, builds the client
and hands it over. It is the only file this evaluation adds that constructs a
``LiveModelClient``. It is not collected by pytest: ``test_capture_harness.py``
path-imports it with a client factory that refuses, so no test reaches a
model (D-LLM). Run it from ``oracle/``:

    uv run python ../docs/evaluations/2026-10-14-invention-sweep/sweep.py --check --base-url URL --model ID

Modes (exactly one):

- ``--check``   GET ``{base}/models`` and require the exact model id (``--model``,
                default ``ORACLE_MODEL_NAME``'s setting).
- ``--dry-run`` print the case matrix (and, with ``--batches``, the offer batches);
                no call, no file.
- ``--run``     ``--n`` inventions per motif, sequentially, appended to ``--rows``.
                Resumable: a case already captured is skipped. Stops after two
                consecutive timeouts or ``--max-calls``.
- ``--offer``   ``--batches`` reproduced level-up offer batches, each candidate
                set at once through two offer-priority slots.
- ``--report``  aggregate ``--rows`` (a sweep file, a ``capture.jsonl`` or an
                export) into ``--aggregate-out`` and ``--report-out``;
                ``--rejudge`` judges each stored reply again under the current
                code and ``--rows-out`` writes those rows.

``--run`` and ``--offer`` check the endpoint first and stop on a failed check
before any client is built or file written. ``--recorded [DIR]`` drives
``RecordedModelClient`` over ``DIR`` (default: the oracle's invention fixtures)
with the by-motif fallback off, so a prompt with no exact capture is a
``FixtureMissingError`` row, counted as a transport failure; it has no
endpoint, so there is no check. The model address comes only from
``--base-url`` or ``ORACLE_MODEL_BASE_URL``; there is no default. Every file
written and every line printed is scrubbed.
"""

from __future__ import annotations

import argparse
import asyncio
import os
import sys
from collections.abc import Callable, Coroutine, Sequence
from pathlib import Path
from typing import Any

from isekai_oracle.core.config import settings
from isekai_oracle.invention import evaluation, evaluation_report, evaluation_sweep
from isekai_oracle.invention.client import (
    FIXTURE_DIR,
    SKILL_MODEL_OPTIONS,
    LiveModelClient,
    ModelClient,
    RecordedModelClient,
)
from isekai_oracle.invention.evaluation import Scrubber, Usage
from isekai_oracle.invention.evaluation_sweep import OfferBatch, SweepCase, SweepSession

ROOT = Path(__file__).resolve().parent
OFFER_EXISTING_DEFAULT = 3
"""Offer mode names three of the five golden skills as already held, so near-duplicate-of-current is measured."""

ClientFactory = Callable[[SweepSession], ModelClient]
ModelCheck = Callable[[str, str, float], Coroutine[Any, Any, int]]


def _live_client(session: SweepSession) -> ModelClient:
    """The production client, built from the request facts every row records."""
    if session.base_url is None:
        msg = "a live client needs a base URL"
        raise ValueError(msg)
    return LiveModelClient(
        base_url=session.base_url,
        model=session.model,
        timeout_s=session.timeout_s,
        temperature=session.temperature if session.temperature is not None else settings.oracle_model_temperature,
        request_options=session.options,
    )


def _parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    mode = parser.add_mutually_exclusive_group(required=True)
    for flag in ("--check", "--dry-run", "--run", "--offer", "--report"):
        mode.add_argument(flag, action="store_true")
    parser.add_argument("--recorded", nargs="?", const=str(FIXTURE_DIR), help="replay recorded fixtures from DIR")
    parser.add_argument("--base-url", help="OpenAI-compatible base URL; else ORACLE_MODEL_BASE_URL")
    parser.add_argument("--model", help="exact model id the server lists; default the ORACLE_MODEL_NAME setting")
    parser.add_argument("--timeout-s", type=float, help="request timeout; default the ORACLE_MODEL_TIMEOUT_S setting")
    parser.add_argument("--n", type=int, default=1, help="inventions per motif (--run)")
    parser.add_argument("--motifs", nargs="+", help="motif ids; default every shipped motif")
    parser.add_argument("--seed", type=int, default=0, help="fixes the matrix only; never sent to the model")
    parser.add_argument("--existing", type=int, help="golden skills named as held (default 0; --offer 3)")
    parser.add_argument("--batches", type=int, help="offer batches (--offer; default 1)")
    parser.add_argument("--max-calls", type=int, help="stop after this many calls (resume later)")
    parser.add_argument("--out-dir", type=Path, default=ROOT, help="default home of every file below")
    parser.add_argument("--rows", type=Path, help="rows file: appended by --run/--offer, read by --report")
    parser.add_argument("--rejudge", action="store_true", help="--report: judge each stored reply again")
    parser.add_argument("--rows-out", type=Path, help="--report --rejudge: write the re-judged rows here")
    parser.add_argument(
        "--aggregate-out", type=Path, help="--report: aggregate JSON (default <out-dir>/aggregate.json)"
    )
    parser.add_argument("--report-out", type=Path, help="--report: markdown (default <out-dir>/report.md)")
    parser.add_argument("--input-label", help="--report: names the input in the report's conditions line")
    return parser


def _base_url(args: argparse.Namespace) -> str | None:
    value: str | None = args.base_url or os.environ.get("ORACLE_MODEL_BASE_URL")
    return value


def _existing(args: argparse.Namespace) -> int:
    if args.existing is not None:
        return int(args.existing)
    return OFFER_EXISTING_DEFAULT if args.offer else 0


def _matrix(args: argparse.Namespace) -> list[SweepCase]:
    return evaluation_sweep.build_matrix(
        args.motifs, n=args.n, seed=args.seed, existing=_existing(args), world_flavor=settings.world_flavor
    )


def _batches(args: argparse.Namespace) -> list[OfferBatch]:
    return evaluation_sweep.build_offer_batches(
        args.motifs,
        batches=args.batches if args.batches is not None else 1,
        seed=args.seed,
        existing=_existing(args),
        world_flavor=settings.world_flavor,
    )


def _dry_run(args: argparse.Namespace) -> int:
    cases = _matrix(args)
    if args.batches is not None:
        cases += [case for batch in _batches(args) for case in batch.candidates]
    for line in evaluation_sweep.dry_run_lines(cases):
        print(line)
    return 0


def _report(args: argparse.Namespace) -> int:
    if args.rows_out is not None and not args.rejudge:
        print("--rows-out writes re-judged rows; pass --rejudge", file=sys.stderr)
        return 2
    scrub = Scrubber(_base_url(args))
    rows = evaluation.read_rows(args.rows or args.out_dir / "sweep.jsonl")
    if args.rejudge:
        rows = evaluation.rejudge_rows(rows)
    rows_out = args.rows_out
    aggregate_out = args.aggregate_out or args.out_dir / "aggregate.json"
    report_out = args.report_out or args.out_dir / "report.md"
    for path in (rows_out, aggregate_out, report_out):
        if path is not None:
            path.parent.mkdir(parents=True, exist_ok=True)
    if args.rows_out is not None:
        evaluation.write_rows(args.rows_out, rows, scrub)
    label = scrub.text(args.input_label) if args.input_label else None
    evaluation_report.write_report(
        evaluation_report.aggregate(rows, input_label=label),
        aggregate_path=aggregate_out,
        report_path=report_out,
        scrub=scrub,
    )
    return 0


def _session(args: argparse.Namespace, base_url: str | None, usage: Usage) -> SweepSession:
    """The request facts each row records: the settings a production client is built from, unless a flag says else."""
    recorded = args.recorded is not None
    return SweepSession(
        base_url=None if recorded else base_url,
        model="" if recorded else args.model or settings.oracle_model_name,
        timeout_s=args.timeout_s if args.timeout_s is not None else settings.oracle_model_timeout_s,
        temperature=None if recorded else settings.oracle_model_temperature,
        options=dict(SKILL_MODEL_OPTIONS),
        rows_path=args.rows or args.out_dir / "sweep.jsonl",
        progress_path=args.out_dir / "progress.log",
        scrub=Scrubber(base_url),
        usage=usage,
        max_calls=args.max_calls,
    )


def _work(args: argparse.Namespace) -> list[SweepCase] | list[OfferBatch] | None:
    """The matrix or the batches, or ``None`` (after saying why) when the flags cannot build them."""
    try:
        return _batches(args) if args.offer else _matrix(args)
    except (LookupError, ValueError) as exc:
        print(f"refused: {exc}", file=sys.stderr)
        return None


async def _sweep(client: ModelClient, work: Sequence[SweepCase] | Sequence[OfferBatch], session: SweepSession) -> int:
    batches = [item for item in work if isinstance(item, OfferBatch)]
    if batches:
        return await evaluation_sweep.run_offer_batches(client, batches, session)
    cases = [item for item in work if isinstance(item, SweepCase)]
    return await evaluation_sweep.run_cases(client, cases, session)


def _check(args: argparse.Namespace, base_url: str | None, model_check: ModelCheck) -> int:
    """The shared endpoint check, once; 2 without an address, since the host is on DHCP and has no default."""
    if not base_url:
        print(
            "needs operator: host is DHCP; set ORACLE_MODEL_BASE_URL or pass --base-url to a reachable model",
            file=sys.stderr,
        )
        return 2
    return asyncio.run(model_check(base_url, args.model or settings.oracle_model_name, evaluation.CHECK_TIMEOUT_S))


def _live(
    args: argparse.Namespace, base_url: str | None, client_factory: ClientFactory, model_check: ModelCheck
) -> int:
    """``--run``/``--offer``: build the work, gate on the check (none when recorded), then attach usage and run."""
    work = _work(args)
    if work is None:
        return 2
    status = 0 if args.recorded is not None else _check(args, base_url, model_check)
    if status != 0:
        return status
    usage = evaluation.attach_usage()
    try:
        session = _session(args, base_url, usage)
        if args.recorded is not None:
            client: ModelClient = RecordedModelClient(Path(args.recorded), allow_by_motif_fallback=False)
        else:
            client = client_factory(session)
        session.rows_path.parent.mkdir(parents=True, exist_ok=True)
        return asyncio.run(_sweep(client, work, session))
    finally:
        usage.detach()


def main(
    argv: Sequence[str] | None = None,
    *,
    client_factory: ClientFactory = _live_client,
    model_check: ModelCheck = evaluation.check_models,
) -> int:
    args = _parser().parse_args(argv)
    if args.dry_run:
        return _dry_run(args)
    if args.report:
        return _report(args)
    base_url = _base_url(args)
    if args.check:
        return _check(args, base_url, model_check)
    return _live(args, base_url, client_factory, model_check)


if __name__ == "__main__":
    raise SystemExit(main())
