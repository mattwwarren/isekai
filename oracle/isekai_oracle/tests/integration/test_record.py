"""The capture command that turns a real model call into a recorded fixture (RFC 0001 C2).

D-LLM lets exactly one thing reach a live model, and it is not a test: this
command. So the command itself is tested with ``httpx.AsyncClient.post``
replaced in its ``--prompt-file`` mode, and with no HTTP at all in its ``--job``
mode, which only ever reads a row a previous live call already wrote.

``main`` owns its own event loop, so every case here calls it through
``asyncio.to_thread`` rather than awaiting an internal -- the CLI a human runs
and the CLI a test runs are then the same entry point.
"""

from __future__ import annotations

import asyncio
import json
from pathlib import Path
from typing import Any
from uuid import UUID, uuid4

import httpx
import pytest
from sqlalchemy.ext.asyncio import AsyncSession

from isekai_oracle.core.config import settings
from isekai_oracle.invention import record, service
from isekai_oracle.invention.client import RecordedModelClient, prompt_key
from isekai_oracle.models.invention_job import InventionJob, JobStatus
from isekai_oracle.models.model_call import ModelCall, ModelCallClientKind, ModelCallOutcome
from isekai_oracle.tests.helpers.invention import make_crossing

PROMPT = "invent one skill for a player who dodges into the swing"
RESPONSE = '{"name": "Answering Step"}'
MOTIF_ID = "dodge_then_strike"


async def _run(argv: list[str]) -> int:
    """``main`` in a thread of its own, because it opens an event loop of its own."""
    return int(await asyncio.to_thread(record.main, argv))


def _write_prompt(tmp_path: Path, prompt: str = PROMPT) -> Path:
    path = tmp_path / "prompt.txt"
    path.write_text(prompt)
    return path


def _fixture(tmp_path: Path, prompt: str = PROMPT) -> Path:
    return tmp_path / f"{prompt_key(prompt)}.json"


def _document(path: Path) -> dict[str, Any]:
    parsed: dict[str, Any] = json.loads(path.read_text())
    return parsed


@pytest.fixture
def live_settings(monkeypatch: pytest.MonkeyPatch) -> None:
    monkeypatch.setattr(settings, "oracle_model_base_url", "http://192.0.2.10:1234/v1")
    monkeypatch.setattr(settings, "oracle_model_name", "qwen3.8-27b")


@pytest.fixture
def canned_completion(monkeypatch: pytest.MonkeyPatch) -> None:
    async def fake_post(_self: httpx.AsyncClient, url: str, **_kwargs: object) -> httpx.Response:
        return httpx.Response(
            200,
            json={"choices": [{"message": {"content": RESPONSE}}]},
            request=httpx.Request("POST", url),
        )

    monkeypatch.setattr(httpx.AsyncClient, "post", fake_post)


async def _persist_call(
    session: AsyncSession,
    *,
    client_kind: ModelCallClientKind,
    outcome: ModelCallOutcome = ModelCallOutcome.OK,
    actor: str = "player:record",
    response: str | None = RESPONSE,
) -> UUID:
    """A job row and one ``model_call`` row against it, as a live run would have left them.

    ``model``/``base_url`` follow ``client_kind`` here the same way
    ``CallProvenance`` makes them follow it in production, so a row built by
    this helper and a row written by the pipeline have the same shape.
    """
    job = InventionJob(
        actor=actor,
        motif_id=MOTIF_ID,
        crossing_json=service.crossing_to_json(make_crossing(actor=actor, motif_id=MOTIF_ID)),
        status=JobStatus.GRANTED,
    )
    session.add(job)
    await session.commit()
    await session.refresh(job)

    live = client_kind is ModelCallClientKind.LIVE
    session.add(
        ModelCall(
            job_id=job.id,
            client_kind=client_kind,
            model="qwen3.8-27b" if live else None,
            base_url="http://192.0.2.10:1234/v1" if live else None,
            prompt_hash=prompt_key(PROMPT),
            prompt=PROMPT,
            response=response,
            latency_ms=12.5,
            outcome=outcome,
            attempt=1,
            motif_id=MOTIF_ID,
            event_ids=["event:1", "event:2"],
        )
    )
    await session.commit()
    return job.id


class TestPromptFileMode:
    @pytest.mark.asyncio
    @pytest.mark.usefixtures("live_settings", "canned_completion")
    async def test_it_writes_a_fixture_the_recorded_client_reads_back(self, tmp_path: Path) -> None:
        assert await _run(["--prompt-file", str(_write_prompt(tmp_path)), "--out", str(tmp_path)]) == 0

        document = _document(_fixture(tmp_path))
        assert document["response"] == RESPONSE
        assert document["model"] == "qwen3.8-27b"
        assert document["recorded_at"]
        assert isinstance(document["_provenance"], dict)
        assert document["_provenance"]["source"].startswith("prompt-file:")
        assert await RecordedModelClient(tmp_path).complete(PROMPT) == RESPONSE

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("canned_completion")
    async def test_it_refuses_without_a_configured_endpoint(
        self, tmp_path: Path, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr(settings, "oracle_model_base_url", None)

        assert await _run(["--prompt-file", str(_write_prompt(tmp_path)), "--out", str(tmp_path)]) != 0
        assert not _fixture(tmp_path).exists()


class TestJobMode:
    @pytest.mark.asyncio
    async def test_it_rebuilds_the_fixture_from_a_live_row(self, session: AsyncSession, tmp_path: Path) -> None:
        job_id = await _persist_call(session, client_kind=ModelCallClientKind.LIVE)

        assert await _run(["--job", str(job_id), "--out", str(tmp_path)]) == 0

        document = _document(_fixture(tmp_path))
        assert document["response"] == RESPONSE
        assert document["model"] == "qwen3.8-27b"
        assert document["_provenance"]["source"] == f"job:{job_id}"
        assert await RecordedModelClient(tmp_path).complete(PROMPT) == RESPONSE

    @pytest.mark.asyncio
    @pytest.mark.parametrize("kind", [ModelCallClientKind.STUB, ModelCallClientKind.RECORDED])
    async def test_it_refuses_a_row_no_live_client_answered_and_names_the_kind(
        self,
        session: AsyncSession,
        tmp_path: Path,
        capsys: pytest.CaptureFixture[str],
        kind: ModelCallClientKind,
    ) -> None:
        """A fixture is a claim that a model said this. Building one from a stub's
        reply would make that claim false, and nothing downstream could tell."""
        job_id = await _persist_call(session, client_kind=kind, actor=f"player:{kind.value}")

        assert await _run(["--job", str(job_id), "--out", str(tmp_path)]) != 0

        assert not _fixture(tmp_path).exists()
        captured = capsys.readouterr()
        assert kind.value in captured.out + captured.err

    @pytest.mark.asyncio
    async def test_a_job_with_no_successful_call_is_an_error(self, session: AsyncSession, tmp_path: Path) -> None:
        job_id = await _persist_call(
            session,
            client_kind=ModelCallClientKind.LIVE,
            outcome=ModelCallOutcome.TIMEOUT,
            response=None,
            actor="player:nothing-ok",
        )

        assert await _run(["--job", str(job_id), "--out", str(tmp_path)]) != 0
        assert not _fixture(tmp_path).exists()

    @pytest.mark.asyncio
    async def test_an_unknown_job_is_an_error(self, tmp_path: Path) -> None:
        assert await _run(["--job", str(uuid4()), "--out", str(tmp_path)]) != 0


class TestOverwriteProtection:
    @pytest.mark.asyncio
    @pytest.mark.usefixtures("live_settings", "canned_completion")
    async def test_it_refuses_to_overwrite_a_previous_real_capture(self, tmp_path: Path) -> None:
        _fixture(tmp_path).write_text(json.dumps({"_provenance": {"source": "job:earlier"}, "response": "older"}))

        assert await _run(["--prompt-file", str(_write_prompt(tmp_path)), "--out", str(tmp_path)]) != 0
        assert _document(_fixture(tmp_path))["response"] == "older"

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("live_settings", "canned_completion")
    async def test_force_overwrites_a_previous_real_capture(self, tmp_path: Path) -> None:
        _fixture(tmp_path).write_text(json.dumps({"_provenance": {"source": "job:earlier"}, "response": "older"}))

        assert await _run(["--prompt-file", str(_write_prompt(tmp_path)), "--out", str(tmp_path), "--force"]) == 0
        assert _document(_fixture(tmp_path))["response"] == RESPONSE

    @pytest.mark.asyncio
    @pytest.mark.usefixtures("live_settings", "canned_completion")
    async def test_a_string_provenance_is_a_placeholder_and_is_not_protected(self, tmp_path: Path) -> None:
        """The two shipped fixtures carry a string ``_provenance`` saying they are
        placeholders. Protecting those would make the command useless for the one
        job it exists to do -- replacing them with a real capture."""
        _fixture(tmp_path).write_text(
            json.dumps({"_provenance": "placeholder authored 2026-09-06; not a model capture", "response": "older"})
        )

        assert await _run(["--prompt-file", str(_write_prompt(tmp_path)), "--out", str(tmp_path)]) == 0
        assert _document(_fixture(tmp_path))["response"] == RESPONSE


class TestArgumentShape:
    @pytest.mark.asyncio
    async def test_naming_both_sources_is_refused(self, tmp_path: Path) -> None:
        with pytest.raises(SystemExit):
            await _run(["--job", str(uuid4()), "--prompt-file", str(_write_prompt(tmp_path))])

    @pytest.mark.asyncio
    async def test_naming_neither_source_is_refused(self) -> None:
        with pytest.raises(SystemExit):
            await _run([])
