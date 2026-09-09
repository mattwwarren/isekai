"""Where a completion comes from: a recorded capture, or the live endpoint (D-LLM).

``RecordedModelClient`` is the only one a test may reach. It is keyed by the
hash of the prompt rather than by a name a test picks, so a capture goes stale
the moment the prompt builder changes -- a missing fixture naming its hash is
the intended failure, not an inconvenience to route around.

Behind that exact key sits one deliberate loosening, and only one: a capture
filed under the motif the prompt is about (RFC 0001 C6). It is opt-in because
ordinary recorded clients must fail closed when a prompt has no exact capture;
only the demo loop plays a game whose prompt carries that run's own attribute
profile and skill list and hashes to something nobody could have recorded in
advance. In that explicitly enabled mode the loop grants the skill that pattern
earns, and an exact capture still wins wherever one exists.
"""

from __future__ import annotations

import hashlib
import json
import logging
import re
from pathlib import Path
from typing import Any, Protocol

from isekai_oracle.core.config import Settings
from isekai_oracle.core.http_client import http_client
from isekai_oracle.core.logging import get_logging_context
from isekai_oracle.invention.prompt import MOTIF_SECTION_HEADING

FIXTURE_DIR = Path(__file__).resolve().parents[1] / "tests" / "fixtures" / "invention"
HASH_LENGTH = 16
BY_MOTIF_DIRNAME = "by_motif"

LOGGER = logging.getLogger(__name__)

_SECTION_START = f"## {MOTIF_SECTION_HEADING}\n"
_SECTION_END = "\n## "
_MOTIF_ID = re.compile(r'"id":\s*"([^"]+)"')


class FixtureMissingError(LookupError):
    """No recorded capture answers this prompt; the message names the hash looked for."""


def prompt_key(prompt: str) -> str:
    return hashlib.sha256(prompt.encode()).hexdigest()[:HASH_LENGTH]


def motif_id_in(prompt: str) -> str | None:
    """The motif id a built prompt is about, or ``None`` if it carries no motif section.

    Sliced out of the prompt rather than passed alongside it, so the
    ``ModelClient`` protocol stays one string in and one string out and neither
    the live client nor the recording wrapper grows an argument it has no use
    for. The slice is safe because ``build_prompt`` writes the motif document as
    the whole of that one section: ``_MotifBase.id`` carries no alias, and no
    sibling model in the section has an ``id`` field for the pattern to catch
    first.

    Returns ``None`` rather than raising on a prompt with no such section --
    ``build_prompt`` always writes one, and a parser that raised would turn a
    plainly missing fixture into a stack trace.
    """
    start = prompt.find(_SECTION_START)
    if start == -1:
        return None
    body = prompt[start + len(_SECTION_START) :]
    end = body.find(_SECTION_END)
    if end != -1:
        body = body[:end]
    match = _MOTIF_ID.search(body)
    return None if match is None else match.group(1)


class ModelClient(Protocol):
    async def complete(self, prompt: str) -> str:
        """The model's raw reply, wrapper prose and all."""
        ...


class RecordedModelClient:
    """A completion read off disk, keyed by the prompt that would have produced it."""

    def __init__(self, directory: Path | None = None, *, allow_by_motif_fallback: bool = False) -> None:
        self._directory = directory or FIXTURE_DIR
        self.allow_by_motif_fallback = allow_by_motif_fallback

    async def complete(self, prompt: str) -> str:
        key = prompt_key(prompt)
        path = self._directory / f"{key}.json"
        if path.is_file():
            return _read_response(path)

        if self.allow_by_motif_fallback:
            motif_id = motif_id_in(prompt)
            fallback = self._by_motif(motif_id)
            if fallback is not None:
                LOGGER.info(
                    "recorded_fallback_by_motif",
                    extra={
                        **get_logging_context(),
                        "motif_id": motif_id,
                        "prompt_hash": key,
                        "fixture_path": str(fallback),
                    },
                )
                return _read_response(fallback)

        msg = f"no recorded invention capture for prompt hash {key} in {self._directory}"
        raise FixtureMissingError(msg)

    def _by_motif(self, motif_id: str | None) -> Path | None:
        """The capture filed under this motif, if one was written.

        ``self._directory`` already *is* the fixture directory, so the by-motif
        captures live in a child of it -- reaching for ``.parent`` here would
        look one level too high and never find them.
        """
        if not motif_id:
            return None
        path = self._directory / BY_MOTIF_DIRNAME / f"{motif_id}.json"
        return path if path.is_file() else None


def _read_response(path: Path) -> str:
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
