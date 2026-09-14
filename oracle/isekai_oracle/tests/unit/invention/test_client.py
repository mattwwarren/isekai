"""The two model clients: one that reads a capture, one that never runs in a test.

D-LLM forbids a live call from any test, so ``LiveModelClient`` is exercised
only for the request it would build and the response shape it would read --
``httpx.AsyncClient.post`` is replaced, never reached.
"""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
from typing import Any

import httpx
import pytest

from isekai_oracle.core.config import Settings
from isekai_oracle.invention.client import (
    NON_THINKING_MODEL_OPTIONS,
    FixtureMissingError,
    LiveModelClient,
    RecordedModelClient,
)
from isekai_oracle.invention.prompt import build_prompt
from isekai_oracle.tests.helpers.invention import make_prompt_input

PROMPT = "invent one skill for a player who dodges into the swing"

DODGE_BURST = "dodge_burst"


def _write_fixture(directory: Path, prompt: str, response: str) -> str:
    digest = hashlib.sha256(prompt.encode()).hexdigest()[:16]
    (directory / f"{digest}.json").write_text(json.dumps({"_provenance": "authored in a test", "response": response}))
    return digest


def _write_by_motif_fixture(directory: Path, motif_id: str, response: str) -> Path:
    """The by-motif fallback capture, under the same directory the client was handed.

    ``by_motif/`` is a child of the fixture directory, not a sibling of it: the
    client's own ``_directory`` *is* ``tests/fixtures/invention``, so a helper
    that wrote to ``directory.parent`` would land one level too high and the
    fallback would never be found.
    """
    subdir = directory / "by_motif"
    subdir.mkdir(parents=True, exist_ok=True)
    path = subdir / f"{motif_id}.json"
    path.write_text(json.dumps({"_provenance": "authored in a test", "response": response}))
    return path


def _real_prompt(motif_id: str = DODGE_BURST) -> str:
    """A prompt built the way the pipeline builds it, so its motif section is the real one."""
    return build_prompt(make_prompt_input(motif_id=motif_id))


class TestRecordedModelClient:
    @pytest.mark.asyncio
    async def test_it_returns_the_capture_keyed_by_the_prompt_hash(self, tmp_path: Path) -> None:
        _write_fixture(tmp_path, PROMPT, '{"name": "Answering Step"}')

        assert await RecordedModelClient(tmp_path).complete(PROMPT) == '{"name": "Answering Step"}'

    @pytest.mark.asyncio
    async def test_a_missing_capture_names_the_hash_it_looked_for(self, tmp_path: Path) -> None:
        expected = hashlib.sha256(PROMPT.encode()).hexdigest()[:16]

        with pytest.raises(FixtureMissingError, match=expected):
            await RecordedModelClient(tmp_path).complete(PROMPT)

    @pytest.mark.asyncio
    async def test_a_different_prompt_reaches_a_different_capture(self, tmp_path: Path) -> None:
        _write_fixture(tmp_path, PROMPT, "first")
        _write_fixture(tmp_path, PROMPT + "!", "second")

        client = RecordedModelClient(tmp_path)

        assert await client.complete(PROMPT) == "first"
        assert await client.complete(PROMPT + "!") == "second"

    @pytest.mark.asyncio
    async def test_it_falls_back_to_the_motif_capture_when_the_hash_has_none(self, tmp_path: Path) -> None:
        """The explicitly enabled demo loop can play nobody recorded and still grant a skill.

        A live run's prompt carries that run's attribute profile and skill list,
        so its hash is one no fixture can have been written for in advance. The
        by-motif capture answers "what does this pattern earn" instead.
        """
        _write_by_motif_fixture(tmp_path, DODGE_BURST, '{"name": "Panic Roll"}')

        client = RecordedModelClient(tmp_path, allow_by_motif_fallback=True)

        assert await client.complete(_real_prompt()) == '{"name": "Panic Roll"}'

    @pytest.mark.asyncio
    async def test_the_exact_hash_still_wins_over_the_motif_fallback(self, tmp_path: Path) -> None:
        prompt = _real_prompt()
        _write_fixture(tmp_path, prompt, "the exact capture")
        _write_by_motif_fixture(tmp_path, DODGE_BURST, "the fallback")

        client = RecordedModelClient(tmp_path, allow_by_motif_fallback=True)

        assert await client.complete(prompt) == "the exact capture"

    @pytest.mark.asyncio
    async def test_the_motif_capture_is_ignored_without_demo_opt_in(self, tmp_path: Path) -> None:
        prompt = _real_prompt()
        expected = hashlib.sha256(prompt.encode()).hexdigest()[:16]
        _write_by_motif_fixture(tmp_path, DODGE_BURST, "the demo-only fallback")

        with pytest.raises(FixtureMissingError, match=expected):
            await RecordedModelClient(tmp_path).complete(prompt)

    @pytest.mark.asyncio
    async def test_with_neither_capture_it_still_names_the_hash_not_the_motif(self, tmp_path: Path) -> None:
        prompt = _real_prompt()
        expected = hashlib.sha256(prompt.encode()).hexdigest()[:16]

        with pytest.raises(FixtureMissingError, match=expected):
            await RecordedModelClient(tmp_path).complete(prompt)

    @pytest.mark.asyncio
    async def test_a_prompt_with_no_motif_section_fails_rather_than_crashing(self, tmp_path: Path) -> None:
        """Defensive: ``build_prompt`` always writes the section, and a parser that
        raised when it did not would turn a missing fixture into a stack trace."""
        expected = hashlib.sha256(PROMPT.encode()).hexdigest()[:16]

        with pytest.raises(FixtureMissingError, match=expected):
            await RecordedModelClient(tmp_path).complete(PROMPT)


class TestLiveModelClient:
    def test_its_config_round_trips_from_settings(self) -> None:
        settings = Settings(
            ORACLE_MODEL_BASE_URL="http://192.0.2.10:1234/v1",
            ORACLE_MODEL_NAME="qwen3.8-27b",
            ORACLE_MODEL_TIMEOUT_S=45.0,
            ORACLE_MODEL_TEMPERATURE=0.3,
        )

        client = LiveModelClient.from_settings(settings)

        assert client.base_url == "http://192.0.2.10:1234/v1"
        assert client.model == "qwen3.8-27b"
        assert client.timeout_s == 45.0
        assert client.temperature == 0.3

    def test_it_refuses_to_build_without_a_base_url(self) -> None:
        with pytest.raises(ValueError, match="ORACLE_MODEL_BASE_URL"):
            LiveModelClient.from_settings(Settings(ORACLE_MODEL_BASE_URL=None))

    @pytest.mark.asyncio
    async def test_it_posts_a_chat_completion_and_reads_the_message_content(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        captured: dict[str, Any] = {}

        async def fake_post(_self: httpx.AsyncClient, url: str, **kwargs: object) -> httpx.Response:
            captured["url"] = url
            captured["json"] = kwargs["json"]
            return httpx.Response(
                200,
                json={"choices": [{"message": {"content": '{"name": "Answering Step"}'}}]},
                request=httpx.Request("POST", url),
            )

        monkeypatch.setattr(httpx.AsyncClient, "post", fake_post)
        client = LiveModelClient(base_url="http://192.0.2.10:1234/v1", model="qwen3.8-27b")

        assert await client.complete(PROMPT) == '{"name": "Answering Step"}'
        assert captured["url"] == "http://192.0.2.10:1234/v1/chat/completions"
        assert captured["json"]["model"] == "qwen3.8-27b"
        assert captured["json"]["messages"] == [{"role": "user", "content": PROMPT}]

    @pytest.mark.asyncio
    async def test_a_non_2xx_response_raises(self, monkeypatch: pytest.MonkeyPatch) -> None:
        async def fake_post(_self: httpx.AsyncClient, url: str, **_kwargs: object) -> httpx.Response:
            return httpx.Response(503, text="model unloaded", request=httpx.Request("POST", url))

        monkeypatch.setattr(httpx.AsyncClient, "post", fake_post)
        client = LiveModelClient(base_url="http://192.0.2.10:1234/v1", model="qwen3.8-27b")

        with pytest.raises(httpx.HTTPStatusError, match="model unloaded"):
            await client.complete(PROMPT)

    @pytest.mark.asyncio
    async def test_request_options_are_sent_without_overriding_protocol_fields(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        captured: dict[str, Any] = {}

        async def fake_post(_self: httpx.AsyncClient, url: str, **kwargs: object) -> httpx.Response:
            captured["json"] = kwargs["json"]
            return httpx.Response(
                200,
                json={"choices": [{"message": {"content": "line"}}]},
                request=httpx.Request("POST", url),
            )

        monkeypatch.setattr(httpx.AsyncClient, "post", fake_post)
        client = LiveModelClient(
            base_url="http://192.0.2.10:1234/v1",
            model="qwen3.8-27b",
            request_options={
                "max_tokens": 256,
                "chat_template_kwargs": {"enable_thinking": False},
                "model": "wrong-model",
            },
        )

        assert await client.complete(PROMPT) == "line"
        assert captured["json"]["model"] == "qwen3.8-27b"
        assert captured["json"]["messages"] == [{"role": "user", "content": PROMPT}]
        assert captured["json"]["max_tokens"] == 256
        assert captured["json"]["chat_template_kwargs"] == {"enable_thinking": False}


class TestNonThinkingModelOptions:
    """The one bundle two callers share: conversation turns and level-up offers.

    It lives on the leaf client module rather than in either service, because a
    second copy is a second thing to retune -- and because ``offer_service``
    cannot import ``conversation_service`` without closing an import cycle
    through ``invention.service``.
    """

    def test_it_turns_thinking_off(self) -> None:
        assert NON_THINKING_MODEL_OPTIONS["chat_template_kwargs"] == {"enable_thinking": False}

    def test_a_client_built_from_settings_carries_it(self) -> None:
        settings = Settings(ORACLE_MODEL_BASE_URL="http://192.0.2.10:1234/v1")

        client = LiveModelClient.from_settings(settings, request_options=NON_THINKING_MODEL_OPTIONS)

        assert client.request_options["chat_template_kwargs"] == {"enable_thinking": False}

    def test_the_client_copies_it_rather_than_holding_the_shared_dict(self) -> None:
        """A per-call mutation must not retune every other caller's inference."""
        settings = Settings(ORACLE_MODEL_BASE_URL="http://192.0.2.10:1234/v1")

        client = LiveModelClient.from_settings(settings, request_options=NON_THINKING_MODEL_OPTIONS)
        client.request_options["max_tokens"] = 1

        assert NON_THINKING_MODEL_OPTIONS["max_tokens"] != 1
