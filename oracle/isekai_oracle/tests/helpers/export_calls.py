r"""The golden joins of the play-capture exporter, and the command that regenerates their rows (#807).

``golden_joins()`` is the single source of the committed default-path rows in
``tests/fixtures/export_calls/rows_default.jsonl``. ``stub_judge`` stands in
for ``evaluation.judge_reply`` and reflects the context it is handed, so the
golden pins row assembly and the judge context, never a simulation result: a
sim retune does not invalidate it, and no test reaches a model (D-LLM).

Regenerate the golden, from the repository root, with:

    cd oracle && uv run python -m isekai_oracle.tests.helpers.export_calls \
        > isekai_oracle/tests/fixtures/export_calls/rows_default.jsonl

Rows are printed with ``sort_keys`` so the file is stable across hash seeds
(``ROW_KEYS`` is a frozenset); tests compare it as parsed rows, never as text.
"""

from __future__ import annotations

import json
from datetime import UTC, datetime
from pathlib import Path
from typing import Any
from unittest import mock
from uuid import UUID

from isekai_oracle.invention import export_calls
from isekai_oracle.invention.evaluation import JudgeContext, Scrubber
from isekai_oracle.models.invention_job import JobStatus
from isekai_oracle.models.model_call import ModelCallClientKind, ModelCallKind, ModelCallOutcome

GOLDEN_PATH = Path(__file__).resolve().parents[1] / "fixtures" / "export_calls" / "rows_default.jsonl"
CREATED_AT = datetime(2026, 10, 24, 12, 0, tzinfo=UTC)
MOTIF_ID = "dodge_then_strike"
PROMPT_HASH = "0123456789abcdef"
REPLY = '{"name": "Golden Reply"}'


def stub_judge(_raw: str, context: JudgeContext) -> dict[str, object]:
    """A deterministic ``judge_reply`` that reflects its context; both keys are ``JUDGE_KEYS``."""
    return {
        "parse_ok": True,
        "balance_code": f"stub:{context.motif_id}:{context.difficulty_tier}:{len(context.lineage)}",
    }


def _call(index: int, kind: ModelCallKind, outcome: ModelCallOutcome, response: str | None) -> dict[str, Any]:
    return {
        "id": UUID(int=index),
        "created_at": CREATED_AT,
        "client_kind": ModelCallClientKind.LIVE,
        "kind": kind,
        "outcome": outcome,
        "attempt": 1,
        "model": "golden-model",
        "base_url": None,
        "prompt_hash": PROMPT_HASH,
        "response": response,
        "latency_ms": 1500.0,
        "motif_id": MOTIF_ID,
        "job_id": UUID(int=100 + index),
    }


def _job(
    *,
    balance_code: str | None = None,
    tier: int = 1,
    parent_skill_id: str | None = None,
    second_parent_skill_id: str | None = None,
) -> dict[str, Any]:
    return {
        "motif_id": MOTIF_ID,
        "status": JobStatus.GRANTED,
        "error": None,
        "balance_code": balance_code,
        "balance_delta": None if balance_code is None else 0.05,
        "crossing": {"difficulty_tier": tier},
        "offer_id": None,
        "parent_skill_id": parent_skill_id,
        "second_parent_skill_id": second_parent_skill_id,
    }


def golden_joins() -> list[export_calls.CallJoin]:
    """Five joins; exactly two (the invention and the teaching) reach ``judge_reply``."""
    return [
        export_calls.CallJoin(
            call=_call(1, ModelCallKind.INVENTION, ModelCallOutcome.OK, REPLY),
            job=_job(balance_code="balance_accepted"),
            parent=None,
            prompt_chars=1200,
            final_attempt=True,
        ),
        export_calls.CallJoin(
            call=_call(2, ModelCallKind.TEACHING, ModelCallOutcome.OK, REPLY),
            job=_job(tier=2),
            parent=None,
            prompt_chars=1300,
            final_attempt=False,
        ),
        export_calls.CallJoin(
            call=_call(3, ModelCallKind.EVOLUTION, ModelCallOutcome.OK, REPLY),
            job=_job(balance_code="balance_dominant", parent_skill_id="skill:gone"),
            parent=None,
            prompt_chars=1400,
            final_attempt=True,
        ),
        export_calls.CallJoin(
            call=_call(4, ModelCallKind.INVENTION, ModelCallOutcome.TIMEOUT, None),
            job=_job(),
            parent=None,
            prompt_chars=1500,
            final_attempt=True,
        ),
        export_calls.CallJoin(
            call=_call(5, ModelCallKind.OFFER, ModelCallOutcome.MALFORMED, '{"name": "Trunc'),
            job=_job(),
            parent=None,
            prompt_chars=1600,
            final_attempt=True,
        ),
    ]


def golden_lines() -> list[str]:
    """The golden's lines: each default-path row, scrubbed, with sorted keys."""
    scrub = Scrubber()
    with mock.patch.object(export_calls, "judge_reply", stub_judge):
        rows = export_calls.rows_from(golden_joins())
    return [json.dumps(scrub.row(row), sort_keys=True, ensure_ascii=False, default=str) for row in rows]


if __name__ == "__main__":  # pragma: no cover
    for line in golden_lines():
        print(line)
