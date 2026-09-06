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
from isekai_oracle.invention.client import FixtureMissingError, LiveModelClient, RecordedModelClient

PROMPT = "invent one skill for a player who dodges into the swing"


def _write_fixture(directory: Path, prompt: str, response: str) -> str:
    digest = hashlib.sha256(prompt.encode()).hexdigest()[:16]
    (directory / f"{digest}.json").write_text(json.dumps({"_provenance": "authored in a test", "response": response}))
    return digest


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

        with pytest.raises(httpx.HTTPStatusError):
            await client.complete(PROMPT)
