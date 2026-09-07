"""Capture a real model reply as a recorded fixture (RFC 0001 C2).

D-LLM lets exactly one thing in this tree reach a live model, and it is not a
test: it is a human running this command. Everything else replays what it
wrote.

Two ways in. ``--prompt-file`` calls the live endpoint now, which is how a
fixture for a prompt nobody has run yet gets made. ``--job`` rebuilds one from a
``model_call`` row a live run already wrote, which is how a capture that
actually happened during play is turned into a fixture without asking the model
the same question twice.

``--job`` refuses any row a live client did not answer. Rows are written in
recorded and stubbed modes too -- that is what keeps the persistence path
tested without a model -- so without this guard the command would happily build
a "capture" out of a stub's scripted reply, and the resulting fixture would be a
claim that a model said something no model ever said. Nothing downstream could
tell, which is exactly why the refusal belongs here.
"""

from __future__ import annotations

import argparse
import asyncio
import json
from datetime import UTC, datetime
from pathlib import Path
from typing import Any
from uuid import UUID

from sqlalchemy import select
from sqlmodel import col

from isekai_oracle.core.config import settings
from isekai_oracle.db import session as db_session
from isekai_oracle.invention.client import FIXTURE_DIR, LiveModelClient, prompt_key
from isekai_oracle.models.model_call import ModelCall, ModelCallClientKind, ModelCallOutcome

NOTE = "captured via python -m isekai_oracle.invention.record"


class _RefusedError(Exception):
    """A refusal with a message for the operator, not a crash. ``main`` prints it and returns 1."""


def _parse_args(argv: list[str] | None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="Capture a model reply as a recorded invention fixture.")
    source = parser.add_mutually_exclusive_group(required=True)
    source.add_argument("--job", type=UUID, help="rebuild the fixture from this job's most recent successful call")
    source.add_argument("--prompt-file", type=Path, help="call the live model with the prompt in this file")
    parser.add_argument("--out", type=Path, default=FIXTURE_DIR, help="directory to write the fixture into")
    parser.add_argument("--force", action="store_true", help="overwrite an existing real capture")
    return parser.parse_args(argv)


async def _from_job(job_id: UUID) -> tuple[str, str, str | None]:
    """The prompt, reply, and model name off the job's most recent successful call.

    Most recent rather than first: a job that retried has several rows, and the
    one that finally answered is the one whose reply the pipeline actually used.
    """
    async with db_session.async_session_maker() as session:
        result = await session.execute(
            select(ModelCall)
            .where(col(ModelCall.job_id) == job_id, col(ModelCall.outcome) == ModelCallOutcome.OK)
            .order_by(col(ModelCall.attempt).desc())
            .limit(1)
        )
        row: ModelCall | None = result.scalars().first()

    if row is None:
        msg = f"no successful model_call for job {job_id}"
        raise _RefusedError(msg)

    if row.client_kind is not ModelCallClientKind.LIVE:
        msg = (
            f"the most recent successful model_call for job {job_id} was answered by a "
            f"{row.client_kind.value!r} client, not live; refusing to record it as a capture"
        )
        raise _RefusedError(msg)

    if row.response is None:  # pragma: no cover - an "ok" row always carries a reply
        msg = f"the successful model_call for job {job_id} carries no response"
        raise _RefusedError(msg)

    return row.prompt, row.response, row.model


async def _from_prompt_file(path: Path) -> tuple[str, str, str | None]:
    if not path.is_file():
        msg = f"no prompt file at {path}"
        raise _RefusedError(msg)

    prompt = path.read_text()
    try:
        client = LiveModelClient.from_settings(settings)
    except ValueError as exc:
        raise _RefusedError(str(exc)) from exc

    return prompt, await client.complete(prompt), client.model


def _is_real_capture(path: Path) -> bool:
    """Whether ``path`` already holds a capture this command wrote.

    The two shipped fixtures carry a *string* ``_provenance`` saying they are
    placeholders; a real capture carries a dict. That split is the whole test,
    because protecting the placeholders would make the command useless for the
    one job it exists to do -- replacing them.
    """
    try:
        document: dict[str, Any] = json.loads(path.read_text())
    except (OSError, ValueError):
        return False
    return isinstance(document.get("_provenance"), dict)


async def _capture(args: argparse.Namespace) -> int:
    if args.job is not None:
        prompt, response, model = await _from_job(args.job)
        source = f"job:{args.job}"
    else:
        prompt, response, model = await _from_prompt_file(args.prompt_file)
        source = f"prompt-file:{args.prompt_file}"

    out_dir: Path = args.out
    target = out_dir / f"{prompt_key(prompt)}.json"
    if target.exists() and _is_real_capture(target) and not args.force:
        msg = f"{target} is already a real capture; pass --force to replace it"
        raise _RefusedError(msg)

    captured_at = datetime.now(UTC).isoformat()
    out_dir.mkdir(parents=True, exist_ok=True)
    target.write_text(
        json.dumps(
            {
                "response": response,
                "model": model,
                "recorded_at": captured_at,
                "_provenance": {"captured_at": captured_at, "source": source, "note": NOTE},
            },
            indent=2,
        )
        + "\n"
    )
    print(f"invention: recorded {source} -> {target}")
    return 0


def main(argv: list[str] | None = None) -> int:
    args = _parse_args(argv)
    try:
        return asyncio.run(_capture(args))
    except _RefusedError as exc:
        print(f"invention: {exc}")
        return 1


if __name__ == "__main__":  # pragma: no cover
    raise SystemExit(main())
