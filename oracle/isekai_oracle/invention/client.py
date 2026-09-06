"""Where a completion comes from: a recorded capture, or the live endpoint (D-LLM).

``RecordedModelClient`` is the only one a test may reach. It is keyed by the
hash of the prompt rather than by a name a test picks, so a capture goes stale
the moment the prompt builder changes -- a missing fixture naming its hash is
the intended failure, not an inconvenience to route around.
"""

from __future__ import annotations

import hashlib
import json
from pathlib import Path
from typing import Any, Protocol

from isekai_oracle.core.config import Settings
from isekai_oracle.core.http_client import http_client

FIXTURE_DIR = Path(__file__).resolve().parents[1] / "tests" / "fixtures" / "invention"
HASH_LENGTH = 16


class FixtureMissingError(LookupError):
    """No recorded capture answers this prompt; the message names the hash looked for."""


def prompt_key(prompt: str) -> str:
    return hashlib.sha256(prompt.encode()).hexdigest()[:HASH_LENGTH]


class ModelClient(Protocol):
    async def complete(self, prompt: str) -> str:
        """The model's raw reply, wrapper prose and all."""
        ...


class RecordedModelClient:
    """A completion read off disk, keyed by the prompt that would have produced it."""

    def __init__(self, directory: Path | None = None) -> None:
        self._directory = directory or FIXTURE_DIR

    async def complete(self, prompt: str) -> str:
        key = prompt_key(prompt)
        path = self._directory / f"{key}.json"
        if not path.is_file():
            msg = f"no recorded invention capture for prompt hash {key} in {self._directory}"
            raise FixtureMissingError(msg)
        document: dict[str, Any] = json.loads(path.read_text())
        return str(document["response"])


class LiveModelClient:
    """The OpenAI-compatible chat-completions endpoint LM Studio serves.

    Called over ``httpx`` directly rather than through the ``openai`` package:
    one POST against one endpoint does not earn a dependency.
    """

    def __init__(
        self,
        *,
        base_url: str,
        model: str,
        timeout_s: float = 60.0,
        temperature: float = 0.7,
    ) -> None:
        self.base_url = base_url
        self.model = model
        self.timeout_s = timeout_s
        self.temperature = temperature

    @classmethod
    def from_settings(cls, settings: Settings) -> LiveModelClient:
        if not settings.oracle_model_base_url:
            msg = "ORACLE_MODEL_BASE_URL is required to build a LiveModelClient"
            raise ValueError(msg)
        return cls(
            base_url=settings.oracle_model_base_url,
            model=settings.oracle_model_name,
            timeout_s=settings.oracle_model_timeout_s,
            temperature=settings.oracle_model_temperature,
        )

    async def complete(self, prompt: str) -> str:
        async with http_client(timeout=self.timeout_s) as client:
            response = await client.post(
                f"{self.base_url.rstrip('/')}/chat/completions",
                json={
                    "model": self.model,
                    "temperature": self.temperature,
                    "messages": [{"role": "user", "content": prompt}],
                },
            )
        response.raise_for_status()
        body: dict[str, Any] = response.json()
        content = body["choices"][0]["message"]["content"]
        return str(content)
